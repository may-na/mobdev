import SwiftUI
import Network
import UserNotifications

@MainActor
final class Timeline: ObservableObject {
    @Published var posts: [Post] = []
    @Published var pending: [PendingPost] = []
    @Published var busy = false
    @Published var error: String?
    @Published var pageBoundaries = Set<Int64>()
    @Published var anchor: String?
    var hasOlder: Bool { !pageBoundaries.isEmpty }
    var started = false
    var atEnd = false
    var sending: Bool { pending.contains { $0.status == .sending } }
}

struct Photo: Identifiable { let id: String }

@MainActor
final class ChatStore: ObservableObject {
    private let deliver: (String, Int, Int64, Session, String) -> Void
    let api: ChatServing
    let storage: Storage
    private(set) var generation = UUID()
    private var disk: AccountDisk?
    @Published private(set) var account = AccountCache()
    @Published private(set) var session: Session?
    @Published var requestingAlerts = false
    @Published var loginBusy = false
    @Published var loginError: String?
    @Published var channelsBusy = false
    @Published var channelsError: String?
    @Published var selected: String?
    @Published var photo: Photo?
    @Published var notice: String?
    @Published private(set) var online: Bool
    @Published var active: Bool
    var channels: [String] { account.channels }
    var drafts: [String: String] { account.drafts }
    private var timelines: [String: Timeline] = [:]
    private var channelsStarted = false
    private var fetching: [String: Task<UIImage, Error>] = [:]
    private let imageCache = NSCache<NSString, UIImage>()
    private var monitor: NWPathMonitor?
    private var destination: ChatDestination?
    private var openedFromNotification: ChatDestination?
    private var draining = Set<String>()

    init(api: ChatServing = ChatAPI(), storage: Storage = Storage(), active: Bool = true,
         deliver: @escaping (String, Int, Int64, Session, String) -> Void = ChatNotifications.post) {
        self.deliver = deliver
        self.api = api
        self.storage = storage
        self.active = active
        self.online = active
        imageCache.totalCostLimit = 32 * 1024 * 1024
        if let saved = storage.restore() {
            do { try enter(saved) }
            catch { loginError = L("Не удалось открыть локальные данные") }
        }
    }

    private func enter(_ value: Session) throws {
        let disk = AccountDisk(namespace: storage.service, user: value.name)
        var snapshot = try disk.read() ?? AccountCache(drafts: storage.drafts(value))
        snapshot.recoverInterruptedSends()
        try disk.write(snapshot)
        self.disk = disk
        account = snapshot
        session = value
        followPendingNotification()
    }

    @discardableResult
    func persist(_ snapshot: AccountCache) -> Bool {
        guard let disk else { return false }
        do {
            try disk.write(snapshot)
            account = snapshot
            return true
        } catch { notice = L("Не удалось сохранить данные на устройстве"); return false }
    }

    func login(_ name: String, _ password: String) async {
        guard !loginBusy, session == nil else { return }
        loginBusy = true
        loginError = nil
        defer { loginBusy = false }
        do {
            if !online { throw ChatError.network }
            let new = try await api.login(name, password)
            try storage.save(new)
            try enter(new)
        } catch { loginError = (error as? ChatError)?.message ?? L("Не удалось открыть локальные данные") }
    }

    func end(expired: Bool = false) {
        guard let old = session else { return }
        do {
            try storage.clear(old, eraseDrafts: !expired)
        } catch { notice = L("Не удалось очистить локальные данные") }
        do {
            if !expired { try disk?.remove() }
        } catch { notice = L("Не удалось очистить локальные данные") }
        if expired {
            destination = openedFromNotification ?? destination
        } else {
            if destination?.user == old.name { destination = nil }
            ChatNotifications.clear(storage.service, user: old.name)
        }
        generation = UUID()
        openedFromNotification = nil
        selected = nil
        photo = nil
        disk = nil
        account = AccountCache()
        timelines.removeAll()
        draining.removeAll()
        fetching.values.forEach { $0.cancel() }
        fetching.removeAll()
        imageCache.removeAllObjects()
        requestingAlerts = false
        channelsStarted = false
        channelsBusy = false
        channelsError = nil
        session = nil
        loginError = expired ? ChatError.expired.message : nil
        if !expired, online { Task { await api.logout(old) } }
    }

