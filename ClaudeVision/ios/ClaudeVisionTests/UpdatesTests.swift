import XCTest
@testable import ClaudeVision

final class UpdatesTests: XCTestCase {
    private let folder = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
    private var full: URL { folder.appending(path: "full") }
    private var small: URL { folder.appending(path: "small") }
    private var kept: URL { folder.appending(path: "kept") }

    override func setUpWithError() throws {
        FakeCloud.reset()
        for place in [full, small] { try FileManager.default.createDirectory(at: place, withIntermediateDirectories: true) }
        for file in EngineFiles.big { try Data(file.utf8).write(to: full.appending(path: file)) }
        for place in [full, small] { try Data("t".utf8).write(to: place.appending(path: "tokens.txt")) }
    }

    override func tearDown() { try? FileManager.default.removeItem(at: folder) }

    func testAnUpdateFindsTheVoiceThatAFullCopyKept() throws {
        let before = EngineFiles(bundled: full, kept: kept), after = EngineFiles(bundled: small, kept: kept)
        XCTAssertTrue(before.isComplete)
        XCTAssertFalse(after.isComplete)
        try after.keep()
        XCTAssertFalse(after.isComplete, "an update has nothing to keep")
        try before.keep()
        try before.keep()
        XCTAssertTrue(after.isComplete)
        XCTAssertEqual(after.url("voices.bin"), kept.appending(path: "voices.bin"))
        XCTAssertEqual(after.url("tokens.txt"), small.appending(path: "tokens.txt"))
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: kept.path).sorted(), EngineFiles.big.sorted())
        XCTAssertEqual(try URL(fileURLWithPath: kept.path).resourceValues(forKeys: [.isExcludedFromBackupKey]).isExcludedFromBackup, true)

        // A full copy with a different voice replaces the kept one, and an update leaves it alone.
        try Data("another, longer".utf8).write(to: full.appending(path: "voices.bin"))
        try before.keep()
        try after.keep()
        XCTAssertEqual(try Data(contentsOf: kept.appending(path: "voices.bin")), Data("another, longer".utf8))
    }

    private var updates: Updates { Updates(cloud: FakeCloud.make(), files: EngineFiles(bundled: full, kept: kept), installed: 7) }

    func testGetsTheLinkToANewerVersion() async throws {
        FakeCloud.answer("glasses", .json(200, ["build": 8, "url": "https://p.example/8.ipa"]))
        let link = try await updates.link()
        XCTAssertEqual(link?.absoluteString, "https://p.example/8.ipa")
        XCTAssertEqual(FakeCloud.calls[0].body["action"] as? String, "newest")
        XCTAssertEqual(FakeCloud.calls[0].body["build"] as? Int, 7)
        XCTAssertTrue(EngineFiles(bundled: small, kept: kept).isComplete, "the voice is safe before the app is replaced")
    }

    func testGivesNothingWhenItIsTheNewest() async throws {
        FakeCloud.answer("glasses", .json(200, [:]), .json(200, ["build": 7, "url": "https://p.example/7.ipa"]))
        for _ in 0..<2 {
            let link = try await updates.link()
            XCTAssertNil(link)
        }
    }

    func testANewerVersionWithoutALinkIsAProblem() async throws {
        FakeCloud.answer("glasses", .json(200, ["build": 8]))
        do { _ = try await updates.link(); XCTFail("must not look like there is nothing new") } catch {}
    }

    func testShortcutsShowsWhatWentWrong() {
        XCTAssertEqual(String(localized: CloudError(message: "Pair this phone (100%).").localizedStringResource), "Pair this phone (100%).")
    }
}
