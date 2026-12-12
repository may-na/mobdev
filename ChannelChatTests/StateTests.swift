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
    func image(_ path: String, full: Bool, session: Session) async throws -> Data { throw ChatError.invalid }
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
        try disk.cacheImage(renderer.pngData { _ in }, key: "thumb/pic")
        let restored = ChatStore(api: api, storage: storage)
        restored.connectionChanged(false)
        await restored.loadChannels()
        await restored.load("A")
        XCTAssertEqual(restored.channels, ["A", "B"])
        XCTAssertEqual(restored.timeline("A").posts.count, 20)
        XCTAssertNotNil(restored.timeline("A").error)
        let thumb = try await restored.image("pic", full: false)
        XCTAssertEqual(thumb.size.width > 0, true)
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
