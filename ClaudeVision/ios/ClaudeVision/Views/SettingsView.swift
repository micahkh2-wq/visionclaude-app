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

    var body: some View {
        NavigationStack {
            List {
                Group {
                    if !viewModel.isPaired { docketSection }
                    glassesSection
                    voiceSection
                    claudeVoiceSection
                    modesSection
                    textsSection
                    updatesSection
                    claudeSection
                    if viewModel.isPaired { docketSection }
                }
                .headerProminence(.increased)
                .listRowBackground(Color.card)
            }
            .listStyle(.insetGrouped)
            .scrollContentBackground(.hidden)
            .background(Color.room)
            .navigationTitle("Settings")
            .navigationBarTitleDisplayMode(.large)
            .tint(.coral)
            .fontDesign(.rounded)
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
            Text("Docket")
        } footer: {
            Text("On your PC, open Docket, then Settings, then Phone, to get a code. It works once and lasts 10 minutes. After this the PC can be off.")
        }
    }

    // MARK: - Claude

    private var claudeSection: some View {
        Section {
            if viewModel.hasClaudeKey == true { statusRow("Claude is ready", ok: true) }
            HStack(spacing: 14) {
                settingIcon("key.fill", color: .orange)
                SecureField(viewModel.hasClaudeKey == true ? "Replace the Anthropic key" : "Anthropic API key", text: $claudeKey)
                    .textInputAutocapitalization(.never)
                    .autocorrectionDisabled()
            }
            workButton("Save key", disabled: claudeKey.isEmpty || !viewModel.isPaired) {
                try await viewModel.saveClaudeKey(claudeKey.trimmingCharacters(in: .whitespacesAndNewlines))
                claudeKey = ""
            }
        } header: {
            Text("Claude")
        } footer: {
            Text("Make a key at platform.claude.com. It is checked, then stored encrypted in your own cloud, not on this phone. Docket's tutor on your phone uses the same key. Each question costs a little, so set a monthly limit there.")
        }
    }

    // MARK: - Glasses

    private var glassesSection: some View {
        Section {
            if glasses.isRegistered {
                statusRow(glasses.name.map { "Connected to \($0)" } ?? "Connected. Put them on to use them.", ok: true)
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
            Text("Glasses camera")
        } footer: {
            Text("Needs Developer Mode turned on in the Meta AI app. Talking to Claire works without this step.")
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
            Text("Updates")
        } footer: {
            Text("Version \(Updates().installed). Tap once and allow it in SideStore. After that, new versions install by themselves while SideStore is running and its VPN (SideStore in WireGuard) is on. Tap again to see how it's going, or to turn it off.")
        }
    }

    private var textsSection: some View {
        Section {
            NavigationLink { TextsView() } label: { statusRow(PhoneTexts.shared.isReady ? "Texts work" : "Set up texts", ok: PhoneTexts.shared.isReady) }
        } header: {
            Text("Texts")
        } footer: {
            Text("Claire sends texts from your own number, in your words or after your yes.")
        }
    }

    private func statusRow(_ text: String, ok: Bool) -> some View {
        HStack(spacing: 14) {
            settingIcon(ok ? "checkmark" : "minus", color: ok ? .green : .gray)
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
            ForEach(modeManager.allModes) { mode in
                Button { modeManager.setActiveMode(mode) } label: {
                    HStack(spacing: 14) {
                        settingIcon(mode.icon, color: mode.swiftColor)
                        Text(mode.name).foregroundStyle(Color.ink)
                        Spacer()
                        if modeManager.activeMode.id == mode.id { Image(systemName: "checkmark").fontWeight(.semibold) }
                    }
                }
                .accessibilityAddTraits(modeManager.activeMode.id == mode.id ? .isSelected : [])
                .deleteDisabled(mode.isBuiltIn)
            }
            .onDelete { $0.map { modeManager.allModes[$0].id }.forEach(modeManager.deleteCustomMode) }
            Button { showAddCustomMode = true } label: {
                HStack(spacing: 14) {
                    settingIcon("plus", color: .coral)
                    Text("Add your own").foregroundStyle(Color.ink)
                }
            }
        } header: {
            Text("How she answers")
        } footer: {
            Text("Pick one. General fits almost everything. Swipe one of yours left to remove it.")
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
                    Text("Wait after you stop talking")
                    Spacer()
                    Text("\(viewModel.config.speechPauseThreshold, specifier: "%.1f")s")
                        .font(.subheadline.monospacedDigit())
                        .foregroundStyle(.secondary)
                }
                Slider(value: $viewModel.config.speechPauseThreshold, in: 0.5...3.0, step: 0.5)
            }
        } header: {
            Text("Talking")
        } footer: {
            Text("\u{201C}Hey Claude\u{201D} works with the phone locked, as long as you haven't swiped the app away. It uses some extra battery. The glasses' microphone is used whenever they are connected.\n\n\(viewModel.speechManager.echo.words(viewModel.microphoneName))\n\nHer voice takes \(PhoneVoice.pace, specifier: "%.2f") s to make for each second of speech.")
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
                    settingIcon("plus", color: .coral)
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
            Text("Claire\u{2019}s voice")
        } footer: {
            Text("The voice is made on this phone: no account, no cost, no connection needed. Voice files are Kokoro voices ending in .pt or .bin. Use only voices you have permission to use. Swipe one of yours left to remove it.")
        }
    }

    // MARK: - Helpers

    private func settingIcon(_ name: String, color: Color) -> some View {
        ZStack {
            RoundedRectangle(cornerRadius: 9, style: .continuous)
                .fill(color.gradient)
                .frame(width: 32, height: 32)
            Image(systemName: name)
                .font(.system(size: 15, weight: .semibold))
                .foregroundStyle(.white)
        }
    }
}

// MARK: - Add Custom Mode Sheet

struct AddCustomModeView: View {
    @ObservedObject var modeManager: ModeManager
    @Environment(\.dismiss) private var dismiss

    @State private var name = ""
    @State private var selectedIcon = "star.fill"
    @State private var selectedColor = "#FF7D55"
    @State private var systemPrompt = ""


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
        "#FF7D55", "#EF4444", "#F59E0B", "#EAB308",
        "#22C55E", "#06B6D4", "#3B82F6", "#6366F1",
        "#A855F7", "#EC4899", "#F43F5E", "#84CC16"
    ]

    var body: some View {
        NavigationStack {
            Form {
                // Name
                Section("Name") {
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
                    Text("How she should answer")
                } footer: {
                    Text("In your own words. It counts while this style is picked.")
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
                            Text(name.isEmpty ? "No name yet" : name)
                                .font(.headline)
                            Text(systemPrompt.isEmpty ? "Nothing written yet" : String(systemPrompt.prefix(50)) + "...")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                                .lineLimit(1)
                        }
                    }
                }
            }
            .scrollContentBackground(.hidden)
            .background(Color.room)
            .navigationTitle("New style")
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
        modeManager.addCustomMode(
            name: name.trimmingCharacters(in: .whitespaces),
            icon: selectedIcon,
            color: selectedColor,
            prompt: systemPrompt.trimmingCharacters(in: .whitespaces),
            quickActions: []
        )

        UINotificationFeedbackGenerator().notificationOccurred(.success)
        dismiss()
    }
}
