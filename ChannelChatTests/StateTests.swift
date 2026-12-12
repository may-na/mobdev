import UIKit
import XCTest
@testable import ChannelChat

@MainActor
private final class Stub: ChatServing {
    var historyCalls: [String] = []
    var page: [Post] = []
    var historyError: ChatError?
    var onHistory: ((String) async throws -> [Post])?
    var onSend: (() async throws -> Int64)?
    var imageData: Data?
    var imageCalls = 0
    var sendCalls = 0
    var sent: [String] = []

    func login(_ name: String, _ password: String) async throws -> Session { Session(name: name, token: UUID().uuidString) }
    func channels(_ session: Session) async throws -> [String] { ["A", "B"] }
    func history(_ channel: String, before cursor: Int64?, session: Session) async throws -> [Post] {
        historyCalls.append(channel)
        if let historyError { throw historyError }
        if let onHistory { return try await onHistory(channel) }
        return page
    }
    func updates(_ channel: String, after id: Int64, session: Session) async throws -> [Post] {
        Array(try await history(channel, before: nil, session: session).filter { $0.id > id }.prefix(20))
    }
    func send(_ text: String, to channel: String, session: Session) async throws -> Int64 {
        sendCalls += 1
        sent.append(channel + "/" + text)
        if let onSend { return try await onSend() }
        return Int64(41 + sendCalls)
    }
    func image(_ path: String, full: Bool, session: Session) async throws -> Data {
        imageCalls += 1
        guard let imageData else { throw ChatError.invalid }
        return imageData
    }
    func logout(_ session: Session) async {}
}