    func startNetwork() {
        if ChatAPI.usingDemo {
            online = !UserDefaults.standard.bool(forKey: storage.service + ".offline")
        } else if monitor == nil {
            let pathMonitor = NWPathMonitor()
            monitor = pathMonitor
            pathMonitor.pathUpdateHandler = { [weak self] path in
                let connected = path.status == .satisfied
                Task { @MainActor in self?.connectionChanged(connected) }
            }
            pathMonitor.start(queue: DispatchQueue(label: "ChannelChat.network"))
        }
    }

    func connectionChanged(_ connected: Bool) { online = connected }

    func toggleDemoNetwork() {
        guard ChatAPI.usingDemo else { return }
        online.toggle()
        UserDefaults.standard.set(!online, forKey: storage.service + ".offline")
    }

    func runChecks() async {
        guard session != nil, active else { return }
        followPendingNotification()
        let current = generation
        repeat {
            await check()
            do { try await Task.sleep(for: .seconds(30)) } catch { return }
        } while !Task.isCancelled && active && current == generation
    }

    func check() async {
        guard session != nil, active else { return }
        let current = generation
        if online {
            for channel in account.outbox.keys { Task { if generation == current { await drain(channel) } } }
        }
        await loadChannels(refresh: true)
        guard generation == current, active, !Task.isCancelled else { return }
        if let selected { await load(selected, refresh: true, polling: true) }
        guard online, channelsError == nil, generation == current else { return }
        // Three independent requests at most; prioritize the visible conversation.
        let others = channels.filter { $0 != selected }
        for start in stride(from: 0, to: others.count, by: 3) {
            guard generation == current, active, online, !Task.isCancelled else { return }
            await withTaskGroup(of: Void.self) { group in
                for name in others[start..<min(start + 3, others.count)] {
                    group.addTask { await self.pollRoom(name, generation: current) }
                }
            }
        }
    }

    private func pollRoom(_ name: String, generation expected: UUID) async {
        guard generation == expected else { return }
        let temporary = timelines[name] == nil
        await load(name, refresh: true, polling: true)
        if temporary, generation == expected, selected != name, !draining.contains(name) {
            timelines.removeValue(forKey: name)
        }
    }

    func loadChannels(refresh: Bool = false) async {
        guard let session, !channelsBusy, refresh || !channelsStarted else { return }
        let current = generation
        channelsBusy = true
        channelsStarted = true
        defer { if generation == current { channelsBusy = false } }
        do {
            guard online else { throw ChatError.network }
            let result = try await api.channels(session)
            guard generation == current else { return }
            channelsError = nil
            let names = Array(Set(result)).sorted()
            if !account.listed || names != channels {
                var next = account
                next.listed = true
                next.channels = names
                persist(next)
            }
        } catch {
            guard generation == current, !Task.isCancelled else { return }
            if case ChatError.expired = error { end(expired: true); return }
            channelsError = account.listed ? L("Показан сохранённый список каналов") : (error as? ChatError ?? .invalid).message
        }
    }

    func timeline(_ channel: String) -> Timeline {
        if let saved = timelines[channel] { return saved }
        let new = Timeline()
        if let cached = account.rooms[channel] {
            new.posts = cached.posts
            new.pageBoundaries = cached.boundaries
            if !new.posts.isEmpty { new.anchor = "end" }
        }
        new.pending = account.outbox[channel] ?? []
        timelines[channel] = new
        return new
    }

