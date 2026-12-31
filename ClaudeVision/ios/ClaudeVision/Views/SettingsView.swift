import SwiftUI

struct SettingsView: View {
    @ObservedObject var viewModel: SessionViewModel
    @ObservedObject var glasses: Glasses
    @ObservedObject var modeManager: ModeManager
    @Environment(\.dismiss) private var dismiss
    @State private var pairingCode = ""
    @State private var claudeKey = ""
    @State private var problem: String?
    @State private var isWorking = false
    @State private var showAddCustomMode = false
    @State private var pickingVoice = false

    // Anthropic brand accent
    private let accentColor = Color(red: 232/255, green: 123/255, blue: 53/255)

    var body: some View {
        NavigationStack {
            List {
                // -- The things to set up --
                docketSection
                claudeSection
                glassesSection
                updatesSection
                Section {
                    NavigationLink { TextsView() } label: { statusRow(PhoneTexts.shared.isReady ? "Texts work" : "Texts aren't set up yet", ok: PhoneTexts.shared.isReady) }
                } header: {
                    header("5. Texts", "message")
                } footer: {
                    Text("Claire sends texts from your own number, in your words or after your yes.")
                }

                // -- Modes --
                modesSection

                // -- Voice & Speech --
                voiceSection

                claudeVoiceSection
            }
            .listStyle(.insetGrouped)
            .navigationTitle("Settings")
            .navigationBarTitleDisplayMode(.large)
            .tint(accentColor)
            .sheet(isPresented: $showAddCustomMode) {
                AddCustomModeView(modeManager: modeManager)
            }
            .toolbar {
                ToolbarItem(placement: .topBarLeading) {
                    Button("Done") {
                        dismiss()
                    }
                    .fontWeight(.semibold)
                }
            }
            .alert("That didn't work", isPresented: Binding(get: { problem != nil }, set: { if !$0 { problem = nil } })) {
                Button("OK", role: .cancel) {}
            } message: {
                Text(problem ?? "")
            }
            .task { await viewModel.checkCloud() }
        }
    }

    // MARK: - Docket

    private var docketSection: some View {
        Section {
            if viewModel.isPaired {
                statusRow("Paired with Docket", ok: true)
                Button("Unpair this phone", role: .destructive) { viewModel.unpair() }
            } else {
                HStack(spacing: 14) {
                    settingIcon("link", color: .blue)
                    TextField("Pairing code", text: $pairingCode)
                        .textInputAutocapitalization(.characters)
                        .autocorrectionDisabled()
                        .font(.body.monospaced())
                }
                workButton("Pair", disabled: pairingCode.count < 6) {
                    try await viewModel.pair(code: pairingCode)
                    pairingCode = ""
                }
            }
        } header: {
            header("1. Docket", "tray.and.arrow.down")
        } footer: {
            Text("On your PC, open Docket, then Settings, then Phone, to get a code. It works once and lasts 10 minutes. After this the PC can be off.")
        }
    }

    // MARK: - Claude

    private var claudeSection: some View {
        Section {
            if viewModel.hasClaudeKey == true { statusRow("Claude is ready", ok: true) }
            HStack(spacing: 14) {
                settingIcon("key.fill", color: accentColor)
                SecureField(viewModel.hasClaudeKey == true ? "Replace the Anthropic key" : "Anthropic API key", text: $claudeKey)
                    .textInputAutocapitalization(.never)
                    .autocorrectionDisabled()
            }
            workButton("Save key", disabled: claudeKey.isEmpty || !viewModel.isPaired) {
                try await viewModel.saveClaudeKey(claudeKey.trimmingCharacters(in: .whitespacesAndNewlines))
                claudeKey = ""
            }
        } header: {
            header("2. Claude", "sparkles")
        } footer: {
            Text("Make a key at platform.claude.com. It is checked, then stored encrypted in your own cloud, not on this phone. Docket's tutor on your phone uses the same key. Each question costs a little, so set a monthly limit there.")
        }
    }

    // MARK: - Glasses

