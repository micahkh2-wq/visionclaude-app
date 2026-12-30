import XCTest
@testable import ClaudeVision

@MainActor
final class SelfUpdateTests: XCTestCase {
    override func setUp() async throws { FakeCloud.reset() }

    func testTheLinkSaysWhatToUpdateAndWhereFrom() async throws {
        FakeCloud.answer("glasses-updates", .json(200, ["token": "a.b"]))
        let link = try await SelfUpdate.link(cloud: FakeCloud.make(), bundleID: "x.y.TEAM")
        let parts = try XCTUnwrap(URLComponents(url: link, resolvingAgainstBaseURL: false))
        XCTAssertEqual(parts.scheme, "sidestore")
        XCTAssertEqual(parts.host, "autoupdate")
        let query = Dictionary(uniqueKeysWithValues: (parts.queryItems ?? []).map { ($0.name, $0.value ?? "") })
        XCTAssertEqual(query["app"], "x.y.TEAM")
        XCTAssertEqual(query["token"], "a.b")
        XCTAssertTrue(query["feed"]?.hasPrefix("https://") == true && query["feed"]?.hasSuffix("/glasses-updates") == true)
        XCTAssertEqual(FakeCloud.calls[0].body["action"] as? String, "token")
    }

    func testAConversationComesBeforeAnUpdate() {
        let cloud = FakeCloud.make(), folder = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        let session = SessionViewModel(cloud: cloud, outbox: PictureOutbox(cloud: cloud, folder: folder), glasses: Glasses(), speech: SpeechManager())
        XCTAssertEqual(session.heardFromSideStore("ping"), "here")
        for state in [SessionState.listening, .looking, .thinking, .speaking] {
            session.state = state
            XCTAssertEqual(session.heardFromSideStore("prepare"), "busy", state.rawValue)
            XCTAssertEqual(session.state, state)
        }
        session.state = .waiting
        XCTAssertEqual(session.heardFromSideStore("prepare"), "ready")
        XCTAssertEqual(session.state, .idle, "the microphone is off, also while the app is on screen")
        session.resume()
        XCTAssertEqual(session.state, .idle, "and stays off")
        XCTAssertNil(session.heardFromSideStore("cancel"))
        XCTAssertNil(session.heardFromSideStore("something else"))
    }

    func testAnswersOverDarwinNotifications() async throws {
        let answered = expectation(forNotification: .init("answered"), object: nil)
        CFNotificationCenterAddObserver(CFNotificationCenterGetDarwinNotifyCenter(), nil, { _, _, _, _, _ in
            NotificationCenter.default.post(name: .init("answered"), object: nil)
        }, "test.selfupdate.update.here" as CFString, nil, .deliverImmediately)
        UpdateSignals.shared.start(bundleID: "test.selfupdate") { $0 == "ping" ? "here" : nil }
        CFNotificationCenterPostNotification(CFNotificationCenterGetDarwinNotifyCenter(), CFNotificationName("test.selfupdate.update.ping" as CFString), nil, nil, true)
        await fulfillment(of: [answered], timeout: 10)
    }
}