    func open(_ channel: String) {
        if selected != channel {
            if let old = selected { timelines[old]?.atEnd = false }
            if openedFromNotification?.channel != channel { openedFromNotification = nil }
        }
        selected = channel
        if var room = account.rooms[channel], room.hasCachedPage {
            var next = account
            room.touched = Date()
            next.rooms[channel] = room
            persist(next)
        }
        _ = timeline(channel)
        let current = generation
        Task { if generation == current { await load(channel, refresh: true) } }
    }

    func load(_ channel: String, older: Bool = false, refresh: Bool = false, polling: Bool = false) async {
        guard let session else { return }
        let state = timeline(channel)
        guard !state.busy, refresh || older || !state.started else { return }
        let cursor = older ? state.pageBoundaries.max() : nil
        if older && cursor == nil { return }
        let current = generation
        state.busy = true
        state.started = true
        defer { state.busy = false }
        do {
            guard online else { throw ChatError.network }
            let since = polling && !older ? account.rooms[channel]?.watermark : nil
            let page: [Post]
            if let since {
                page = try await api.updates(channel, after: since, session: session)
            } else {
                page = try await api.history(channel, before: cursor, session: session)
            }
            guard generation == current, !Task.isCancelled else { return }
            if since == nil || !page.isEmpty {
                accept(page, channel: channel, cursor: cursor, incremental: since != nil, session: session)
            }
            state.error = nil
        } catch {
            guard generation == current, !Task.isCancelled else { return }
            if case ChatError.expired = error { end(expired: true); return }
            if account.rooms[channel]?.hasCachedPage == true || !state.posts.isEmpty {
                state.error = L("Показана сохранённая переписка")
            } else if [.offline, .network].contains(error as? ChatError) { state.error = L("Этот чат ещё не загружен") }
            else { state.error = (error as? ChatError ?? .invalid).message }
        }
    }

