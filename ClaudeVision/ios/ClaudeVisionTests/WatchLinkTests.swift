import UIKit
import XCTest
@testable import ClaudeVision

@MainActor
final class WatchLinkTests: XCTestCase {
    private func link(paired: Bool = true, shoot: (() async throws -> Data)? = nil) -> WatchLink {
        FakeCloud.reset()
        let keys = MemoryKeys(paired ? "k" : nil), cloud = FakeCloud.make(keys: keys)
        let outbox = PictureOutbox(cloud: cloud, folder: FileManager.default.temporaryDirectory.appending(path: UUID().uuidString))
        return WatchLink(keys: keys, cloud: cloud, outbox: outbox, shoot: shoot ?? {
            UIGraphicsImageRenderer(size: CGSize(width: 1500, height: 2000)).jpegData(withCompressionQuality: 0.9) { c in
                UIColor.red.setFill()
                c.fill(CGRect(x: 0, y: 0, width: 1500, height: 2000))
            }
        })
    }

    func testHandsOverTheKey() async {
        let paired = await link().answer(["do": "status"])
        XCTAssertEqual(paired["key"] as? String, "k")
        let new = await link(paired: false).answer(["do": "status"])
        XCTAssertNil(new["key"])
    }

    func testPictureThenDocket() async throws {
        let link = link()
        FakeCloud.answer("docket-photos", .json(200, ["ok": true]))
        let taken = await link.answer(["do": "picture"])
        let preview = try XCTUnwrap(taken["preview"] as? Data)
        XCTAssertLessThan(preview.count, 60_000, "a watch message holds about 65 KB")
        let id = try XCTUnwrap(taken["id"] as? String)
        let sent = await link.answer(["do": "docket", "id": id])
        XCTAssertEqual(sent["note"] as? String, "It's in Docket.")
        XCTAssertEqual(FakeCloud.calls.map(\.function), ["docket-photos"])
        let again = await link.answer(["do": "docket", "id": id])
        XCTAssertNotNil(again["problem"])
    }

    func testAsksAboutThePicture() async throws {
        let link = link()
        FakeCloud.answer("glasses", .json(200, ["reply": "Four.", "drawing": ["title": "Sum"]]))
        let taken = await link.answer(["do": "picture"])
        let out = await link.answer(["do": "ask", "id": taken["id"] ?? "", "text": "Solve this", "history": [["role": "user", "text": "Hi"], ["role": "assistant", "text": "Hello."]]])
        XCTAssertEqual(out["reply"] as? String, "Four.")
        let body = try XCTUnwrap(FakeCloud.calls.first?.body)
        XCTAssertNotNil(body["image"])
        XCTAssertEqual(body["device"] as? String, "watch")
        XCTAssertNotNil(out["drawing"] as? Data)
        XCTAssertEqual((body["history"] as? [Any])?.count, 2)
    }

    func testSaysWhatWentWrong() async {
        let link = link(shoot: { throw GlassesProblem.notNearby })
        let out = await link.answer(["do": "picture"])
        XCTAssertEqual(out["problem"] as? String, GlassesProblem.notNearby.errorDescription)
        let unknown = await link.answer(["do": "dance"])
        XCTAssertNotNil(unknown["problem"])
    }

    func testOldSettingsStillLoad() throws {
        let old = Data(#"{"speechPauseThreshold":2,"handsFree":false,"elevenLabsAPIKey":"","elevenLabsVoiceId":"x"}"#.utf8)
        let config = try JSONDecoder().decode(ClaudeConfig.self, from: old)
        XCTAssertFalse(config.handsFree)
        XCTAssertNil(config.muted)
    }
}
