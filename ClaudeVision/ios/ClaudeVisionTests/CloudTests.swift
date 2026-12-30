import UIKit
import XCTest
@testable import ClaudeVision

final class CloudTests: XCTestCase {
    override func setUp() { FakeCloud.reset() }

    func testPairing() async throws {
        let keys = MemoryKeys(nil), cloud = FakeCloud.make(keys: keys)
        FakeCloud.answer("docket", .json(403, ["error": "That code didn't work."]), .json(200, ["key": "device-key"]))
        do { try await cloud.pair(code: "AAAA-1111"); XCTFail("should refuse") } catch { XCTAssertEqual(error.localizedDescription, "That code didn't work.") }
        XCTAssertFalse(cloud.isPaired)
        try await cloud.pair(code: "BBBB-2222")
        XCTAssertEqual(keys.key, "device-key")
        XCTAssertNil(FakeCloud.calls[1].key)
        XCTAssertEqual(FakeCloud.calls[1].body["code"] as? String, "BBBB-2222")
    }

    func testAsking() async throws {
        FakeCloud.answer("glasses", .json(200, ["reply": "Done."]), .json(200, ["error": "no_credit", "reply": "Your Anthropic account is out of credit."]), .json(401, ["error": "not paired"]), .offline)
        let cloud = FakeCloud.make()
        let reply = try await cloud.ask("hi", image: Data([1, 2, 3]), history: [Turn(role: .user, text: "a"), Turn(role: .assistant, text: "b")], style: "s")
        XCTAssertEqual(reply.reply, "Done.")
        XCTAssertEqual(reply.actions, [])
        let body = FakeCloud.calls[0].body
        XCTAssertEqual(FakeCloud.calls[0].key, "k")
        XCTAssertEqual(body["image"] as? String, "AQID")
        XCTAssertEqual(body["can"] as? [String], ["timer", "update", "news"])
        XCTAssertNotNil(body["build"] as? Int)
        XCTAssertNotNil(body["open"] as? Bool)
        XCTAssertEqual((body["history"] as? [[String: Any]])?.map { $0["role"] as? String }, ["user", "assistant"])
        for expected in ["Your Anthropic account is out of credit.", "This phone isn't paired with Docket any more. Pair it again in Settings.", "I can't reach the internet right now."] {
            do { _ = try await cloud.ask("hi", image: nil, history: [], style: ""); XCTFail("should throw") } catch { XCTAssertEqual(error.localizedDescription, expected) }
        }
    }

    @MainActor func testHeyClaudeWakesTheCloud() async throws {
        FakeCloud.answer("glasses", .offline)
        let cloud = FakeCloud.make(), folder = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        let session = SessionViewModel(cloud: cloud, outbox: PictureOutbox(cloud: cloud, folder: folder), glasses: Glasses(), speech: SpeechManager())
        session.speechManager.onWake?()
        for _ in 0..<50 where FakeCloud.calls.isEmpty { try await Task.sleep(for: .milliseconds(100)) }
        XCTAssertEqual(FakeCloud.calls.map { $0.body["action"] as? String }, ["ping"])
        XCTAssertEqual(session.state, .listening)
        XCTAssertNil(session.errorMessage, "he hears of a problem only when he asks something")
    }

    func testPicturesSurviveNoSignal() async throws {
        let folder = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        let cloud = FakeCloud.make(), outbox = PictureOutbox(cloud: cloud, folder: folder)
        FakeCloud.answer("docket-photos", .offline)
        try await outbox.add(Data([1])); try await outbox.add(Data([2]))
        var report = await outbox.send()
        XCTAssertEqual(report, .init(sent: 0, waiting: 2, problem: "I can't reach the internet right now."))

        // A new launch of the app finds them on disk. A broken one is dropped and doesn't block the other.
        FakeCloud.reset()
        FakeCloud.answer("docket-photos", .json(400, ["error": "That picture is too big or broken."]), .json(200, ["ok": true]))
        report = await PictureOutbox(cloud: cloud, folder: folder).send()
        XCTAssertEqual(report, .init(sent: 1, waiting: 0, problem: "That picture is too big or broken."))
        XCTAssertEqual(FakeCloud.calls.map { $0.body["data"] as? String }, ["AQ==", "Ag=="])
        XCTAssertEqual(FakeCloud.calls[0].body["mime"] as? String, "image/jpeg")
    }

    func testTwoSendsAtOnceSendEachPictureOnce() async throws {
        let outbox = PictureOutbox(cloud: FakeCloud.make(), folder: FileManager.default.temporaryDirectory.appending(path: UUID().uuidString))
        FakeCloud.answer("docket-photos", .json(200, ["ok": true]))
        for i in 0..<5 { try await outbox.add(Data([UInt8(i)])) }
        async let a = outbox.send()
        async let b = outbox.send()
        async let c = outbox.send()
        let sent = await [a, b, c].map(\.sent).reduce(0, +)
        XCTAssertEqual(sent, 5)
        XCTAssertEqual(FakeCloud.calls.count, 5)
    }

    func testBigPicturesAreMadeSmaller() throws {
        let jpeg = try XCTUnwrap(Pictures.jpeg(from: testPicture(width: 3024, height: 4032), side: 2000))
        let image = try XCTUnwrap(UIImage(data: jpeg))
        XCTAssertEqual(image.size.height, 2000)
        XCTAssertEqual(image.size.width, 1500)
        XCTAssertLessThan(jpeg.count, 6_000_000)
        XCTAssertNil(Pictures.jpeg(from: Data([1, 2, 3]), side: 100))
    }
}

func testPicture(width: CGFloat, height: CGFloat) -> Data {
    let format = UIGraphicsImageRendererFormat()
    format.scale = 1
    return UIGraphicsImageRenderer(size: CGSize(width: width, height: height), format: format).jpegData(withCompressionQuality: 0.9) { context in
        UIColor.orange.setFill()
        context.fill(CGRect(x: 0, y: 0, width: width, height: height))
        ("x² + 5x + 6 = 0" as NSString).draw(at: CGPoint(x: 40, y: 40), withAttributes: [.font: UIFont.systemFont(ofSize: 80)])
    }
}
