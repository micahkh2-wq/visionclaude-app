import SwiftUI
import WebKit

/// Claire's page, the first screen of the app. See ClairePage for where it comes from. The bar above it belongs to the app:
/// the microphone, the screen for talking and pictures, and the settings are there also when the page is not.
struct ClaireView: View {
    @ObservedObject var viewModel: SessionViewModel
    private let talk: () -> Void
    private let settings: () -> Void
    @State private var page: ClairePage
    @State private var html: String?
    @State private var problem: String?
    @State private var question: Question?
    @Environment(\.scenePhase) private var scenePhase

    @MainActor
    init(viewModel: SessionViewModel, talk: @escaping () -> Void, settings: @escaping () -> Void, page: ClairePage? = nil) {
        self.viewModel = viewModel
        self.talk = talk
        self.settings = settings
        _page = State(initialValue: page ?? ClairePage())
    }

    private struct Question {
        let title: String
        let detail: String
        let answer: CheckedContinuation<Bool, Never>
    }

    var body: some View {
        VStack(spacing: 0) {
            bar
            if let error = viewModel.errorMessage {
                Text(error)
                    .font(.footnote)
                    .foregroundStyle(Color.anthropicOrange)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.horizontal, 16)
                    .padding(.bottom, 8)
            }
            content
        }
        .background(Color(red: 20/255, green: 27/255, blue: 24/255).ignoresSafeArea())
        .alert(question?.title ?? "", isPresented: Binding(get: { question != nil }, set: { _ in })) { // only a button answers it
            Button("Keep asking me", role: .cancel) { reply(false) }
            Button("Go ahead without asking") { reply(true) }
        } message: {
            Text(question?.detail ?? "")
        }
        .task(id: viewModel.isPaired) {
            page.confirm = { title, detail in
                await withCheckedContinuation { answer in
                    reply(false) // one at a time
                    question = Question(title: title, detail: detail, answer: answer)
                }
            }
            await load()
        }
        .onChange(of: scenePhase) { _, phase in
            if phase == .active { Task { await load() } } // a newer page, if there is one
        }
        .onDisappear { reply(false) }
    }

    @ViewBuilder
    private var content: some View {
        if let html {
            ClaireWeb(page: page, html: html).ignoresSafeArea(.container, edges: .bottom)
        } else if let problem {
            ContentUnavailableView {
                Label("Claire's page isn't here", systemImage: "wifi.exclamationmark")
            } description: {
                Text(problem)
            } actions: {
                Button("Try again") { Task { await load() } }
                Button("Talk to her") { talk() }
            }
        } else {
            ProgressView().frame(maxWidth: .infinity, maxHeight: .infinity)
        }
    }

    private var bar: some View {
        HStack(spacing: 10) {
            Button(action: microphone) {
                HStack(spacing: 8) {
                    Image(systemName: microphoneIcon)
                        .foregroundStyle(viewModel.state == .listening ? Color.red : Color.anthropicOrange)
                        .frame(width: 20)
                    Text(viewModel.currentTranscription.isEmpty ? viewModel.state.rawValue : viewModel.currentTranscription)
                        .lineLimit(1)
                        .truncationMode(.head)
                }
                .font(.subheadline.weight(.semibold))
                .frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
                .contentShape(Rectangle())
            }
            .accessibilityHint("Starts and stops listening")
            Button(action: talk) { Image(systemName: "camera.fill").frame(width: 44, height: 44) }
                .accessibilityLabel("Talk and take pictures")
            Button(action: settings) { Image(systemName: "gearshape.fill").frame(width: 44, height: 44) }
                .accessibilityLabel("Settings")
        }
        .foregroundStyle(.white.opacity(0.9))
        .padding(.leading, 16)
        .padding(.trailing, 6)
    }

    private var microphoneIcon: String {
        switch viewModel.state {
        case .speaking: return "stop.fill"
        case .listening: return "waveform"
        default: return "mic.fill"
        }
    }

    private func microphone() {
        UIImpactFeedbackGenerator(style: .medium).impactOccurred()
        if viewModel.state == .speaking {
            viewModel.interruptSpeaking()
        } else if viewModel.isPaired {
            viewModel.toggleListening()
        } else {
            settings()
        }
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

private struct ClaireWeb: UIViewRepresentable {
    let page: ClairePage
    let html: String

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
        return web
    }

    func updateUIView(_ web: WKWebView, context: Context) {
        guard context.coordinator.shown != html else { return }
        context.coordinator.shown = html
        web.loadHTMLString(html, baseURL: nil)
    }

    static func dismantleUIView(_ web: WKWebView, coordinator: Coordinator) {
        web.configuration.userContentController.removeAllScriptMessageHandlers()
    }

    @MainActor
    final class Coordinator: NSObject, WKNavigationDelegate, WKScriptMessageHandlerWithReply {
        let page: ClairePage
        var shown: String?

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