    private var glassesSection: some View {
        Section {
            if glasses.isRegistered {
                statusRow(glasses.name.map { "Connected to \($0)" } ?? "Connected. Put the glasses on to use them.", ok: true)
                if glasses.cameraAllowed != true {
                    workButton("Allow the camera", disabled: false) { await glasses.allowCamera() }
                }
                workButton("Send a test picture to Docket", disabled: !viewModel.isPaired) {
                    dismiss()
                    await viewModel.pictureButton()
                }
                Button("Disconnect glasses", role: .destructive) { Task { await glasses.disconnect() } }
            } else {
                workButton("Connect glasses", disabled: false) { await glasses.connect() }
            }
            if let note = glasses.note {
                Text(note).font(.footnote).foregroundStyle(.red)
            }
        } header: {
            header("3. Glasses camera", "eyeglasses")
        } footer: {
            Text("Needs Developer Mode turned on in the Meta AI app. Talking to Claude works without this step.")
        }
    }

    // MARK: - Updates

    private var updatesSection: some View {
        Section {
            workButton("Update by itself", disabled: !viewModel.isPaired) {
                let link = try await SelfUpdate.link()
                guard await UIApplication.shared.open(link) else { throw CloudError(message: "SideStore isn't on this phone.") }
            }
        } header: {
            header("4. Updates", "arrow.down.app")
        } footer: {
            Text("Version \(Updates().installed). Tap once and allow it in SideStore. After that, new versions install by themselves while SideStore is running and its VPN (SideStore in WireGuard) is on. Tap again to see how it's going, or to turn it off.")
        }
    }

    private func header(_ title: String, _ icon: String) -> some View {
        Label(title, systemImage: icon)
            .textCase(nil)
            .font(.subheadline.weight(.semibold))
    }

    private func statusRow(_ text: String, ok: Bool) -> some View {
        HStack(spacing: 14) {
            settingIcon(ok ? "checkmark.circle.fill" : "xmark.circle.fill", color: ok ? .green : .red)
            Text(text)
        }
    }

    private func workButton(_ title: String, disabled: Bool, _ work: @escaping @MainActor () async throws -> Void) -> some View {
        Button {
            isWorking = true
            Task {
                do { try await work() } catch { problem = error.localizedDescription }
                isWorking = false
            }
        } label: {
            HStack {
                Text(title)
                Spacer()
                if isWorking { ProgressView() }
            }
        }
        .disabled(disabled || isWorking)
    }

    // MARK: - Modes Section