@MainActor
final class StateTests: XCTestCase {
    private func post(_ id: Int) throws -> Post {
        let bytes = Data(#"{"id":"\#(id)","from":"Student","data":{"Text":{"text":"Hello"}}}"#.utf8)
        return try JSONDecoder().decode(Post.self, from: bytes)
    }

    private func start(_ stub: Stub) async -> ChatStore {
        let store = ChatStore(api: stub, storage: Storage(namespace: "ChannelChatTests." + UUID().uuidString))
        await store.login("Student", "demo")
        XCTAssertNotNil(store.session)
        return store
    }

    func testEditedDraftSurvivesAcknowledgementAndDuplicateTap() async throws {
        let stub = Stub()
        let store = await start(stub)
        defer { store.end() }
        let started = expectation(description: "send reached transport")
        var response: CheckedContinuation<Int64, Never>?
        stub.onSend = { await withCheckedContinuation { response = $0; started.fulfill() } }
        store.edit("Hello", in: "A")
        let first = Task { await store.send("A") }
        await fulfillment(of: [started], timeout: 3)
        store.edit("New draft", in: "A")
        await store.send("A")
        response?.resume(returning: 42)
        await first.value
        XCTAssertEqual(store.drafts["A"], "New draft")
        XCTAssertEqual(stub.sendCalls, 1)
        stub.page = [try post(42), try post(42)]
        await store.load("A", refresh: true)
        XCTAssertEqual(store.timeline("A").posts.map(\.id), [42])
        XCTAssertTrue(store.timeline("A").pending.isEmpty)
    }

    func testFailedOlderPageKeepsHistoryAndAnchor() async throws {
        let stub = Stub()
        let store = await start(stub)
        defer { store.end() }
        stub.page = try (11...30).map(post)
        await store.load("A")
        let timeline = store.timeline("A")
        timeline.anchor = "s15"
        stub.historyError = .network
        await store.load("A", older: true)
        XCTAssertEqual(timeline.posts.count, 20)
        XCTAssertEqual(timeline.anchor, "s15")
        XCTAssertTrue(timeline.hasOlder)
        XCTAssertNotNil(timeline.error)
        stub.historyError = nil
        stub.page = try (1...11).map(post)
        await store.load("A", older: true)
        XCTAssertEqual(timeline.posts.count, 30)
        XCTAssertEqual(timeline.anchor, "s15")
        XCTAssertFalse(timeline.hasOlder)
    }

    func testRefreshKeepsCursorForSkippedPage() async throws {
        let stub = Stub()
        let store = await start(stub)
        defer { store.end() }
        stub.page = try (1...10).map(post)
        await store.load("A")
        stub.page = try (31...50).map(post)
        await store.load("A", refresh: true)
        XCTAssertEqual(store.timeline("A").pageBoundaries, [31])
        stub.page = try (11...30).map(post)
        await store.load("A", older: true)
        stub.page = try (1...10).map(post)
        await store.load("A", older: true)
        XCTAssertFalse(store.timeline("A").hasOlder)
        XCTAssertEqual(store.timeline("A").posts.map(\.id), (1...50).map(Int64.init))
    }

    func testLateChannelResponseAndExpiredSessionAreIsolated() async throws {
        let stub = Stub()
        let store = await start(stub)
        let started = expectation(description: "A is loading")
        var response: CheckedContinuation<[Post], Never>?
        let postB = try post(2)
        stub.onHistory = { channel in
            if channel == "B" { return [postB] }
            return await withCheckedContinuation { response = $0; started.fulfill() }
        }
        let oldLoad = Task { await store.load("A") }
        await fulfillment(of: [started], timeout: 3)
        store.open("B")
        await store.load("B")
        XCTAssertEqual(store.selected, "B")
        XCTAssertEqual(store.timeline("B").posts.map(\.id), [2])
        store.edit("private draft", in: "A")
        stub.onSend = { throw ChatError.expired }
        await store.send("A")
        XCTAssertNil(store.session)
        response?.resume(returning: [try post(1)])
        await oldLoad.value
        await store.login("Other", "demo")
        XCTAssertTrue(store.drafts.isEmpty)
        XCTAssertTrue(store.timeline("A").posts.isEmpty)
        store.end()
    }
}

extension StateTests {
    func testOfflineQueueRestartAndIndependentChannels() async throws {
        let api = Stub()
        let storage = Storage(namespace: "ChannelChatTests." + UUID().uuidString)
        let first = ChatStore(api: api, storage: storage)
        await first.login("Student", "demo")
        first.connectionChanged(false)
        for text in ["one", "two", "cancel"] {
            first.edit(text, in: "A")
            await first.send("A")
        }
        let items = first.timeline("A").pending
        XCTAssertEqual(items.map(\.status), [.queued, .queued, .queued])
        first.change(items[1].id, channel: "A", text: "edited")
        first.change(items[2].id, channel: "A", text: nil)
        first.edit("other", in: "B")
        await first.send("B")
        XCTAssertTrue(api.sent.isEmpty)

        let resumed = ChatStore(api: api, storage: storage)
        defer { resumed.end() }
        XCTAssertEqual(resumed.timeline("A").pending.map(\.text), ["one", "edited"])
        api.onSend = { throw ChatError.network }
        await resumed.drain("A")
        XCTAssertEqual(resumed.timeline("A").pending.map(\.status), [.uncertain, .queued])
        api.onSend = nil
        await resumed.drain("A")
        await resumed.drain("B")
        XCTAssertEqual(api.sent, ["A/one", "B/other"])
        await resumed.send("A", retry: items[0].id)
        XCTAssertEqual(api.sent, ["A/one", "B/other", "A/one", "A/edited"])
        XCTAssertTrue(resumed.timeline("A").pending.isEmpty)
        XCTAssertEqual(resumed.timeline("A").posts.compactMap { $0.data.text?.text }, ["one", "edited"])
    }

    func testInterruptedRequestRequiresManualDecisionAnd401PreservesQueue() async throws {
        let api = Stub()
        let storage = Storage(namespace: "ChannelChatTests." + UUID().uuidString)
        let first = ChatStore(api: api, storage: storage)
        await first.login("Student", "demo")
        var snapshot = first.account
        snapshot.outbox["A"] = [PendingPost(text: "unknown", status: .sending), PendingPost(text: "next")]
        XCTAssertTrue(first.persist(snapshot))
        let restored = ChatStore(api: api, storage: storage)
        XCTAssertEqual(restored.timeline("A").pending.map(\.status), [.uncertain, .queued])
        await restored.drain("A")
        XCTAssertTrue(api.sent.isEmpty)
        api.onSend = { throw ChatError.expired }
        await restored.send("A", retry: try XCTUnwrap(restored.timeline("A").pending.first?.id))
        XCTAssertNil(restored.session)
        XCTAssertTrue(restored.account.outbox.isEmpty)
        await restored.login("Other", "demo")
        XCTAssertTrue(restored.timeline("A").pending.isEmpty)
        restored.end()
        await restored.login("Student", "demo")
        XCTAssertEqual(restored.timeline("A").pending.map(\.status), [.queued, .queued])
        api.onSend = nil
        await restored.drain("A")
        restored.end()
        await restored.login("Student", "demo")
        XCTAssertTrue(restored.timeline("A").posts.isEmpty)
        restored.end()
    }