    private func accept(_ page: [Post], channel: String, cursor: Int64?, incremental: Bool, session: Session) {
        let state = timeline(channel)
        var room = account.rooms[channel] ?? RoomCache()
        let wasEmpty = state.posts.isEmpty
        var merged = Dictionary(uniqueKeysWithValues: state.posts.map { ($0.id, $0) })
        let first = page.map(\.id).min()
        let firstWasKnown = first.map { merged[$0] != nil } ?? false
        let fresh = Dictionary(page.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        for (id, post) in fresh { merged[id] = post }
        let posts = merged.values.sorted { $0.id < $1.id }
        var boundaries = state.pageBoundaries
        if let cursor { boundaries.remove(cursor) }
        if incremental, wasEmpty, let first, (room.watermark ?? 0) > 0 {
            boundaries.insert(first)
        } else if !incremental, let first {
            let top = cursor ?? Int64.max
            boundaries = boundaries.filter { $0 <= first || $0 > top }
            if page.count == 20 && !firstWasKnown && first < top { boundaries.insert(first) }
            if page.count < 20 { boundaries = boundaries.filter { $0 > top } }
        }
        var count = 0
        // A full latest page can hide a gap. Poll forward from the last
        // counted ID before treating these messages as newly received.
        let overlapsWatermark = room.watermark.map { mark in fresh.keys.contains { $0 <= mark } } ?? true
        if cursor == nil && (incremental || page.count < 20 || overlapsWatermark) {
            if let previous = room.watermark {
                count = fresh.values.filter { $0.id > previous && $0.from != session.name }.count
            }
            room.watermark = max(room.watermark ?? 0, fresh.keys.max() ?? 0)
            room.unread += count
        }
        room.posts = Array(posts.suffix(200))
        room.boundaries = boundaries
        if room.posts.count < posts.count, let low = room.posts.first?.id {
            room.boundaries = Set(boundaries.filter { $0 >= low }).union([low])
        }
        room.hasCachedPage = true
        if selected == channel && room.touched == .distantPast { room.touched = Date() }
        if room != account.rooms[channel] {
            var next = account
            next.rooms[channel] = room
            next.limitHistory()
            guard persist(next) else { return }
        }
        state.pageBoundaries = boundaries
        if state.posts != posts { state.posts = posts }
        if wasEmpty, !posts.isEmpty { state.anchor = "end" }
        if count > 0, selected == channel, state.atEnd { state.anchor = "end" }
        if count > 0, shouldPresent(channel, user: session.name, namespace: storage.service), let id = room.watermark {
            deliver(channel, count, id, session, storage.service)
        }
    }

    func reachedEnd(_ visible: Bool, channel: String) {
        let state = timeline(channel)
        state.atEnd = visible
        guard visible, selected == channel, photo == nil, active, (account.rooms[channel]?.unread ?? 0) > 0 else { return }
        var next = account
        next.rooms[channel]?.unread = 0
        persist(next)
    }

    func edit(_ text: String, in channel: String) {
        var next = account
        next.drafts[channel] = text.isEmpty ? nil : text
        if let index = next.outbox[channel]?.firstIndex(where: { $0.ownsDraft == true }) {
            next.outbox[channel]?[index].ownsDraft = nil
        }
        persist(next)
    }

    func shouldPresent(_ channel: String, user: String, namespace: String) -> Bool {
        active && session?.name == user && namespace == storage.service && account.alerts && selected != channel && account.rooms[channel]?.muted != true
    }

    func toggleAlerts(requestPermission: () async throws -> Bool = {
        try await UNUserNotificationCenter.current().requestAuthorization(options: [.alert, .sound])
    }) async {
        guard session != nil, !requestingAlerts else { return }
        let current = generation
        requestingAlerts = true
        defer { if current == generation { requestingAlerts = false } }
        var enabled = false
        if !account.alerts {
            do { enabled = try await requestPermission() }
            catch { enabled = false }
        }
        guard generation == current else { return }
        if !account.alerts && !enabled { notice = L("Разрешите уведомления в настройках iOS. Счётчики остаются доступны.") }
        var next = account
        next.alerts = enabled
        persist(next)
    }

    func toggleMute(_ channel: String) {
        var next = account
        next.rooms[channel, default: RoomCache()].muted.toggle()
        persist(next)
    }

    func route(_ target: ChatDestination, namespace: String) {
        guard namespace == storage.service else { return }
        destination = target
        if let session, target.user != session.name { notice = L("Уведомление предназначено для другого аккаунта") }
        followPendingNotification()
    }

    private func followPendingNotification() {
        guard active, let target = destination, target.user == session?.name else { return }
        destination = nil
        if openedFromNotification == target && selected == target.channel && photo == nil { return }
        photo = nil
        open(target.channel)
        openedFromNotification = target
    }

    func send(_ channel: String, retry id: UUID? = nil) async {
        guard session != nil else { return }
        var next = account
        var items = next.outbox[channel] ?? []
        if let id {
            guard items.first?.id == id, items[0].status == .uncertain else { return }
            items[0].status = .queued
        } else {
            guard !timeline(channel).sending else { return }
            let text = next.drafts[channel] ?? ""
            guard !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return }
            guard !items.contains(where: { $0.ownsDraft == true && $0.text == text }) else { return }
            let direct = online && active && items.isEmpty
            items.append(PendingPost(text: text, ownsDraft: direct ? true : nil))
            if !direct { next.drafts[channel] = nil }
        }
        next.outbox[channel] = items
        guard persist(next) else { return }
        let state = timeline(channel)
        state.pending = items
        state.anchor = (id ?? items.last!.id).uuidString
        state.error = nil
        await drain(channel)
    }