    private var modesSection: some View {
        Section {
            // Active mode display
            HStack(spacing: 14) {
                ZStack {
                    RoundedRectangle(cornerRadius: 8, style: .continuous)
                        .fill(modeManager.activeMode.swiftColor.opacity(0.15))
                        .frame(width: 36, height: 36)
                    Image(systemName: modeManager.activeMode.icon)
                        .font(.system(size: 18))
                        .foregroundStyle(modeManager.activeMode.swiftColor)
                }
                VStack(alignment: .leading, spacing: 2) {
                    Text("Active: \(modeManager.activeMode.name)")
                        .font(.headline)
                    Text(modeManager.activeMode.systemPrompt.prefix(60) + "...")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                }
                Spacer()
            }
            .padding(.vertical, 2)

            // Built-in modes with visibility toggles
            ForEach(VisionMode.builtInModes) { mode in
                HStack(spacing: 14) {
                    ZStack {
                        RoundedRectangle(cornerRadius: 6, style: .continuous)
                            .fill(mode.swiftColor.opacity(0.15))
                            .frame(width: 30, height: 30)
                        Image(systemName: mode.icon)
                            .font(.system(size: 14, weight: .medium))
                            .foregroundStyle(mode.swiftColor)
                    }
                    Text(mode.name)
                    Spacer()
                    Toggle("", isOn: Binding(
                        get: { modeManager.isBuiltInModeVisible(mode.id) },
                        set: { _ in modeManager.toggleBuiltInModeVisibility(id: mode.id) }
                    ))
                    .labelsHidden()
                }
            }

            // Custom modes (swipe to delete)
            let customModes = modeManager.allModes.filter { !$0.isBuiltIn }
            if !customModes.isEmpty {
                ForEach(customModes) { mode in
                    HStack(spacing: 14) {
                        ZStack {
                            RoundedRectangle(cornerRadius: 6, style: .continuous)
                                .fill(mode.swiftColor.opacity(0.15))
                                .frame(width: 30, height: 30)
                            Image(systemName: mode.icon)
                                .font(.system(size: 14, weight: .medium))
                                .foregroundStyle(mode.swiftColor)
                        }
                        VStack(alignment: .leading, spacing: 1) {
                            Text(mode.name)
                                .font(.body)
                            Text("Custom")
                                .font(.caption2)
                                .foregroundStyle(.secondary)
                        }
                        Spacer()
                        Image(systemName: "star.fill")
                            .font(.system(size: 10))
                            .foregroundStyle(mode.swiftColor.opacity(0.6))
                    }
                }
                .onDelete { indexSet in
                    for index in indexSet {
                        let mode = customModes[index]
                        modeManager.deleteCustomMode(id: mode.id)
                    }
                }
            }

            // Add Custom Mode button
            Button {
                UIImpactFeedbackGenerator(style: .light).impactOccurred()
                showAddCustomMode = true
            } label: {
                HStack(spacing: 14) {
                    settingIcon("plus.circle.fill", color: accentColor)
                    Text("Add Custom Mode")
                        .foregroundStyle(.primary)
                    Spacer()
                    Image(systemName: "chevron.right")
                        .font(.caption2.weight(.semibold))
                        .foregroundStyle(.tertiary)
                }
            }
        } header: {
            Label("Modes", systemImage: "text.bubble")
                .textCase(nil)
                .font(.subheadline.weight(.semibold))
        } footer: {
            Text("Modes inject specialized context so Claude responds as a domain expert. Toggle built-in modes to show or hide them from the quick selector.")
        }
    }

    // MARK: - Voice Section

    private var voiceSection: some View {
        Section {
            Toggle(isOn: $viewModel.config.handsFree) {
                HStack(spacing: 14) {
                    settingIcon("ear", color: .green)
                    Text("Listen for \u{201C}Hey Claude\u{201D}")
                }
            }

            Toggle(isOn: Binding(get: { viewModel.config.muted != true }, set: { viewModel.config.muted = !$0 })) {
                HStack(spacing: 14) {
                    settingIcon("speaker.wave.2.fill", color: .green)
                    Text("Say replies aloud")
                }
            }

            HStack(spacing: 14) {
                settingIcon("mic.fill", color: .green)
                Text("Microphone")
                Spacer()
                Text(viewModel.microphoneName)
                    .foregroundStyle(.secondary)
            }

            VStack(alignment: .leading, spacing: 8) {
                HStack(spacing: 14) {
                    settingIcon("waveform", color: .green)
                    Text("Pause Threshold")
                    Spacer()
                    Text("\(viewModel.config.speechPauseThreshold, specifier: "%.1f")s")
                        .font(.subheadline.monospacedDigit())
                        .foregroundStyle(.secondary)
                }
                Slider(value: $viewModel.config.speechPauseThreshold, in: 0.5...3.0, step: 0.5)
                    .tint(accentColor)
            }
        } header: {
            Label("Voice & Speech", systemImage: "mic.circle")
                .textCase(nil)
                .font(.subheadline.weight(.semibold))
        } footer: {
            Text("\u{201C}Hey Claude\u{201D} works with the phone locked, as long as the app hasn't been swiped away. It is recognized on the phone and uses extra battery. Glasses are used automatically when they are connected over Bluetooth. Pause Threshold controls how long VisionClaude waits after you stop speaking before sending your message. Lower values feel snappier.")
        }
    }

    // MARK: - Claude's Voice