    func testUnreadWatermarksMuteAndNotificationRoutingAcrossLaunches() async throws {
        let api = Stub()
        let storage = Storage(namespace: "ChannelChatTests." + UUID().uuidString)
        var notifications: [Int] = []
        let store = ChatStore(api: api, storage: storage) { _, count, _, _, _ in notifications.append(count) }
        let link = ChatDestination(user: "Student", channel: "A")
        store.route(link, namespace: storage.service)
        await store.login("Other", "demo")
        XCTAssertNil(store.selected)
        store.end()
        await store.login("Student", "demo")
        XCTAssertEqual(store.selected, "A")
        store.selected = nil
        var snapshot = store.account
        snapshot.alerts = true
        XCTAssertTrue(store.persist(snapshot))
        api.page = [Post(id: 1, sender: "Alex", text: "baseline")]
        await store.load("B")
        XCTAssertEqual(store.account.rooms["B"]?.unread, 0)
        api.page += [Post(id: 2, sender: "Student", text: "own"),
                     Post(id: 3, sender: "Alex", text: "new"), Post(id: 4, sender: "Alex", text: "new")]
        await store.load("B", refresh: true)
        XCTAssertEqual(notifications, [2])
        store.toggleMute("B")
        api.page.append(Post(id: 5, sender: "Alex", text: "quiet"))
        await store.load("B", refresh: true)
        XCTAssertEqual(store.account.rooms["B"]?.unread, 3)
        XCTAssertEqual(notifications, [2])

        let restored = ChatStore(api: api, storage: storage) { _, _, _, _, _ in XCTFail("Repeated notification") }
        defer { restored.end() }
        await restored.load("B", refresh: true)
        XCTAssertEqual(restored.account.rooms["B"]?.unread, 3)
        XCTAssertEqual(restored.account.rooms["B"]?.muted, true)
        restored.route(ChatDestination(user: "Student", channel: "B"), namespace: storage.service)
        XCTAssertEqual(restored.selected, "B")
        restored.reachedEnd(false, channel: "B")
        XCTAssertEqual(restored.account.rooms["B"]?.unread, 3)
        restored.reachedEnd(true, channel: "B")
        XCTAssertEqual(restored.account.rooms["B"]?.unread, 0)
    }

    func testOfflineHistoryThumbnailsAndAccountCleanup() async throws {
        let api = Stub()
        let storage = Storage(namespace: "ChannelChatTests." + UUID().uuidString)
        let store = ChatStore(api: api, storage: storage)
        await store.login("Student", "demo")
        await store.loadChannels()
        api.page = try (1...20).map(post)
        await store.load("A")
        let disk = AccountDisk(namespace: storage.service, user: "Student")
        let renderer = UIGraphicsImageRenderer(size: CGSize(width: 4, height: 4))
        api.imageData = renderer.pngData { _ in }
        _ = try await store.image("pic", full: false)
        XCTAssertEqual(api.imageCalls, 1)
        let restored = ChatStore(api: api, storage: storage)
        restored.connectionChanged(false)
        await restored.loadChannels()
        await restored.load("A")
        XCTAssertEqual(restored.channels, ["A", "B"])
        XCTAssertEqual(restored.timeline("A").posts.count, 20)
        XCTAssertNotNil(restored.timeline("A").error)
        let thumb = try await restored.image("pic", full: false)
        XCTAssertGreaterThan(thumb.size.width, 0)
        XCTAssertEqual(api.imageCalls, 1)
        await restored.load("B")
        XCTAssertEqual(restored.timeline("B").error, L("Этот чат ещё не загружен"))
        restored.end()
        XCTAssertNil(try disk.read())
        XCTAssertNil(disk.image("thumb/pic"))
    }
}

extension StateTests {
    func testBurstArrivalsCountOnceAcrossPollingPages() async throws {
        let api = Stub()
        let store = await start(api)
        defer { store.end() }
        api.page = [Post(id: 1, sender: "Alex", text: "baseline")]
        await store.load("A")
        api.page += (2...46).map { Post(id: Int64($0), sender: "Alex", text: "new") }
        for expected in [20, 40, 45, 45] {
            await store.load("A", refresh: true, polling: true)
            XCTAssertEqual(store.account.rooms["A"]?.unread, expected)
        }
        XCTAssertEqual(store.timeline("A").posts.count, 46)
    }
}

extension StateTests {
    func testLatestPageWithGapDoesNotSkipUnreadOrNotifyTwice() async {
        let api = Stub()
        let store = await start(api)
        defer { store.end() }
        api.page = [Post(id: 1, sender: "Alex", text: "baseline")]
        await store.load("A")
        let burst = (2...46).map { Post(id: Int64($0), sender: "Alex", text: "new") }
        api.page = Array(burst.suffix(20))
        await store.load("A", refresh: true)
        XCTAssertEqual(store.account.rooms["A"]?.watermark, 1)
        api.page = burst
        for expected in [20, 40, 45, 45] {
            await store.load("A", refresh: true, polling: true)
            XCTAssertEqual(store.account.rooms["A"]?.unread, expected)
        }
        XCTAssertEqual(store.timeline("A").posts.count, 46)
    }