    func change(_ id: UUID, channel: String, text: String?) {
        guard var items = account.outbox[channel], let index = items.firstIndex(where: { $0.id == id }),
              items[index].status != .sending else { return }
        if let text {
            guard items[index].status == .queued, !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return }
            items[index].text = text
        } else { items.remove(at: index) }
        var next = account
        next.outbox[channel] = items
        guard persist(next) else { return }
        timeline(channel).pending = items
        let current = generation
        Task { if generation == current { await drain(channel) } }
    }

    func restore(_ item: PendingPost, channel: String) {
        guard var items = account.outbox[channel], let i = items.firstIndex(where: { $0.id == item.id && $0.status == .uncertain }) else { return }
        let existing = drafts[channel] ?? ""
        items.remove(at: i)
        var next = account
        next.outbox[channel] = items
        if existing != item.text {
            next.drafts[channel] = existing.isEmpty ? item.text : existing + "\n" + item.text
        }
        guard persist(next) else { return }
        timeline(channel).pending = items
        let current = generation
        Task { if generation == current { await drain(channel) } }
    }

    func drain(_ channel: String) async {
        guard let session, online, active, draining.insert(channel).inserted else { return }
        let current = generation
        let state = timeline(channel)
        defer { if current == generation { draining.remove(channel) } }
        while current == generation, online, active, var items = account.outbox[channel],
              let head = items.first, head.status == .queued {
            items[0].status = .sending
            var next = account
            next.outbox[channel] = items
            guard persist(next) else { return }
            state.pending = items
            do {
                let id = try await api.send(head.text, to: channel, session: session)
                guard current == generation else { return }
                let post = Post(id: id, sender: session.name, text: head.text)
                next = account
                if next.outbox[channel]?.first?.ownsDraft == true && next.drafts[channel] == head.text {
                    next.drafts[channel] = nil
                }
                next.outbox[channel]?.removeAll { $0.id == head.id }
                var room = next.rooms[channel] ?? RoomCache()
                let merged = (state.posts.filter { $0.id != id } + [post]).sorted { $0.id < $1.id }
                room.posts = Array(merged.suffix(200))
                if merged.count > 200, let first = room.posts.first { room.boundaries.insert(first.id) }
                room.touched = Date()
                room.hasCachedPage = true
                next.rooms[channel] = room
                next.limitHistory()
                guard persist(next) else {
                    var unresolved = account
                    unresolved.outbox[channel]?[0].status = .uncertain
                    account = unresolved
                    state.pending = unresolved.outbox[channel] ?? []
                    state.error = L("Не удалось сохранить подтверждение отправки")
                    return
                }
                state.posts = merged
                state.pending = next.outbox[channel] ?? []
                if state.anchor == head.id.uuidString { state.anchor = "s\(id)" }
            } catch {
                guard current == generation else { return }
                next = account
                let expired = (error as? ChatError) == .expired
                let definitelyOffline = (error as? ChatError) == .offline
                next.outbox[channel]?[0].status = expired || definitelyOffline ? .queued : .uncertain
                if definitelyOffline, next.outbox[channel]?.first?.ownsDraft == true {
                    next.outbox[channel]?[0].ownsDraft = nil
                    if next.drafts[channel] == head.text { next.drafts[channel] = nil }
                }
                if persist(next) { state.pending = next.outbox[channel] ?? [] }
                if expired { end(expired: true) } else { state.error = (error as? ChatError ?? .invalid).message }
                return
            }
        }
    }

    func image(_ path: String, full: Bool) async throws -> UIImage {
        guard let session, let disk else { throw ChatError.expired }
        let key = (full ? "full/" : "thumb/") + path
        if let cached = imageCache.object(forKey: key as NSString) { return cached }
        if let data = disk.image(key), let image = UIImage(data: data) { return image }
        guard online else { throw ChatError.network }
        if let job = fetching[key] { return try await job.value }
        let current = generation
        let job = Task {
            let data = try await api.image(path, full: full, session: session)
            guard generation == current else { throw CancellationError() }
            guard let image = UIImage(data: data) else { throw ChatError.invalid }
            try? disk.cacheImage(data, key: key)
            return image
        }
        fetching[key] = job
        defer { if generation == current { fetching[key] = nil } }
        do {
            let image = try await job.value
            guard generation == current else { throw CancellationError() }
            imageCache.setObject(image, forKey: key as NSString, cost: (image.cgImage?.bytesPerRow ?? 0) * (image.cgImage?.height ?? 0))
            return image
        } catch {
            if generation == current, case ChatError.expired = error { end(expired: true) }
            throw error
        }
    }
}
