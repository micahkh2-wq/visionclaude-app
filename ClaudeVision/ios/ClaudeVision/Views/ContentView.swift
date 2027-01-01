import SwiftUI

// MARK: - Accent Color: Claire's amber, as on her page

extension Color {
    static let anthropicOrange = Color(red: 242/255, green: 163/255, blue: 58/255)
}

// MARK: - ContentView

struct ContentView: View {
    @StateObject private var viewModel: SessionViewModel
    private let autoStart: Bool
    @State private var showSettings = false
    /// Claire's page is the first screen. The one for talking and pictures is under it.
    @State private var showClaire: Bool
    @State private var textInput = ""
    @State private var hasStarted = false
    @Environment(\.scenePhase) private var scenePhase
    @State private var isTextFieldFocused = false
    @State private var showQuickActions = false
    @State private var quickActionsOpacity: Double = 0

    @MainActor
    init(viewModel: SessionViewModel? = nil, autoStart: Bool = true) {
        _viewModel = StateObject(wrappedValue: viewModel ?? SessionViewModel())
        self.autoStart = autoStart
        _showClaire = State(initialValue: autoStart)
    }

    var body: some View {
        ZStack {
            talkScreen
                .accessibilityHidden(showClaire)
            if showClaire {
                ClaireView(viewModel: viewModel, talk: { withAnimation { showClaire = false } }, settings: { showSettings = true })
                    .transition(.move(edge: .leading))
            }
        }
    }

    private var talkScreen: some View {
        ZStack {
            // -- Background --
            backgroundLayer
                .ignoresSafeArea()

            // -- Subtle bottom gradient (replaces heavy overlay) --
            VStack {
                Spacer()
                LinearGradient(
                    colors: [.clear, .black.opacity(0.6), .black.opacity(0.85)],
                    startPoint: .top,
                    endPoint: .bottom
                )
                .frame(height: UIScreen.main.bounds.height * 0.55)
            }
            .ignoresSafeArea()

            // -- Top gradient for status bar legibility --
            VStack {
                LinearGradient(
                    colors: [.black.opacity(0.5), .clear],
                    startPoint: .top,
                    endPoint: .bottom
                )
                .frame(height: 140)
                Spacer()
            }
            .ignoresSafeArea()

            // -- Content Layer --
            VStack(spacing: 0) {
                // -- Top Status Bar --
                topBar
                    .padding(.horizontal, 16)
                    .padding(.top, 4)

                // -- Mode Selector Bar --
                if viewModel.modeManager.visibleModes.count > 1 {
                    modeSelector
                        .padding(.top, 6)
                }

                // -- Quick Actions (shown briefly on mode change) --
                if showQuickActions {
                    quickActionBar
                        .padding(.horizontal, 12)
                        .padding(.top, 6)
                        .opacity(quickActionsOpacity)
                        .transition(.opacity)
                }

                Spacer()

                // -- Transcript (slides up from bottom like iMessage) --
                if !viewModel.transcript.isEmpty {
                    TranscriptView(messages: viewModel.transcript)
                        .frame(maxHeight: UIScreen.main.bounds.height * 0.35)
                        .padding(.horizontal, 12)
                        .transition(.asymmetric(
                            insertion: .move(edge: .bottom).combined(with: .opacity),
                            removal: .opacity
                        ))
                }

                // -- Live Transcription --
                if !viewModel.currentTranscription.isEmpty {
                    liveTranscriptionBanner
                        .padding(.horizontal, 16)
                        .padding(.top, 8)
                        .transition(.opacity.combined(with: .scale(scale: 0.95)))
                }

                // -- Error Banner --
                if let error = viewModel.errorMessage {
                    errorBanner(error)
                        .padding(.horizontal, 16)
                        .padding(.top, 6)
                        .transition(.move(edge: .bottom).combined(with: .opacity))
                }

                // -- Text Input --
                textInputBar
                    .padding(.horizontal, 16)
                    .padding(.top, 10)

                // -- Bottom Controls (frosted glass) --
                bottomControls
                    .padding(.top, 8)
                    .padding(.bottom, 8)
            }
        }
        .sheet(isPresented: $showSettings) {
            SettingsView(viewModel: viewModel, glasses: viewModel.glasses, modeManager: viewModel.modeManager)
        }
        .onTapGesture {
            UIApplication.shared.sendAction(#selector(UIResponder.resignFirstResponder), to: nil, from: nil, for: nil)
        }
        .animation(.easeInOut(duration: 0.25), value: viewModel.transcript.count)
        .animation(.easeInOut(duration: 0.2), value: viewModel.state)
        .animation(.easeInOut(duration: 0.2), value: viewModel.errorMessage != nil)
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
            Task { await viewModel.startWaitingUpdate() }
            viewModel.watchForNews()
        }
    }