    private var claudeVoiceSection: some View {
        Section {
            Picker(selection: $viewModel.config.voice) {
                ForEach(viewModel.ownVoices + Voice.included + [Voice.iPhone]) { Text($0.name).tag($0.id) }
            } label: {
                HStack(spacing: 14) {
                    settingIcon("person.wave.2.fill", color: .cyan)
                    Text("Voice")
                }
            }

            ForEach(viewModel.ownVoices) { voice in
                HStack(spacing: 14) {
                    settingIcon("waveform", color: .cyan)
                    Text(voice.name)
                    Spacer()
                    Text("Your file").foregroundStyle(.secondary)
                }
            }
            .onDelete { $0.map { viewModel.ownVoices[$0] }.forEach(viewModel.removeVoice) }

            Button {
                pickingVoice = true
            } label: {
                HStack(spacing: 14) {
                    settingIcon("plus.circle.fill", color: accentColor)
                    Text("Add a voice file").foregroundStyle(.primary)
                }
            }
            .fileImporter(isPresented: $pickingVoice, allowedContentTypes: [.item]) { picked in
                Task {
                    do { try await viewModel.addVoice(picked.get()) } catch { problem = error.localizedDescription }
                }
            }

            workButton("Play a test", disabled: false) { try await viewModel.testVoice() }
        } header: {
            header("Claude\u{2019}s voice", "waveform.circle")
        } footer: {
            Text("The voice is made on this phone: no account, no cost, no connection needed. Voice files are Kokoro voices ending in .pt or .bin. Use only voices you have permission to use. Swipe one of yours left to remove it.")
        }
    }

    // MARK: - Helpers

    private func settingIcon(_ name: String, color: Color) -> some View {
        ZStack {
            RoundedRectangle(cornerRadius: 6, style: .continuous)
                .fill(color.opacity(0.15))
                .frame(width: 30, height: 30)
            Image(systemName: name)
                .font(.system(size: 14, weight: .medium))
                .foregroundStyle(color)
        }
    }
}

// MARK: - Add Custom Mode Sheet

struct AddCustomModeView: View {
    @ObservedObject var modeManager: ModeManager
    @Environment(\.dismiss) private var dismiss

    @State private var name = ""
    @State private var selectedIcon = "star.fill"
    @State private var selectedColor = "#E87B35"
    @State private var systemPrompt = ""
    @State private var quickActionsText = ""

    private let accentColor = Color(red: 232/255, green: 123/255, blue: 53/255)

    // Grid of common SF Symbols for the icon picker
    private let iconOptions: [String] = [
        "star.fill", "heart.fill", "flame.fill", "leaf.fill",
        "hammer.fill", "paintbrush.fill", "wrench.fill", "scissors",
        "cart.fill", "bag.fill", "creditcard.fill", "house.fill",
        "building.2.fill", "car.fill", "airplane", "bus.fill",
        "cross.case.fill", "stethoscope", "pill.fill", "syringe.fill",
        "book.fill", "graduationcap.fill", "pencil", "ruler.fill",
        "music.note", "film.fill", "camera.fill", "photo.fill",
        "gamecontroller.fill", "sportscourt.fill", "figure.walk", "dumbbell.fill",
        "cup.and.saucer.fill", "fork.knife", "wineglass.fill", "birthday.cake.fill",
        "pawprint.fill", "globe", "map.fill", "location.fill",
        "magnifyingglass", "lightbulb.fill", "antenna.radiowaves.left.and.right", "wifi",
        "lock.fill", "key.fill", "shield.fill", "checkmark.seal.fill",
        "chart.bar.fill", "chart.pie.fill", "function", "number"
    ]

    // Preset colors for the color picker
    private let colorOptions: [String] = [
        "#E87B35", "#EF4444", "#F59E0B", "#EAB308",
        "#22C55E", "#06B6D4", "#3B82F6", "#6366F1",
        "#A855F7", "#EC4899", "#F43F5E", "#84CC16"
    ]

    var body: some View {
        NavigationStack {
            Form {
                // Name
                Section("Mode Name") {
                    TextField("e.g. Chef, Gardener, Tutor", text: $name)
                }

                // Icon
                Section("Icon") {
                    LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 8), count: 8), spacing: 8) {
                        ForEach(iconOptions, id: \.self) { icon in
                            Button {
                                selectedIcon = icon
                                UIImpactFeedbackGenerator(style: .light).impactOccurred()
                            } label: {
                                Image(systemName: icon)
                                    .font(.system(size: 16, weight: .medium))
                                    .foregroundStyle(selectedIcon == icon ? .white : .primary)
                                    .frame(width: 36, height: 36)
                                    .background(
                                        RoundedRectangle(cornerRadius: 8, style: .continuous)
                                            .fill(selectedIcon == icon ? previewColor : Color(.systemGray5))
                                    )
                            }
                            .buttonStyle(.plain)
                        }
                    }
                }

