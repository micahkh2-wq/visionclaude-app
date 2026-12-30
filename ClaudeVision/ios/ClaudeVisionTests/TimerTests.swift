import XCTest
@testable import ClaudeVision

private final class FakeBell: Bell {
    var rings: [(time: Date, name: String)] = [], cancels = 0, problem: Error?
    func prepare() async {}
    func ring(at time: Date, name: String) async throws {
        if let problem { throw problem }
        rings.append((time, name))
    }
    func cancelAll() throws {
        cancels += 1
        rings = []
    }
}

@MainActor
final class TimerTests: XCTestCase {
    private let bell = FakeBell()
    private var session: SessionViewModel!

    override func setUp() async throws {
        FakeCloud.reset()
        let cloud = FakeCloud.make()
        let folder = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        session = SessionViewModel(cloud: cloud, outbox: PictureOutbox(cloud: cloud, folder: folder), glasses: Glasses(), speech: SpeechManager(), bell: bell)
    }

    override func tearDown() async throws {
        session.speechManager.stop()
        session = nil
    }

    private var said: String? { session.transcript.last { $0.role == .assistant }?.text }

    func testATimerRingsWhenItShould() async throws {
        FakeCloud.answer("glasses", .json(200, ["reply": "It ends at 6:34 PM.", "phone": [["do": "set_timer", "seconds": 3540, "name": "Timer"]]]))
        let before = Date()
        await session.handle("Set a timer for 59 minutes")
        let ring = try XCTUnwrap(bell.rings.first)
        XCTAssertEqual(ring.time.timeIntervalSince(before), 3540, accuracy: 5)
        XCTAssertEqual(ring.name, "Timer")
        XCTAssertEqual(said, "It ends at 6:34 PM.")
    }

    func testAChangedTimerReplacesTheOldOne() async {
        FakeCloud.answer("glasses", .json(200, ["reply": "Okay.", "phone": [["do": "set_timer", "seconds": 60]]]),
                         .json(200, ["reply": "Okay.", "phone": [["do": "cancel_timers"], ["do": "set_timer", "seconds": 120, "name": "Pasta"]]]))
        await session.handle("Set a timer for one minute")
        await session.handle("Make it two")
        XCTAssertEqual(bell.cancels, 1)
        XCTAssertEqual(bell.rings.map(\.name), ["Pasta"])
    }

    func testATimerThatDidNotStartIsNotAnnounced() async {
        bell.problem = CloudError(message: "The timer didn't start.")
        FakeCloud.answer("glasses", .json(200, ["reply": "It ends at 6:34 PM.", "phone": [["do": "set_timer", "seconds": 3540]]]))
        await session.handle("Set a timer for 59 minutes")
        XCTAssertEqual(said, "The timer didn't start.")
    }

    func testActionsThisAppDoesNotKnow() async {
        for action: [String: Any] in [["do": "dance"], ["do": "set_timer"], ["do": "set_timer", "seconds": 0], ["do": "set_timer", "seconds": 1e9]] {
            FakeCloud.answer("glasses", .json(200, ["reply": "It's set.", "phone": [action]]))
            await session.handle("Set a timer")
            XCTAssertEqual(said, "This version of the app can't do that. Install the newest one.")
        }
        XCTAssertTrue(bell.rings.isEmpty)
    }
}
