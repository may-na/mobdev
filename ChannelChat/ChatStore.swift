import SwiftUI
import UIKit

struct PendingPost: Identifiable {
    enum Status { case sending, uncertain, sent(Int64) }
    let id = UUID()
    let text: String
    let revision: Int
    var status: Status = .sending
}

@MainActor
final class Timeline: ObservableObject {
    @Published var posts: [Post] = []
    @Published var pending: [PendingPost] = []
    @Published var busy = false
    @Published var error: String?
    @Published var pageBoundaries = Set<Int64>()
    var hasOlder: Bool { !pageBoundaries.isEmpty }
    @Published var anchor: String?
    var started = false
    var revision = 0
    var sending: Bool { pending.contains { if case .sending = $0.status { return true }; return false } }
    var confirmedIDs: Set<Int64> {
        Set(pending.compactMap { if case .sent(let id) = $0.status { return id }; return nil })
    }
}

struct Photo: Identifiable {
    let id: String
}

@MainActor
final class ChatStore: ObservableObject {
    private let api: ChatServing
    private let storage: Storage
    private var generation = UUID()
    @Published private(set) var session: Session?
    @Published var loginBusy = false
    @Published var loginError: String?
    @Published var channels: [String] = []
    @Published var channelsBusy = false
    @Published var channelsError: String?
    @Published var selected: String?
    @Published var photo: Photo?
    @Published private(set) var drafts: [String: String] = [:]
    private var timelines: [String: Timeline] = [:]
    private let imageCache = NSCache<NSString, UIImage>()
    private var fetching: [String: Task<UIImage, Error>] = [:]
    private var channelsStarted = false

    init(api: ChatServing = ChatAPI(), storage: Storage = Storage()) {
        self.api = api
        self.storage = storage
        session = storage.restore()
        if let session { drafts = storage.drafts(session) }
        imageCache.totalCostLimit = 48 * 1024 * 1024
    }

    private func describe(_ error: Error) -> String {
        (error as? ChatError ?? .invalid).message
    }

    private func handle(_ error: Error) -> String {
        if case ChatError.expired = error { end(expired: true) }
        return describe(error)
    }

    func login(_ name: String, _ password: String) async {
        guard !loginBusy, session == nil else { return }
        loginBusy = true
        loginError = nil
        defer { loginBusy = false }
        do {
            let new = try await api.login(name, password)
            try storage.save(new)
            drafts = storage.drafts(new)
            session = new
        } catch { loginError = describe(error) }
    }

    func end(expired: Bool = false) {
        guard let old = session else { return }
        do { try storage.clear(old) }
        catch { channelsError = describe(error); return }
        generation = UUID()
        selected = nil
        photo = nil
        drafts = [:]
        timelines.removeAll()
        fetching.values.forEach { $0.cancel() }
        fetching.removeAll()
        imageCache.removeAllObjects()
        channels = []
        channelsStarted = false
        channelsBusy = false
        channelsError = nil
        session = nil
        loginError = expired ? ChatError.expired.message : nil
        if !expired { Task { await api.logout(old) } }
    }

    func loadChannels(refresh: Bool = false) async {
        guard let session, !channelsBusy, refresh || !channelsStarted else { return }
        let current = generation
        channelsBusy = true
        channelsStarted = true
        channelsError = nil
        defer { if generation == current { channelsBusy = false } }
        do {
            let names = try await api.channels(session)
            guard generation == current else { return }
            channels = Array(Set(names)).sorted()
        } catch {
            if generation == current {
                let message = handle(error)
                if generation == current { channelsError = message }
            }
        }
    }

    func timeline(_ channel: String) -> Timeline {
        if let saved = timelines[channel] { return saved }
        let new = Timeline()
        timelines[channel] = new
        return new
    }

    func open(_ channel: String) {
        selected = channel
        let state = timeline(channel)
        let current = generation
        if !state.started {
            Task { if generation == current { await load(channel) } }
        }
    }

