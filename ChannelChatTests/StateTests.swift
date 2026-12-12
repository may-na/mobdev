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

    func login(_ name: String, _ password: String) async throws -> Session { Session(name: name, token: UUID().uuidString) }
    func channels(_ session: Session) async throws -> [String] { ["A", "B"] }
    func history(_ channel: String, before cursor: Int64?, session: Session) async throws -> [Post] {
        historyCalls.append(channel)
        if let historyError { throw historyError }
        if let onHistory { return try await onHistory(channel) }
        return page
    }
    func send(_ text: String, to channel: String, session: Session) async throws -> Int64 {
        sendCalls += 1
        if let onSend { return try await onSend() }
        return 42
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
        XCTAssertEqual(store.timeline("A").confirmedIDs, [42])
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