                // Color
                Section("Color") {
                    LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 8), count: 6), spacing: 8) {
                        ForEach(colorOptions, id: \.self) { hex in
                            let color = hexToColor(hex)
                            Button {
                                selectedColor = hex
                                UIImpactFeedbackGenerator(style: .light).impactOccurred()
                            } label: {
                                ZStack {
                                    Circle()
                                        .fill(color)
                                        .frame(width: 36, height: 36)
                                    if selectedColor == hex {
                                        Circle()
                                            .strokeBorder(.white, lineWidth: 2.5)
                                            .frame(width: 36, height: 36)
                                        Image(systemName: "checkmark")
                                            .font(.system(size: 12, weight: .bold))
                                            .foregroundStyle(.white)
                                    }
                                }
                            }
                            .buttonStyle(.plain)
                        }
                    }
                }

                // System Prompt
                Section {
                    TextEditor(text: $systemPrompt)
                        .frame(minHeight: 100)
                        .font(.body)
                } header: {
                    Text("System Prompt")
                } footer: {
                    Text("Instructions for Claude when this mode is active. Be specific about the expertise and response style you want.")
                }

                // Quick Actions
                Section {
                    TextField("What is this?, Check condition, Read label", text: $quickActionsText)
                } header: {
                    Text("Quick Actions (comma-separated)")
                } footer: {
                    Text("Suggested voice commands shown when this mode is selected.")
                }

                // Preview
                Section("Preview") {
                    HStack(spacing: 12) {
                        ZStack {
                            RoundedRectangle(cornerRadius: 8, style: .continuous)
                                .fill(previewColor.opacity(0.15))
                                .frame(width: 40, height: 40)
                            Image(systemName: selectedIcon)
                                .font(.system(size: 20, weight: .medium))
                                .foregroundStyle(previewColor)
                        }
                        VStack(alignment: .leading, spacing: 2) {
                            Text(name.isEmpty ? "Untitled Mode" : name)
                                .font(.headline)
                            Text(systemPrompt.isEmpty ? "No system prompt" : String(systemPrompt.prefix(50)) + "...")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                                .lineLimit(1)
                        }
                    }
                }
            }
            .navigationTitle("New Custom Mode")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarLeading) {
                    Button("Cancel") { dismiss() }
                }
                ToolbarItem(placement: .topBarTrailing) {
                    Button("Save") {
                        saveMode()
                    }
                    .fontWeight(.semibold)
                    .disabled(name.trimmingCharacters(in: .whitespaces).isEmpty || systemPrompt.trimmingCharacters(in: .whitespaces).isEmpty)
                }
            }
        }
    }

    private var previewColor: Color {
        hexToColor(selectedColor)
    }

    private func hexToColor(_ hex: String) -> Color {
        let cleaned = hex.trimmingCharacters(in: CharacterSet(charactersIn: "#"))
        guard cleaned.count == 6, let value = UInt64(cleaned, radix: 16) else { return .orange }
        let r = Double((value >> 16) & 0xFF) / 255.0
        let g = Double((value >> 8) & 0xFF) / 255.0
        let b = Double(value & 0xFF) / 255.0
        return Color(red: r, green: g, blue: b)
    }

    private func saveMode() {
        let actions = quickActionsText
            .split(separator: ",")
            .map { $0.trimmingCharacters(in: .whitespaces) }
            .filter { !$0.isEmpty }

        modeManager.addCustomMode(
            name: name.trimmingCharacters(in: .whitespaces),
            icon: selectedIcon,
            color: selectedColor,
            prompt: systemPrompt.trimmingCharacters(in: .whitespaces),
            quickActions: actions
        )

        UINotificationFeedbackGenerator().notificationOccurred(.success)
        dismiss()
    }
}