    func testDenialAndReadingOlderMessagesKeepChatUsable() async {
        let api = Stub()
        let store = await start(api)
        defer { store.end() }
        await store.toggleAlerts { false }
        XCTAssertFalse(store.account.alerts)
        XCTAssertNotNil(store.notice)
        api.page = [Post(id: 1, sender: "Alex", text: "baseline")]
        await store.load("A")
        store.selected = "A"
        let state = store.timeline("A")
        state.anchor = "s1"
        store.reachedEnd(false, channel: "A")
        api.page.append(Post(id: 2, sender: "Alex", text: "new"))
        await store.load("A", refresh: true)
        XCTAssertEqual(store.account.rooms["A"]?.unread, 1)
        XCTAssertEqual(state.anchor, "s1")
        XCTAssertFalse(store.shouldPresent("A", user: "Student", namespace: store.storage.service))
        await store.toggleAlerts { true }
        XCTAssertFalse(store.shouldPresent("A", user: "Student", namespace: store.storage.service))
        store.reachedEnd(true, channel: "A")
        XCTAssertEqual(store.account.rooms["A"]?.unread, 0)
        store.edit("hello", in: "A")
        await store.send("A")
        XCTAssertEqual(api.sent, ["A/hello"])
    }

    func testConcurrentRefreshSharesOneRequestAndCanRetry() async throws {
        let api = Stub()
        let store = await start(api)
        defer { store.end() }
        let started = expectation(description: "history request in flight")
        var response: CheckedContinuation<[Post], Never>?
        api.onHistory = { _ in await withCheckedContinuation { response = $0; started.fulfill() } }
        let first = Task { await store.load("A", refresh: true) }
        await fulfillment(of: [started], timeout: 3)
        await store.load("A", refresh: true, polling: true)
        XCTAssertEqual(api.historyCalls, ["A"])
        response?.resume(returning: [try post(1)])
        await first.value
        api.onHistory = nil
        api.historyError = .network
        await store.load("A", refresh: true)
        XCTAssertEqual(store.timeline("A").error, L("Показана сохранённая переписка"))
        api.historyError = nil
        api.page = [try post(2)]
        await store.load("A", refresh: true)
        XCTAssertNil(store.timeline("A").error)
        XCTAssertEqual(store.timeline("A").posts.map(\.id), [1, 2])
    }

    func testRemovingUnconfirmedItemKeepsServerCopy() async {
        let api = Stub()
        let store = await start(api)
        defer { store.end() }
        api.onSend = {
            api.page.append(Post(id: 150, sender: "Student", text: "paid"))
            throw ChatError.network
        }
        store.edit("paid", in: "A")
        await store.send("A")
        guard let item = store.timeline("A").pending.first else { return XCTFail("Missing unconfirmed item") }
        await store.load("A", refresh: true)
        store.change(item.id, channel: "A", text: nil)
        await store.load("A", refresh: true)
        XCTAssertEqual(store.timeline("A").posts.map(\.id), [150])
        XCTAssertTrue(store.timeline("A").pending.isEmpty)
        XCTAssertEqual(api.sendCalls, 1)
    }

