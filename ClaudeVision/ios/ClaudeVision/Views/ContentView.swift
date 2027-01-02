import SwiftUI

/// The app's colors, the same as on Claire's page: a warm dark room, coral for her and for what needs him, mint for what works.
extension Color {
    static let room = Color(red: 13/255, green: 9/255, blue: 11/255)
    static let card = Color(red: 29/255, green: 22/255, blue: 25/255)
    static let ink = Color(red: 255/255, green: 244/255, blue: 236/255)
    static let softInk = Color(red: 191/255, green: 174/255, blue: 169/255)
    static let coral = Color(red: 255/255, green: 125/255, blue: 85/255)
    static let mint = Color(red: 123/255, green: 227/255, blue: 192/255)
}

/// The whole app: Claire's page, and the settings over it.
struct ContentView: View {
    @StateObject private var viewModel: SessionViewModel
    private let autoStart: Bool
    private let page: ClairePage?
    @State private var showSettings = false
    @State private var showTexts = false
    @State private var hasStarted = false
    @Environment(\.scenePhase) private var scenePhase

    @MainActor
    init(viewModel: SessionViewModel? = nil, autoStart: Bool = true, page: ClairePage? = nil) {
        _viewModel = StateObject(wrappedValue: viewModel ?? SessionViewModel())
        self.autoStart = autoStart
        self.page = page
    }

    var body: some View {
        ClaireView(viewModel: viewModel, glasses: viewModel.glasses, settings: { showSettings = true }, texts: { showTexts = true }, page: page)
            .sheet(isPresented: $showSettings) {
                SettingsView(viewModel: viewModel, glasses: viewModel.glasses, modeManager: viewModel.modeManager)
            }
            .sheet(isPresented: $showTexts) {
                NavigationStack { TextsView() }.tint(.coral)
            }
            .task {
                guard autoStart, !hasStarted else { return }
                hasStarted = true
                await viewModel.start()
                if !viewModel.isPaired { showSettings = true }
            }
            .onChange(of: scenePhase) { _, phase in
                if phase == .background { viewModel.wentAway() }
                guard phase == .active, hasStarted else { return }
                viewModel.resume()
                viewModel.cameBack()
                Task { await viewModel.startWaitingUpdate() }
                viewModel.watchForNews()
            }
    }
}
