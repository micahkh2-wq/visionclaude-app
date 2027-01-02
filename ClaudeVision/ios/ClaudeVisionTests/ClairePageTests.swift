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

    func testThePagesButtonsStayInTheApp() async {
        let none = await page.handle(["action": "mic"])
        XCTAssertNotNil(none["error"])
        var heard: [String] = []
        page.here = { action, text in heard.append(action + text); return ["ok": true] }
        for action in ClairePage.local.sorted() { _ = await page.handle(["action": action, "text": "!"]) }
        XCTAssertEqual(heard, ClairePage.local.sorted().map { $0 + "!" })
        XCTAssertTrue(FakeCloud.calls.isEmpty)
        XCTAssertTrue(ClairePage.local.isDisjoint(with: ClairePage.allowed))
    }

    func testGoingAheadWithoutAskingNeedsAYesOutsideThePage() async {
        FakeCloud.answer("claire", .json(200, ["ok": true]))
        let change = ["action": "change", "what": "permit", "id": "email", "level": "go", "name": "Send email"]
        let no = await page.handle(change)
        XCTAssertEqual(no["kept"] as? Bool, true)
        XCTAssertTrue(FakeCloud.calls.isEmpty)
        var asked = ""
        page.confirm = { asked = $0.detail; return true }
        let yes = await page.handle(change)
        XCTAssertEqual(yes["ok"] as? Bool, true)
        XCTAssertTrue(asked.hasPrefix("Send email."))
        page.confirm = { _ in XCTFail("more care needs no question"); return false }
        _ = await page.handle(["action": "change", "what": "permit", "id": "email", "level": "never"])
        XCTAssertEqual(FakeCloud.calls.count, 2)
    }

    func testANewTextForWhatSheMayDoIsShownOutsideThePageFirst() async {
        FakeCloud.answer("claire", .json(200, ["ok": true]))
        let text = "Send email: go ahead\n\n  Buy things: never \u{201C}ever\u{201D}\n" + String(repeating: "More. ", count: 400)
        let change: [String: Any] = ["action": "change", "what": "permits", "id": "text", "text": text, "asked": "yes"]
        var shown: [ClairePage.Question] = []
        page.confirm = { shown.append($0); return false }
        let no = await page.handle(change)
        XCTAssertEqual(no["kept"] as? Bool, true)
        XCTAssertTrue(FakeCloud.calls.isEmpty, "Cancel sends nothing")
        page.confirm = { shown.append($0); return true }
        let yes = await page.handle(change)
        XCTAssertEqual(yes["ok"] as? Bool, true)
        XCTAssertEqual(shown.map(\.detail), [text, text], "all of it")
        XCTAssertEqual([shown[0].title, shown[0].yes, shown[0].no], ["Change Claire's instructions?", "Save", "Cancel"])
        XCTAssertEqual(FakeCloud.calls.count, 1)
        XCTAssertEqual(FakeCloud.calls[0].body["text"] as? String, text)
        XCTAssertEqual(FakeCloud.calls[0].body["what"] as? String, "permits")
        XCTAssertEqual(FakeCloud.calls[0].body["asked"] as? String, "yes")
    }

    func testTheQuestionShowsWhatChanges() async {
        FakeCloud.answer("claire", .json(200, ["permissions": ["text": "Be calm.\nSend email: ask me first\nGmail: yes"]]))
        _ = await page.handle(["action": "view"])
        var shown = ""
        page.confirm = { shown = $0.detail; return false }
        _ = await page.handle(["action": "change", "what": "permits", "text": "Be calm.\nSend email: go ahead\n\nGmail: yes\nCall me boss."])
        XCTAssertEqual(shown, "New:\nSend email: go ahead\nCall me boss.\n\nGone:\nSend email: ask me first")
    }

    func testThePageCantSayThatHeWasAsked() async {
        FakeCloud.answer("claire", .json(200, ["ok": true]))
        page.confirm = { _ in true }
        for action in ClairePage.allowed.sorted() { _ = await page.handle(["action": action, "what": "teach", "asked": "yes"]) }
        _ = await page.handle(["action": "change", "what": "permit", "id": "email", "level": "go", "asked": "yes"])
        _ = await page.handle(["action": "change", "what": "permits", "text": ["not", "a text"], "asked": "yes"] as [String: Any])
        XCTAssertEqual(FakeCloud.calls.count, ClairePage.allowed.count + 2)
        XCTAssertTrue(FakeCloud.calls.allSatisfy { $0.body["asked"] == nil })
    }
}