    func testDiskHistoryLimitsAndImageEviction() async throws {
        let api = Stub()
        let store = await start(api)
        defer { store.end() }
        let disk = AccountDisk(namespace: store.storage.service, user: "Student")
        for group in 0..<11 {
            api.page = try (1...20).map { try post(20 * group + $0) }
            await store.load("A", refresh: true, polling: true)
        }
        XCTAssertEqual(try disk.read()?.rooms["A"]?.posts.map(\.id), (21...220).map(Int64.init))
        var snapshot = store.account
        for position in 0..<21 {
            var room = RoomCache()
            room.posts = [try post(position)]
            room.hasCachedPage = true
            room.touched = Date(timeIntervalSince1970: TimeInterval(position))
            room.unread = 5
            snapshot.rooms[String(position)] = room
        }
        snapshot.limitHistory()
        XCTAssertEqual(snapshot.rooms.values.filter { !$0.posts.isEmpty }.count, 20)
        XCTAssertFalse(snapshot.rooms["0"]?.hasCachedPage ?? true)
        XCTAssertEqual(snapshot.rooms["0"]?.unread, 5)
        let bytes = Data(repeating: 1, count: AccountDisk.imageLimit / 2)
        try disk.cacheImage(bytes, key: "old")
        try disk.cacheImage(bytes, key: "keep")
        XCTAssertNotNil(disk.image("keep"))
        try disk.cacheImage(Data([3]), key: "new")
        XCTAssertNil(disk.image("old"))
        XCTAssertNotNil(disk.image("keep"))
        XCTAssertEqual(disk.image("new"), Data([3]))
    }
}

extension StateTests {
    func testActivePollingRepeatsAndRechecksOnForeground() async {
        let api = Stub()
        let store = await start(api)
        defer { store.end() }
        let first = expectation(description: "Initial check")
        let periodic = expectation(description: "Next foreground poll")
        var polls = 0
        api.onHistory = { channel in
            if channel == "A" {
                polls += 1
                if polls == 1 { first.fulfill() }
                if polls == 2 { periodic.fulfill() }
            }
            return [Post(id: Int64(polls), sender: "Alex", text: "update")]
        }
        let running = Task { await store.runChecks() }
        await fulfillment(of: [first], timeout: 5)
        await fulfillment(of: [periodic], timeout: 40)
        store.active = false
        running.cancel()
        await running.value
        await store.runChecks()
        XCTAssertEqual(polls, 2)
        let resumed = expectation(description: "Immediate check when active again")
        api.onHistory = { _ in
            if polls == 2 { resumed.fulfill() }
            polls += 1
            return []
        }
        store.active = true
        let foreground = Task { await store.runChecks() }
        await fulfillment(of: [resumed], timeout: 5)
        foreground.cancel()
        await foreground.value
    }
}

extension StateTests {
    func testUnresponsiveHTTPServerKeepsCacheAndRequiresManualRetry() async throws {
        // A real TCP listener accepts connections but never returns an HTTP
        // response, so the client cannot determine if the POST succeeded.
        let fd = socket(AF_INET, SOCK_STREAM, 0)
        XCTAssertGreaterThanOrEqual(fd, 0)
        guard fd >= 0 else { return }
        defer { close(fd) }
        var address = sockaddr_in()
        address.sin_len = UInt8(MemoryLayout<sockaddr_in>.size)
        address.sin_family = sa_family_t(AF_INET)
        address.sin_addr.s_addr = inet_addr("127.0.0.1")
        var length = socklen_t(MemoryLayout<sockaddr_in>.size)
        let ready = withUnsafeMutablePointer(to: &address) { pointer in
            pointer.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                bind(fd, $0, length) == 0 && listen(fd, 8) == 0 && getsockname(fd, $0, &length) == 0
            }
        }
        XCTAssertTrue(ready)
        guard ready else { return }
        let url = try XCTUnwrap(URL(string: "http://127.0.0.1:\(UInt16(bigEndian: address.sin_port))"))
        let seed = Stub()
        let cached = await start(seed)
        await cached.loadChannels()
        seed.page = [try post(1)]
        await cached.load("A")
        let client = ChatStore(api: ChatAPI(base: url, timeout: 2), storage: cached.storage)
        defer { client.end(expired: true); cached.end() }
        await client.loadChannels(refresh: true)
        await client.load("A", refresh: true)
        XCTAssertEqual(client.channels, ["A", "B"])
        XCTAssertEqual(client.timeline("A").posts.map(\.id), [1])
        XCTAssertEqual(client.timeline("A").error, L("Показана сохранённая переписка"))
        client.edit("offline", in: "A")
        await client.send("A")
        XCTAssertEqual(client.timeline("A").pending.map(\.status), [.uncertain])
        XCTAssertEqual(client.drafts["A"], "offline")
    }
}
