import SwiftUI
import WebKit

/// Claire's page, which is the whole screen. See ClairePage for where it comes from. The page draws the microphone, the
/// conversation and the settings button itself. If there is no page, or it is one that doesn't know how, the app draws them.
struct ClaireView: View {
    @ObservedObject var viewModel: SessionViewModel
    @ObservedObject var glasses: Glasses
    private let settings: () -> Void
    private let texts: () -> Void
    @State private var page: ClairePage
    @State private var html: String?
    @State private var problem: String?
    @State private var question: Question?
    /// The page asked for the microphone, so it has a place for it.
    @State private var pageTalks = false
    @State private var needsBar = false
    @Environment(\.scenePhase) private var scenePhase

    @MainActor
    init(viewModel: SessionViewModel, glasses: Glasses, settings: @escaping () -> Void, texts: @escaping () -> Void, page: ClairePage? = nil) {
        self.viewModel = viewModel
        self.glasses = glasses
        self.settings = settings
        self.texts = texts
        _page = State(initialValue: page ?? ClairePage())
    }

    private struct Question {
        let asked: ClairePage.Question
        let answer: CheckedContinuation<Bool, Never>
    }

    var body: some View {
        ZStack {
            Color.room.ignoresSafeArea()
            if let html {
                VStack(spacing: 0) {
                    if needsBar { bar }
                    ClaireWeb(page: page, html: html, now: now).ignoresSafeArea(.all, edges: needsBar ? .bottom : .all)
                }
            } else {
                withoutPage
            }
        }
        .ignoresSafeArea(.keyboard) // the page makes room for the keyboard by itself
        .fontDesign(.rounded)
        .alert(question?.asked.title ?? "", isPresented: Binding(get: { question != nil }, set: { _ in })) { // only a button answers it
            Button(question?.asked.no ?? "", role: .cancel) { reply(false) }
            Button(question?.asked.yes ?? "") { reply(true) }
        } message: {
            Text(question?.asked.detail ?? "")
        }
        .task(id: viewModel.isPaired) {
            page.confirm = { asked in
                await withCheckedContinuation { answer in
                    reply(false) // one at a time
                    question = Question(asked: asked, answer: answer)
                }
            }
            page.here = here
            await load()
        }
        .task(id: html) {
            guard html != nil else { return }
            try? await Task.sleep(for: .seconds(4))
            if !Task.isCancelled, !pageTalks { needsBar = true }
        }
        .onChange(of: scenePhase) { _, phase in
            if phase == .active { Task { await load() } } // a newer page, if there is one
        }
        .onDisappear { reply(false) }
    }

    // MARK: - For the page

    /// What the page shows of the app.
    private var now: [String: Any] {
        ["state": viewModel.state.rawValue, "heard": viewModel.currentTranscription, "problem": viewModel.errorMessage ?? "",
         "camera": viewModel.isPaired && glasses.isRegistered, "texts": PhoneTexts.shared.isReady,
         "permits": true, // it can ask him about a new text for what she may do
         "talk": viewModel.transcript.suffix(20).map { ["me": $0.role == .user, "text": $0.text] as [String: Any] }]
    }

    /// What the page's buttons do in the app.
    private func here(_ action: String, _ text: String) -> [String: Any] {
        switch action {
        case "phone":
            pageTalks = true
            needsBar = false
            return now
        case "mic": microphone()
        case "picture": Task { await viewModel.pictureButton() }
        case "say":
            guard viewModel.isPaired else { return ["error": "Pair this iPhone in Settings first."] }
            guard viewModel.isFree else { return ["error": "She is still busy with your last request. Try again in a moment."] }
            Task { await viewModel.sendText(text) }
        case "reset": viewModel.resetConversation()
        case "fine": viewModel.errorMessage = nil
        case "settings": settings()
        case "texts": texts()
        default: return ["error": ClairePage.tooOld]
        }
        return ["ok": true]
    }

    private func microphone() {
        UIImpactFeedbackGenerator(style: .medium).impactOccurred()
        if viewModel.isPaired {
            viewModel.toggleListening()
        } else {
            settings()
        }
    }

    // MARK: - Without the page

    private var words: String { viewModel.currentTranscription.isEmpty ? viewModel.state.rawValue : viewModel.currentTranscription }

    private var withoutPage: some View {
        VStack(spacing: 14) {
            HStack {
                Spacer()
                roundButton("slider.horizontal.3", "Settings", settings)
            }
            Spacer()
            Button(action: microphone) { Orb(state: viewModel.state).frame(width: 210, height: 210) }
                .accessibilityLabel(words)
                .accessibilityHint("Starts and stops listening")
                .padding(.bottom, 24)
            Text(words).font(.title.bold()).multilineTextAlignment(.center)
            if let text = viewModel.errorMessage ?? viewModel.transcript.last?.text ?? problem {
                Text(text).foregroundStyle(Color.softInk).multilineTextAlignment(.center).lineLimit(8)
            }
            Spacer()
            if problem != nil {
                Button("Load her page again") { Task { await load() } }
                    .fontWeight(.semibold)
                    .padding(.horizontal, 22)
                    .frame(minHeight: 48)
                    .background(Color.card, in: Capsule())
            }
        }
        .foregroundStyle(Color.ink)
        .padding(18)
    }

