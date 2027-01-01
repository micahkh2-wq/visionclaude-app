import AppIntents
import SwiftUI

@main
struct WatchApp: App {
    @StateObject private var model: WatchModel
    @Environment(\.scenePhase) private var phase

    init() {
        #if DEBUG
        // The cloud build opens each screen with sample data and takes a picture of it.
        if let name = ProcessInfo.processInfo.environment["SAMPLE_SCREEN"] {
            let sample = WatchModel(live: false)
            sample.open(sample: name)
            _model = StateObject(wrappedValue: sample)
            return
        }
        #endif
        _model = StateObject(wrappedValue: .shared)
    }

    var body: some Scene {
        WindowGroup {
            Pages(model: model)
                .tint(model.accent)
                .onChange(of: phase, initial: true) { _, now in
                    if now == .active { Task { await model.appeared() } }
                }
        }
    }
}

/// The screens, one above the other. Swipe or turn the crown.
struct Pages: View {
    @ObservedObject var model: WatchModel

    var body: some View {
        NavigationStack {
            TabView(selection: $model.page) {
                ForEach(model.pages(), id: \.self) { page in screen(page).tag(page) }
            }
            .tabViewStyle(.verticalPage)
            .navigationTitle(model.name(of: model.page))
            .toolbar {
                ToolbarItem(placement: .topBarLeading) {
                    Button { model.sheet = .controls } label: { Image(systemName: "slider.horizontal.3").foregroundStyle(.white) }
                        .accessibilityLabel("Controls")
                }
            }
        }
        .overlay(alignment: .bottom) {
            VStack {
                if let busy = model.busy, busy != "Thinking" || model.page != .ask { BusyBar(text: busy, color: model.accent) }
                if let toast = model.toast { ToastBar(toast: toast) { model.toast = nil } }
            }
            .animation(.spring(duration: 0.35), value: model.toast)
            .animation(.spring(duration: 0.35), value: model.busy)
        }
        .sheet(item: $model.sheet) { sheet in
            NavigationStack { content(of: sheet) }.tint(model.accent)
        }
        .alert(model.notice ?? "", isPresented: Binding(get: { model.notice != nil }, set: { if !$0 { model.notice = nil } })) {
            Button("OK") { model.notice = nil }
        }
    }

    @ViewBuilder private func screen(_ page: Page) -> some View {
        switch page {
        case .now: NowScreen(model: model).glow(model.schedule?.next()?.color ?? model.accent)
        case .ask: AskScreen(model: model).glow(model.accent)
        case .camera: CameraScreen(model: model).glow(.named("teal"))
        case .day: DayScreen(model: model).glow(.named("blue"))
        case .todos: TodosScreen(model: model).glow(.named("green"))
        default: if let own = model.ownScreens.first(where: { $0.id == page.id }) { OwnScreenView(screen: own, model: model).glow(.named(own.color)) }
        }
    }

    @ViewBuilder private func content(of sheet: Sheet) -> some View {
        switch sheet {
        case .controls: ControlsScreen(model: model)
        case .screens: ScreensList(model: model)
        case .drawing(let drawing): DrawingScreen(drawing: drawing, model: model)
        case .newEvent(let day): EventForm(model: model, event: nil, day: day)
        case .editEvent(let event): EventForm(model: model, event: event, day: "")
        case .newTodo: TodoForm(model: model, item: nil)
        case .editTodo(let item): TodoForm(model: model, item: item)
        }
    }
}

struct BusyBar: View {
    let text: String
    let color: Color
    var body: some View {
        HStack(spacing: 6) {
            Orb(color: color).frame(width: 22, height: 22)
            Text(text).font(.footnote)
        }
        .padding(.horizontal, 12).padding(.vertical, 6)
        .background(.ultraThinMaterial, in: Capsule())
        .transition(.move(edge: .bottom).combined(with: .opacity))
    }
}

/// Opens the watch's own dictation and keyboard, then hands over what was said.
struct Speak: View {
    let title: String
    let icon: String
    let prompt: String
    var big = false
    let action: (String) -> Void

    var body: some View {
        TextFieldLink(prompt: Text(prompt)) {
            Label(title, systemImage: icon)
                .font(big ? .headline : .body)
                .frame(maxWidth: .infinity, minHeight: big ? 44 : nil)
        } onSubmit: { action($0) }
    }
}

#if DEBUG
extension WatchModel {
    func open(sample name: String) {
        let events = schedule?.events ?? [], items = schedule?.items ?? []
        switch name {
        case "own": page = Page(id: "s_1")
        case "controls": sheet = .controls
        case "screens": sheet = .screens
        case "drawing": sheet = .drawing(Self.throwing)
        case "event-new": sheet = .newEvent(today)
        case "event-edit": sheet = .editEvent(events[1])
        case "todo-new": sheet = .newTodo
        case "todo-edit": sheet = .editTodo(items[1])
        default: page = Page(id: name)
        }
    }
}
#endif

// MARK: - The Action button, Siri and Shortcuts

struct AskClaude: AppIntent {
    static var title: LocalizedStringResource = "Ask Claire"
    static var openAppWhenRun = true

    @MainActor func perform() async throws -> some IntentResult {
        WatchModel.shared.page = .ask
        return .result()
    }
}

struct TakeGlassesPicture: AppIntent {
    static var title: LocalizedStringResource = "Take a glasses picture"
    static var openAppWhenRun = true

    @MainActor func perform() async throws -> some IntentResult {
        PhoneLink.shared.start()
        Task { await WatchModel.shared.takePicture() }
        return .result()
    }
}

struct WatchShortcuts: AppShortcutsProvider {
    static var appShortcuts: [AppShortcut] {
        AppShortcut(intent: AskClaude(), phrases: ["Ask with \(.applicationName)"], shortTitle: "Ask", systemImageName: "mic.fill")
        AppShortcut(intent: TakeGlassesPicture(), phrases: ["Take a picture with \(.applicationName)"], shortTitle: "Picture", systemImageName: "camera.fill")
    }
}
