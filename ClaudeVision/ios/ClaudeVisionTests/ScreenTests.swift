import SwiftUI
import XCTest
@testable import ClaudeVision

/// Draws the real screens, so they can be looked at without an iPhone, and starts the real microphone once.
@MainActor
final class ScreenTests: XCTestCase {
    private func model(paired: Bool) -> SessionViewModel {
        FakeCloud.reset()
        FakeCloud.answer("glasses", .json(200, ["ok": true, "hasKey": paired, "reply": "Read chapter 4, and your lab write-up at 5 PM."]))
        let cloud = FakeCloud.make(keys: MemoryKeys(paired ? "k" : nil))
        let folder = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        return SessionViewModel(cloud: cloud, outbox: PictureOutbox(cloud: cloud, folder: folder), glasses: Glasses(), speech: SpeechManager())
    }

    private func draw<V: View>(_ view: V, as name: String, height: CGFloat = 874, ready: () -> Bool = { true }) async throws {
        let scene = try XCTUnwrap(UIApplication.shared.connectedScenes.first as? UIWindowScene)
        let window = UIWindow(windowScene: scene)
        window.frame = CGRect(x: 0, y: 0, width: 402, height: height)
        window.overrideUserInterfaceStyle = .dark
        window.rootViewController = UIHostingController(rootView: view.preferredColorScheme(.dark))
        window.makeKeyAndVisible()
        for _ in 0..<80 where !ready() { try await Task.sleep(for: .seconds(0.5)) }
        try await Task.sleep(for: .seconds(1.5))
        let image = UIGraphicsImageRenderer(bounds: window.bounds).image { _ in window.drawHierarchy(in: window.bounds, afterScreenUpdates: true) }
        window.isHidden = true
        let folder = URL(fileURLWithPath: "/tmp/visionclaude-screens")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        try XCTUnwrap(image.pngData()).write(to: folder.appending(path: name + ".png"))
    }

    func testSettingsBeforeAndAfterPairing() async throws {
        for paired in [false, true] {
            let model = model(paired: paired)
            try await draw(SettingsView(viewModel: model, glasses: model.glasses, modeManager: model.modeManager), as: paired ? "settings-paired" : "settings-new", height: 1700)
        }
    }

    func testMainScreen() async throws {
        let model = model(paired: true)
        await model.handle("What's due tomorrow?")
        model.state = .waiting
        try await draw(ContentView(viewModel: model, autoStart: false), as: "main")
        model.speechManager.stop()
    }

    /// The first screen, with a page and without one. The page runs, asks the app for the jobs and gets an answer.
    func testClaireScreen() async throws {
        let html = """
        <!DOCTYPE html><html><head><meta http-equiv="Content-Security-Policy" content="default-src 'none'; script-src 'unsafe-inline'; style-src 'unsafe-inline'">
        <meta name="viewport" content="width=device-width"></head><body style="background:#141b18;color:#e6eadf;font:24px sans-serif"><p>Her page</p><script>
        webkit.messageHandlers.claire.postMessage({action: 'list'}).then((r) => {
          document.querySelector('p').textContent = 'Version ' + r.version;
          return webkit.messageHandlers.claire.postMessage({action: 'cancel', id: 'got ' + r.version});
        });
        </script></body></html>
        """
        for (name, html) in [("claire", html), ("claire-none", "")] {
            let model = model(paired: true)
            model.state = .waiting
            FakeCloud.answer("claire", .json(200, html.isEmpty ? ["version": 0] : ["version": 1, "html": html]))
            let file = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString).appending(path: "claire.json")
            let page = ClairePage(cloud: FakeCloud.make(keys: MemoryKeys("k")), file: file)
            let answered = { FakeCloud.calls.contains { $0.body["id"] as? String == "got 1" } }
            try await draw(ClaireView(viewModel: model, talk: {}, settings: {}, page: page), as: name, ready: { html.isEmpty || answered() })
            XCTAssertEqual(page.saved, html.isEmpty ? nil : html)
            XCTAssertEqual(answered(), !html.isEmpty)
        }
    }

    func testListeningStartsAndStops() async throws {
        let speech = SpeechManager()
        var problem: String?
        speech.onProblem = { problem = $0 }
        speech.hear(for: 1)
        try await Task.sleep(for: .seconds(2))
        speech.waitForWake()
        speech.play(.listening)
        try await Task.sleep(for: .seconds(1))
        speech.stop()
        XCTAssertEqual(speech.mode, .off)
        // A build machine may have no microphone. The app must then say so instead of crashing.
        if let problem { print("error: (expected without a microphone) \(problem)") }
    }
}
