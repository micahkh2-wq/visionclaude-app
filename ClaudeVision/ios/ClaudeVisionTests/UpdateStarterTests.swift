import XCTest
@testable import ClaudeVision

@MainActor
final class UpdateStarterTests: XCTestCase {
    private let suite = "UpdateStarterTests"
    private var store: UserDefaults!
    private var onScreen = true, opens = true
    private var opened: [URL] = [], reminders = 0

    override func setUp() async throws {
        FakeCloud.reset()
        store = UserDefaults(suiteName: suite)
        store.removePersistentDomain(forName: suite)
    }

    override func tearDown() async throws { store.removePersistentDomain(forName: suite) }

    private func starter(installed: Int = 22) -> UpdateStarter {
        UpdateStarter(installed: installed, store: store, isOnScreen: { self.onScreen },
                      open: { self.opened.append($0); return self.opens }, remind: { self.reminders += 1 })
    }

    func testStartsOnceWhenOnScreen() async throws {
        let updater = starter()
        try await updater.startIfWaiting()
        XCTAssertEqual(opened, [], "nobody asked")
        await updater.want(23)
        try await updater.startIfWaiting()
        try await updater.startIfWaiting()
        XCTAssertEqual(opened.map(\.absoluteString), ["shortcuts://run-shortcut?name=Update%20VisionClaude"])
        XCTAssertEqual(reminders, 0)
    }

    func testWaitsForHimWhenNotOnScreen() async throws {
        onScreen = false
        await starter().want(23)
        try await starter().startIfWaiting()
        XCTAssertEqual(opened, [])
        XCTAssertEqual(reminders, 1)
        onScreen = true
        XCTAssertFalse(starter(installed: 23).isWaiting, "installed in another way meanwhile")
        try await starter().startIfWaiting() // also after the app was closed
        XCTAssertEqual(opened.count, 1)
    }

    func testSaysSoWhenShortcutsDoesNotOpen() async {
        opens = false
        let updater = starter()
        await updater.want(23)
        do { try await updater.startIfWaiting(); XCTFail("should throw") } catch { XCTAssertTrue(error.localizedDescription.contains("Hey Siri")) }
        XCTAssertFalse(updater.isWaiting)
    }

    func testAskingTheGlassesStartsItAfterTheAnswer() async throws {
        FakeCloud.answer("glasses", .json(200, ["reply": "It's starting.", "phone": [["do": "update", "build": 23]]]))
        let cloud = FakeCloud.make(), folder = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        let session = SessionViewModel(cloud: cloud, outbox: PictureOutbox(cloud: cloud, folder: folder), glasses: Glasses(), speech: SpeechManager(), updater: starter())
        await session.handle("Install the update")
        XCTAssertEqual(session.transcript.last?.text, "It's starting.")
        if session.state == .speaking {
            XCTAssertEqual(opened, [], "the answer comes first")
            session.speechManager.onSpeechFinished?()
        }
        for _ in 0..<50 where opened.isEmpty { try await Task.sleep(for: .milliseconds(100)) }
        XCTAssertEqual(opened, [UpdateStarter.link])
        session.speechManager.stop()
    }

    func testTheAppStopsListeningWhileItIsBeingReplaced() async throws {
        let cloud = FakeCloud.make(), folder = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        let session = SessionViewModel(cloud: cloud, outbox: PictureOutbox(cloud: cloud, folder: folder), glasses: Glasses(), speech: SpeechManager(), updater: starter())
        onScreen = false
        session.state = .waiting
        session.wentAway()
        XCTAssertEqual(session.state, .waiting, "no update: it keeps listening in a pocket")
        session.makeWayForUpdate()
        XCTAssertEqual(session.state, .idle)
        XCTAssertEqual(session.speechManager.mode, .off)
        session.state = .speaking // an answer that was still on its way
        session.speechManager.onSpeechFinished?()
        XCTAssertEqual(session.state, .idle, "doesn't listen for a follow-up")

        onScreen = true // looking at the app meanwhile
        session.state = .waiting
        session.wentAway()
        XCTAssertEqual(session.state, .waiting)
        onScreen = false
        session.wentAway()
        XCTAssertEqual(session.state, .idle)
    }

    func testItStartsWhenHeComesBack() async throws {
        onScreen = false
        FakeCloud.answer("glasses", .json(200, ["reply": "Tap the notification.", "phone": [["do": "update", "build": 23]]]))
        let cloud = FakeCloud.make(), folder = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        let session = SessionViewModel(cloud: cloud, outbox: PictureOutbox(cloud: cloud, folder: folder), glasses: Glasses(), speech: SpeechManager(), updater: starter())
        await session.handle("Install the update")
        session.speechManager.onSpeechFinished?()
        session.speechManager.stop()
        await session.startWaitingUpdate()
        XCTAssertEqual(opened, [])
        XCTAssertEqual(reminders, 1)
        onScreen = true
        await session.startWaitingUpdate()
        for _ in 0..<50 where opened.isEmpty { try await Task.sleep(for: .milliseconds(100)) }
        XCTAssertEqual(opened, [UpdateStarter.link])
    }
}