    // MARK: - Background

    private var backgroundLayer: some View {
        ZStack {
            Color.black
            Image(systemName: microphoneIcon)
                .font(.system(size: 52, weight: .thin))
                .foregroundStyle(.linearGradient(
                    colors: [.anthropicOrange.opacity(0.6), .anthropicOrange.opacity(0.2)],
                    startPoint: .top, endPoint: .bottom
                ))
                .opacity(viewModel.transcript.isEmpty ? 1 : 0)
        }
    }

    // MARK: - Mode Selector

    private var modeSelector: some View {
        ScrollViewReader { proxy in
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 8) {
                    ForEach(viewModel.modeManager.visibleModes) { mode in
                        modePill(mode)
                            .id(mode.id)
                    }
                }
                .padding(.horizontal, 16)
            }
            .onChange(of: viewModel.modeManager.activeMode.id) { _, newId in
                withAnimation(.easeInOut(duration: 0.3)) {
                    proxy.scrollTo(newId, anchor: .center)
                }
                showQuickActionsTemporarily()
            }
        }
    }

    private func modePill(_ mode: VisionMode) -> some View {
        let isActive = viewModel.modeManager.activeMode.id == mode.id
        return Button {
            triggerHaptic(.light)
            viewModel.modeManager.setActiveMode(mode)
        } label: {
            HStack(spacing: 5) {
                Image(systemName: mode.icon)
                    .font(.system(size: 11, weight: .semibold))
                Text(mode.name)
                    .font(.system(size: 11, weight: .semibold, design: .rounded))
                    .lineLimit(1)
                    .fixedSize()
            }
            .foregroundStyle(isActive ? .white : .white.opacity(0.75))
            .padding(.horizontal, 10)
            .padding(.vertical, 7)
            .background(
                Capsule()
                    .fill(isActive ? mode.swiftColor.opacity(0.85) : .white.opacity(0.1))
            )
            .overlay(
                Capsule()
                    .strokeBorder(
                        isActive ? mode.swiftColor : .clear,
                        lineWidth: isActive ? 1.5 : 0
                    )
            )
            .shadow(color: isActive ? mode.swiftColor.opacity(0.4) : .clear, radius: 6, y: 2)
        }
        .buttonStyle(.plain)
    }

    // MARK: - Quick Actions

    private var quickActionBar: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 8) {
                ForEach(viewModel.modeManager.activeMode.quickActions, id: \.self) { action in
                    Button {
                        triggerHaptic(.light)
                        textInput = action
                        sendTextInput()
                    } label: {
                        Text(action)
                            .font(.system(size: 12, weight: .medium))
                            .foregroundStyle(.white.opacity(0.9))
                            .padding(.horizontal, 10)
                            .padding(.vertical, 6)
                            .background(
                                viewModel.modeManager.activeMode.swiftColor.opacity(0.3),
                                in: Capsule()
                            )
                            .overlay(
                                Capsule()
                                    .strokeBorder(.white.opacity(0.15), lineWidth: 0.5)
                            )
                    }
                    .buttonStyle(.plain)
                }
            }
            .padding(.horizontal, 16)
        }
    }

    private func showQuickActionsTemporarily() {
        showQuickActions = true
        withAnimation(.easeIn(duration: 0.2)) {
            quickActionsOpacity = 1.0
        }
        DispatchQueue.main.asyncAfter(deadline: .now() + 4.0) {
            withAnimation(.easeOut(duration: 0.5)) {
                quickActionsOpacity = 0
            }
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.5) {
                showQuickActions = false
            }
        }
    }

    // MARK: - Send

    private func sendTextInput() {
        let text = textInput
        textInput = ""
        triggerHaptic(.light)
        Task { await viewModel.sendText(text) }
    }

    // MARK: - Top Bar

    private var topBar: some View {
        HStack(spacing: 10) {
            // Connection indicator
            HStack(spacing: 6) {
                Circle()
                    .fill(viewModel.isPaired ? .green : .red)
                    .frame(width: 8, height: 8)
                    .shadow(color: viewModel.isPaired ? .green.opacity(0.5) : .red.opacity(0.5), radius: 4)

                Image(systemName: microphoneIcon)
                    .font(.system(size: 11, weight: .medium))
                    .foregroundStyle(viewModel.isUsingBluetoothMic ? .green : .white.opacity(0.5))
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 8)
            .background(.ultraThinMaterial, in: Capsule())

            // State pill
            HStack(spacing: 5) {
                stateIcon
                    .font(.system(size: 11, weight: .medium))
                    .foregroundStyle(stateColor)
                Text(viewModel.state.rawValue)
                    .font(.system(size: 12, weight: .semibold, design: .rounded))
                    .foregroundStyle(.white)
                    .lineLimit(1)
                    .fixedSize()
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 8)
            .background(.ultraThinMaterial, in: Capsule())

            if viewModel.isProcessing {
                ProgressView()
                    .tint(.anthropicOrange)
                    .scaleEffect(0.8)
            }

            Spacer()

            // Claire: yeses, jobs, talks, abilities and permissions
            Button {
                triggerHaptic(.light)
                withAnimation { showClaire = true }
            } label: {
                Image(systemName: "sun.max")
                    .font(.system(size: 15, weight: .medium))
                    .foregroundStyle(.white.opacity(0.85))
                    .frame(width: 36, height: 36)
                    .background(.ultraThinMaterial, in: Circle())
            }
            .accessibilityLabel("Claire's page")

            // Settings button
            Button {
                triggerHaptic(.light)
                showSettings = true
            } label: {
                Image(systemName: "gearshape.fill")
                    .font(.system(size: 15, weight: .medium))
                    .foregroundStyle(.white.opacity(0.85))
                    .frame(width: 36, height: 36)
                    .background(.ultraThinMaterial, in: Circle())
            }
        }
    }

    // MARK: - Live Transcription

    private var liveTranscriptionBanner: some View {
        HStack(spacing: 8) {
            Image(systemName: "waveform")
                .font(.system(size: 13, weight: .medium))
                .foregroundColor(Color.anthropicOrange)
                .symbolEffect(.variableColor.iterative, isActive: true)

            Text(viewModel.currentTranscription)
                .font(.subheadline)
                .foregroundStyle(.white)
                .lineLimit(2)
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 10)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(.ultraThinMaterial, in: RoundedRectangle(cornerRadius: 16, style: .continuous))
    }

    // MARK: - Error Banner

    private func errorBanner(_ error: String) -> some View {
        HStack(spacing: 8) {
            Image(systemName: "exclamationmark.triangle.fill")
                .font(.system(size: 13))
                .foregroundStyle(.white)

            Text(error)
                .font(.caption)
                .foregroundStyle(.white)
                .lineLimit(4)

            Spacer()

            Button {
                viewModel.errorMessage = nil
            } label: {
                Image(systemName: "xmark")
                    .font(.system(size: 10, weight: .bold))
                    .foregroundStyle(.white.opacity(0.7))
                    .frame(width: 22, height: 22)
                    .background(.white.opacity(0.2), in: Circle())
            }
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 10)
        .background(Color.red.opacity(0.85), in: RoundedRectangle(cornerRadius: 12, style: .continuous))
    }

    // MARK: - Text Input Bar

    private var textInputBar: some View {
        HStack(spacing: 10) {
            HStack(spacing: 8) {
                TextField("Message...", text: $textInput, axis: .vertical)
                    .lineLimit(1...4)
                    .textFieldStyle(.plain)
                    .foregroundStyle(.white)
                    .tint(.anthropicOrange)
                    .onSubmit { sendTextInput() }

                if !textInput.isEmpty {
                    Button(action: sendTextInput) {
                        Image(systemName: "arrow.up.circle.fill")
                            .font(.system(size: 28))
                            .foregroundColor(Color.anthropicOrange)
                            .symbolRenderingMode(.hierarchical)
                    }
                    .transition(.scale.combined(with: .opacity))
                }
            }
            .padding(.horizontal, 14)
            .padding(.vertical, 8)
            .background(.ultraThinMaterial, in: Capsule())
        }
        .animation(.easeInOut(duration: 0.15), value: textInput.isEmpty)
    }

    // MARK: - Bottom Controls

    private var bottomControls: some View {
        HStack(spacing: 0) {
            // Reset button
            Button {
                triggerHaptic(.medium)
                viewModel.resetConversation()
            } label: {
                VStack(spacing: 4) {
                    Image(systemName: "arrow.counterclockwise")
                        .font(.system(size: 18, weight: .medium))
                    Text("Reset")
                        .font(.system(size: 10, weight: .medium))
                }
                .foregroundStyle(.white.opacity(0.65))
                .frame(maxWidth: .infinity)
            }

            // Mic button (prominent center)
            Button {
                triggerHaptic(viewModel.state == .speaking ? .rigid : .medium)
                if viewModel.state == .speaking {
                    viewModel.interruptSpeaking()
                } else if viewModel.isPaired {
                    viewModel.toggleListening()
                } else {
                    showSettings = true
                }
            } label: {
                ZStack {
                    // Outer pulse ring for listening state
                    if viewModel.state == .listening {
                        Circle()
                            .stroke(Color.red.opacity(0.3), lineWidth: 3)
                            .frame(width: 82, height: 82)
                            .scaleEffect(viewModel.state == .listening ? 1.15 : 1.0)
                            .opacity(viewModel.state == .listening ? 0 : 1)
                            .animation(
                                .easeOut(duration: 1.2).repeatForever(autoreverses: false),
                                value: viewModel.state
                            )
                    }

                    // Main button
                    Circle()
                        .fill(micButtonGradient)
                        .frame(width: 72, height: 72)
                        .shadow(color: micButtonColor.opacity(0.4), radius: 12, y: 4)

                    if viewModel.isProcessing {
                        ProgressView()
                            .tint(.white)
                            .scaleEffect(1.1)
                    } else {
                        Image(systemName: micButtonIcon)
                            .font(.system(size: 26, weight: .semibold))
                            .foregroundStyle(.white)
                            .contentTransition(.symbolEffect(.replace))
                    }
                }
            }
            .frame(maxWidth: .infinity)

            // Picture from the glasses, straight to Docket
            Button {
                triggerHaptic(.medium)
                Task { await viewModel.pictureButton() }
            } label: {
                VStack(spacing: 4) {
                    Image(systemName: "camera.fill")
                        .font(.system(size: 18, weight: .medium))
                    Text(viewModel.picturesWaiting > 0 ? "\(viewModel.picturesWaiting) to send" : "Picture")
                        .font(.system(size: 10, weight: .medium))
                        .lineLimit(1)
                }
                .foregroundStyle(.white.opacity(viewModel.glasses.isRegistered ? 0.85 : 0.35))
                .frame(maxWidth: .infinity)
            }
            .disabled(viewModel.isProcessing || !viewModel.isPaired)
        }
        .padding(.horizontal, 24)
        .padding(.vertical, 12)
        .background(
            .ultraThinMaterial,
            in: RoundedRectangle(cornerRadius: 28, style: .continuous)
        )
        .padding(.horizontal, 12)
    }

    // MARK: - Helpers

    @ViewBuilder
    private var stateIcon: some View {
        switch viewModel.state {
        case .disconnected: Image(systemName: "link")
        case .waiting: Image(systemName: "ear")
        case .looking: Image(systemName: "camera.fill")
        case .idle: Image(systemName: "checkmark")
        case .listening: Image(systemName: "waveform")
        case .thinking: Image(systemName: "brain")
        case .speaking: Image(systemName: "speaker.wave.2.fill")
        }
    }

    private var stateColor: Color {
        switch viewModel.state {
        case .disconnected: return .red
        case .idle, .waiting: return .green
        case .listening: return .anthropicOrange
        case .thinking, .looking: return .yellow
        case .speaking: return .blue
        }
    }

    private var micButtonColor: Color {
        switch viewModel.state {
        case .listening: return .red
        case .thinking, .looking: return .anthropicOrange
        case .speaking: return .blue
        default: return viewModel.isPaired ? .anthropicOrange : .gray
        }
    }

    private var micButtonGradient: LinearGradient {
        let base = micButtonColor
        return LinearGradient(
            colors: [base, base.opacity(0.8)],
            startPoint: .topLeading,
            endPoint: .bottomTrailing
        )
    }

    private var micButtonIcon: String {
        switch viewModel.state {
        case .listening: return "mic.fill"
        case .thinking: return "ellipsis"
        case .speaking: return "stop.fill"
        case .disconnected: return "link"
        default: return "mic"
        }
    }

    private var microphoneIcon: String {
        viewModel.isUsingBluetoothMic ? "eyeglasses" : "iphone"
    }

    private func triggerHaptic(_ style: UIImpactFeedbackGenerator.FeedbackStyle) {
        UIImpactFeedbackGenerator(style: style).impactOccurred()
    }
}