    func load(_ channel: String, older: Bool = false, refresh: Bool = false) async {
        guard let session else { return }
        let state = timeline(channel)
        guard !state.busy, refresh || older || !state.started else { return }
        let cursor = older ? state.pageBoundaries.max() : nil
        if older && cursor == nil { return }
        let current = generation
        state.busy = true
        state.started = true
        state.error = nil
        defer { state.busy = false }
        do {
            let page = try await api.history(channel, before: cursor, session: session)
            guard generation == current else { return }
            let wasEmpty = state.posts.isEmpty
            var merged = Dictionary(uniqueKeysWithValues: state.posts.map { ($0.id, $0) })
            let previousIDs = Set(merged.keys)
            for post in page { merged[post.id] = post }
            state.posts = merged.values.sorted { $0.id < $1.id }
            // A refresh can jump over more than one page of new messages.
            // Keep each missing boundary until a page connects the two ranges.
            if let cursor { state.pageBoundaries.remove(cursor) }
            if let earliest = page.map(\.id).min() {
                let top = cursor ?? Int64.max
                state.pageBoundaries = state.pageBoundaries.filter { $0 <= earliest || $0 > top }
                if page.count == 20 && (!previousIDs.contains(earliest) || wasEmpty) && earliest < top {
                    state.pageBoundaries.insert(earliest)
                } else if page.count < 20 {
                    state.pageBoundaries = state.pageBoundaries.filter { $0 > top }
                }
            }
            if wasEmpty, let last = state.posts.last { state.anchor = "s\(last.id)" }
        } catch {
            if generation == current { state.error = handle(error) }
        }
    }

    func edit(_ text: String, in channel: String) {
        guard let session else { return }
        timeline(channel).revision += 1
        drafts[channel] = text.isEmpty ? nil : text
        storage.saveDrafts(drafts, session)
    }

    func send(_ channel: String, retry id: UUID? = nil) async {
        guard let session else { return }
        let state = timeline(channel)
        guard !state.sending else { return }
        let index: Int
        if let id {
            guard let found = state.pending.firstIndex(where: { $0.id == id }),
                  case .uncertain = state.pending[found].status else { return }
            index = found
            state.pending[index].status = .sending
        } else {
            let text = drafts[channel] ?? ""
            guard !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
                  !state.pending.contains(where: { if case .uncertain = $0.status { return $0.text == text }; return false })
            else { return }
            index = state.pending.count
            state.pending.append(PendingPost(text: text, revision: state.revision))
        }
        state.error = nil
        let item = state.pending[index]
        state.anchor = item.id.uuidString
        let current = generation
        do {
            let remoteID = try await api.send(item.text, to: channel, session: session)
            guard generation == current, let i = state.pending.firstIndex(where: { $0.id == item.id }) else { return }
            state.pending[i].status = .sent(remoteID)
            if state.revision == item.revision { edit("", in: channel) }
        } catch {
            guard generation == current else { return }
            if case ChatError.expired = error { end(expired: true); return }
            if let i = state.pending.firstIndex(where: { $0.id == item.id }) { state.pending[i].status = .uncertain }
            state.error = describe(error)
        }
    }

    func restore(_ item: PendingPost, channel: String) {
        let existing = drafts[channel] ?? ""
        if existing != item.text { edit(existing.isEmpty ? item.text : existing + "\n" + item.text, in: channel) }
        timeline(channel).pending.removeAll { $0.id == item.id }
    }

    func image(_ path: String, full: Bool) async throws -> UIImage {
        guard let session else { throw ChatError.expired }
        let key = (full ? "full/" : "thumb/") + path
        if let cached = imageCache.object(forKey: key as NSString) { return cached }
        if let job = fetching[key] { return try await job.value }
        let current = generation
        let job = Task {
            let data = try await api.image(path, full: full, session: session)
            guard let image = UIImage(data: data) else { throw ChatError.invalid }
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