    private var bar: some View {
        HStack(spacing: 8) {
            Button(action: microphone) {
                HStack(spacing: 10) {
                    Orb(state: viewModel.state).frame(width: 30, height: 30)
                    Text(words).fontWeight(.semibold).lineLimit(1).truncationMode(.head)
                }
                .frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
                .contentShape(Rectangle())
            }
            roundButton("slider.horizontal.3", "Settings", settings)
        }
        .foregroundStyle(Color.ink)
        .padding(.horizontal, 18)
        .padding(.bottom, 6)
    }

    private func roundButton(_ icon: String, _ name: String, _ action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: icon).fontWeight(.semibold).frame(width: 44, height: 44).background(.white.opacity(0.1), in: Circle())
        }
        .accessibilityLabel(name)
    }

    /// Answers once, and closes the question.
    private func reply(_ yes: Bool) {
        let asked = question
        question = nil
        asked?.answer.resume(returning: yes)
    }

    private func load() async {
        problem = nil
        html = html ?? page.saved
        guard viewModel.isPaired else {
            if html == nil { problem = "Pair this iPhone with Docket in Settings first." }
            return
        }
        do { if let new = try await page.newer() { html = new } } catch { if html == nil { problem = error.localizedDescription } }
    }
}

/// Claire herself, as a light. The one on her page moves; this one is for when the page is not there.
struct Orb: View {
    let state: SessionState

    var body: some View {
        GeometryReader { box in
            let size = box.size.width
            Circle()
                .fill(RadialGradient(colors: [Color(red: 1, green: 0.95, blue: 0.88), Color(red: 1, green: 0.58, blue: 0.37), Color(red: 0.93, green: 0.3, blue: 0.26), Color(red: 0.54, green: 0.1, blue: 0.22)],
                                     center: UnitPoint(x: 0.34, y: 0.24), startRadius: 0, endRadius: size * 0.8))
                .shadow(color: .coral.opacity(0.5), radius: size * 0.2)
                .overlay {
                    if let icon {
                        Image(systemName: icon).font(.system(size: size * 0.36, weight: .semibold)).foregroundStyle(.white)
                    }
                }
        }
        .saturation(state == .disconnected ? 0 : 1)
    }

    private var icon: String? {
        switch state {
        case .listening: return "waveform"
        case .speaking: return "stop.fill"
        case .thinking: return "ellipsis"
        case .looking: return "camera.fill"
        default: return nil
        }
    }
}

private struct ClaireWeb: UIViewRepresentable {
    let page: ClairePage
    let html: String
    let now: [String: Any]

    func makeCoordinator() -> Coordinator { Coordinator(page: page) }

    func makeUIView(context: Context) -> WKWebView {
        let config = WKWebViewConfiguration()
        config.websiteDataStore = .nonPersistent()
        config.userContentController.addScriptMessageHandler(context.coordinator, contentWorld: .page, name: "claire")
        let web = WKWebView(frame: .zero, configuration: config)
        web.navigationDelegate = context.coordinator
        web.isOpaque = false
        web.backgroundColor = .clear
        web.allowsLinkPreview = false
        web.scrollView.contentInsetAdjustmentBehavior = .never // the page leaves room for the clock and the corners
        web.scrollView.bounces = false
        return web
    }

    func updateUIView(_ web: WKWebView, context: Context) {
        let keeper = context.coordinator
        if keeper.shown != html {
            keeper.shown = html
            web.loadHTMLString(html, baseURL: nil) // it asks for the rest when it is up
        } else if keeper.told != now as NSDictionary {
            web.callAsyncJavaScript("window.phone?.(now)", arguments: ["now": now], in: nil, in: .page)
        }
        keeper.told = now as NSDictionary
    }

    static func dismantleUIView(_ web: WKWebView, coordinator: Coordinator) {
        web.configuration.userContentController.removeAllScriptMessageHandlers()
    }

    @MainActor
    final class Coordinator: NSObject, WKNavigationDelegate, WKScriptMessageHandlerWithReply {
        let page: ClairePage
        var shown: String?
        var told: NSDictionary?

        init(page: ClairePage) { self.page = page }

        func userContentController(_ controller: WKUserContentController, didReceive message: WKScriptMessage) async -> (Any?, String?) {
            guard message.frameInfo.isMainFrame else { return (nil, "no") }
            return (await page.handle(message.body), nil)
        }

        /// Only the page itself. Links don't open here.
        func webView(_ web: WKWebView, decidePolicyFor action: WKNavigationAction) async -> WKNavigationActionPolicy {
            action.request.url?.absoluteString == "about:blank" && action.targetFrame?.isMainFrame == true ? .allow : .cancel
        }

        func webViewWebContentProcessDidTerminate(_ web: WKWebView) {
            guard let shown else { return }
            web.loadHTMLString(shown, baseURL: nil)
        }
    }
}
