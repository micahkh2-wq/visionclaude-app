import XCTest
@testable import ClaudeVision

@MainActor
final class ClairePageTests: XCTestCase {
    private var page: ClairePage!
    private var file: URL!

    override func setUp() async throws {
        FakeCloud.reset()
        file = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString).appending(path: "claire.json")
        page = ClairePage(cloud: FakeCloud.make(), file: file)
    }

    func testThePageComesFromTheCloudAndStays() async throws {
        FakeCloud.answer("claire", .json(200, ["version": 3, "html": "<p>One</p>"]), .json(200, ["version": 3]), .json(200, ["version": 4, "html": "<p>Two</p>"]), .offline)
        XCTAssertNil(page.saved)
        let first = try await page.newer(), same = try await page.newer()
        XCTAssertEqual(first, "<p>One</p>")
        XCTAssertNil(same)
        XCTAssertEqual(FakeCloud.calls[1].body["have"] as? Int, 3)
        let second = try await page.newer()
        XCTAssertEqual(second, "<p>Two</p>")
        XCTAssertEqual(ClairePage(cloud: FakeCloud.make(), file: file).saved, "<p>Two</p>", "also without internet")
        do { _ = try await page.newer(); XCTFail("offline") } catch {}
    }

    func testThePageGetsOnlyWhatIsOnTheList() async {
        FakeCloud.answer("claire", .json(200, ["jobs": []]))
        for body in ["x", ["action": "next"], ["action": "talk me into it"], 7] as [Any] {
            let out = await page.handle(body)
            XCTAssertNotNil(out["error"])
        }
        XCTAssertTrue(FakeCloud.calls.isEmpty)
        let out = await page.handle(["action": "list"])
        XCTAssertNotNil(out["jobs"])
        XCTAssertEqual(FakeCloud.calls.first?.function, "claire")
    }

    func testGoingAheadWithoutAskingNeedsAYesOutsideThePage() async {
        FakeCloud.answer("claire", .json(200, ["ok": true]))
        let change = ["action": "change", "what": "permit", "id": "email", "level": "go", "name": "Send email"]
        let no = await page.handle(change)
        XCTAssertEqual(no["kept"] as? Bool, true)
        XCTAssertTrue(FakeCloud.calls.isEmpty)
        var asked = ""
        page.confirm = { _, detail in asked = detail; return true }
        let yes = await page.handle(change)
        XCTAssertEqual(yes["ok"] as? Bool, true)
        XCTAssertTrue(asked.hasPrefix("Send email."))
        page.confirm = { _, _ in XCTFail("more care needs no question"); return false }
        _ = await page.handle(["action": "change", "what": "permit", "id": "email", "level": "never"])
        XCTAssertEqual(FakeCloud.calls.count, 2)
    }
}
