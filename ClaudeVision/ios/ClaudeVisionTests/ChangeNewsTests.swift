import XCTest
@testable import ClaudeVision

@MainActor
final class ChangeNewsTests: XCTestCase {
    private let suite = "ChangeNewsTests"
    private var store: UserDefaults!
    private var shown: [String] = []

    override func setUp() async throws {
        FakeCloud.reset()
        store = UserDefaults(suiteName: suite)
        store.removePersistentDomain(forName: suite)
    }

    override func tearDown() async throws { store.removePersistentDomain(forName: suite) }

    private func news() -> ChangeNews { ChangeNews(cloud: FakeCloud.make(), store: store, post: { item, _ in self.shown.append(item.id) }) }

    private func answer(_ ids: [String], waiting: Int = 0) -> FakeCloud.Answer {
        .json(200, ["news": ids.map { ["id": $0, "text": "News \($0)."] }, "waiting": waiting])
    }

    func testTellsEachThingOnce() async throws {
        FakeCloud.answer("glasses", answer(["old"], waiting: 1), answer(["old", "new", "new:stuck"]))
        let first = news()
        try await first.check()
        XCTAssertEqual(FakeCloud.calls[0].body["action"] as? String, "news")
        XCTAssertTrue(first.isWaiting)
        XCTAssertNil(first.next(), "what was there before this app is old")
        try await first.check()
        XCTAssertFalse(first.isWaiting)
        XCTAssertEqual(first.next()?.text, "News new.")
        let later = news() // the app was closed before the second one was told
        try await later.check()
        XCTAssertEqual(later.next()?.id, "new:stuck")
        try await later.check()
        XCTAssertNil(later.next())
    }

    func testWithoutInternetNothingIsLost() async throws {
        FakeCloud.answer("glasses", .offline, answer([]), answer(["a"]))
        let latest = news()
        latest.expect()
        do { try await latest.check(); XCTFail("should throw") } catch {}
        XCTAssertTrue(latest.isWaiting)
        try await latest.check()
        try await latest.check()
        XCTAssertEqual(latest.next()?.id, "a")
    }

    func testTheSessionReadsItOut() async throws {
        FakeCloud.answer("glasses", answer([], waiting: 1), answer(["a"]))
        let cloud = FakeCloud.make(), folder = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        let session = SessionViewModel(cloud: cloud, outbox: PictureOutbox(cloud: cloud, folder: folder), glasses: Glasses(), speech: SpeechManager(), news: news())
        session.config.voice = Voice.iPhone.id // quick to start
        session.config.muted = false
        var wait = await session.tellNews()
        XCTAssertEqual(wait, 60)
        XCTAssertTrue(session.transcript.isEmpty)
        session.state = .listening
        wait = await session.tellNews()
        XCTAssertEqual(wait, 5)
        XCTAssertTrue(session.transcript.isEmpty, "never while he is talking")
        session.state = .idle
        _ = await session.tellNews()
        XCTAssertEqual(session.transcript.map(\.text), ["News a."])
        XCTAssertEqual(shown, ["a"])
        // What he says next is an answer to it.
        for _ in 0..<500 where session.state == .speaking { try await Task.sleep(for: .milliseconds(20)) }
        XCTAssertNotEqual(session.state, .speaking)
        FakeCloud.answer("glasses", .json(200, ["reply": "Okay."]))
        await session.handle("yes")
        let history = FakeCloud.calls.last?.body["history"] as? [[String: Any]]
        XCTAssertEqual(history?.last?["text"] as? String, "News a.")
        session.speechManager.stop()
        session.state = .idle
        FakeCloud.answer("glasses", answer(["a"]))
        wait = await session.tellNews()
        XCTAssertEqual(wait, 600)
        XCTAssertEqual(session.transcript.count, 3)
    }

    func testKnowsWhenAChangeWasSent() async throws {
        FakeCloud.answer("glasses", .json(200, ["reply": "On its way.", "did": ["request_change"]]), .json(200, ["reply": "Hi.", "did": []]))
        let cloud = FakeCloud.make()
        let sent = try await cloud.ask("Make it blue", image: nil, history: [], style: "")
        XCTAssertTrue(sent.sentChange)
        let other = try await cloud.ask("Hi", image: nil, history: [], style: "")
        XCTAssertFalse(other.sentChange)
    }
}
