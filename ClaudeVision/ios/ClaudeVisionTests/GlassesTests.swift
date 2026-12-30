import MWDATCore
import MWDATMockDevice
import XCTest
@testable import ClaudeVision

/// The whole path with Meta's simulated glasses: a spoken request, the picture, and what reaches the cloud.
@MainActor
final class GlassesTests: XCTestCase {
    private var pair: (any MockGlasses)!
    private var glasses: Glasses!
    private var session: SessionViewModel!

    override func setUp() async throws {
        FakeCloud.reset()
        FakeCloud.answer("docket-photos", .json(200, ["ok": true]))
        FakeCloud.answer("glasses", .json(200, ["reply": "It says x squared plus five x plus six."]))
        if let problem = Glasses.startProblem { throw CloudError(message: "Meta toolkit didn't start: \(problem)") }
        MockDeviceKit.shared.enable()
        pair = try MockDeviceKit.shared.pairGlasses(model: .rayBanMeta)
        let video = try XCTUnwrap(Bundle(for: Self.self).url(forResource: "plant", withExtension: "mp4"), "CI downloads this from Meta's sample")
        let photo = FileManager.default.temporaryDirectory.appending(path: "photo.jpg")
        try testPicture(width: 1200, height: 1600).write(to: photo)
        pair.services.camera.setCameraFeed(fileURL: video)
        pair.services.camera.setCapturedImage(fileURL: photo)
        pair.services.cameraCapture.setCapturedPhoto(fileURL: photo)
        pair.powerOn(); pair.unfold(); pair.don()
        try await Task.sleep(for: .seconds(1))

        glasses = Glasses()
        glasses.start()
        let cloud = FakeCloud.make()
        let folder = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        session = SessionViewModel(cloud: cloud, outbox: PictureOutbox(cloud: cloud, folder: folder), glasses: glasses, speech: SpeechManager())
        for _ in 0..<50 where !glasses.isRegistered { try await Task.sleep(for: .milliseconds(100)) }
        XCTAssertTrue(glasses.isRegistered)
    }

    override func tearDown() async throws {
        session.speechManager.stop()
        session = nil
        glasses = nil
        await MockDeviceKit.shared.disable()
        pair = nil
    }

    private var said: [String] { session.transcript.filter { $0.role == .assistant }.map(\.text) }

    func testTakeAPictureLandsInDocket() async throws {
        await session.handle("Take a picture")
        XCTAssertEqual(said, ["It's in Docket."])
        XCTAssertEqual(FakeCloud.calls.map(\.function), ["docket-photos"])
        let sent = try XCTUnwrap(FakeCloud.calls[0].body["data"] as? String)
        let image = try XCTUnwrap(UIImage(data: try XCTUnwrap(Data(base64Encoded: sent))))
        XCTAssertGreaterThan(image.size.width, 100)

        // Again straight away, then the same picture once more without using the camera.
        await session.handle("Take another picture")
        await session.handle("Send that to Docket")
        XCTAssertEqual(said.count, 3)
        XCTAssertEqual(Set(said), ["It's in Docket."])
        XCTAssertEqual(FakeCloud.calls[1].body["data"] as? String, FakeCloud.calls[2].body["data"] as? String)
    }

    func testAskAboutWhatHeSeesThenFollowUp() async throws {
        await session.handle("What does this say?")
        XCTAssertEqual(said, ["It says x squared plus five x plus six."])
        XCTAssertNotNil(FakeCloud.calls[0].body["image"])

        await session.handle("How would you factor it?")
        let body = FakeCloud.calls[1].body, history = try XCTUnwrap(body["history"] as? [[String: Any]])
        XCTAssertNil(body["image"])
        XCTAssertEqual(history.count, 2)
        XCTAssertNotNil(history[0]["image"], "Claude still has the picture for the follow-up")
        XCTAssertEqual(history[1]["text"] as? String, said[0])
    }

    func testAppointmentNeedsNoCamera() async {
        pair.powerOff()
        await session.handle("I have an appointment tomorrow at 7")
        XCTAssertEqual(FakeCloud.calls.map(\.function), ["glasses"])
        XCTAssertNil(FakeCloud.calls[0].body["image"])
        XCTAssertEqual(session.state, .speaking)
    }

    func testAPictureThatFailsIsExplained() async {
        pair.services.cameraCapture.simulateCaptureFailure()
        await session.handle("Take a picture")
        XCTAssertEqual(said.count, 1)
        XCTAssertNotEqual(said.first, "It's in Docket.")
        XCTAssertTrue(FakeCloud.calls.isEmpty)
        XCTAssertFalse(session.isProcessing)
    }

    func testHeyMetaOpenVisionClaude() async throws {
        let launched = expectation(description: "listening starts")
        launched.assertForOverFulfill = false
        glasses.onVoiceLaunch = { launched.fulfill() }
        // The channel opens a moment after the glasses connect.
        for _ in 0..<10 {
            _ = pair.services.voiceInvocation.simulateLaunchAppAction()
            try await Task.sleep(for: .seconds(1))
        }
        await fulfillment(of: [launched], timeout: 1)
    }

    func testNoSignalKeepsThePicture() async {
        FakeCloud.answer("docket-photos", .offline)
        await session.handle("Take a picture")
        XCTAssertEqual(said, ["I have the picture, but it isn't in Docket yet. I can't reach the internet right now. I'll keep trying."])
        XCTAssertEqual(session.picturesWaiting, 1)
    }
}
