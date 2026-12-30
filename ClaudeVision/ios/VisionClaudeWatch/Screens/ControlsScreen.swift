import SwiftUI

struct ControlsScreen: View {
    @ObservedObject var model: WatchModel

    var body: some View {
        List {
            Section {
                NavigationLink { ScreensList(model: model) } label: { Label("Screens", systemImage: "square.grid.2x2.fill") }
            }
            Section {
                Toggle("Quiet", isOn: Binding(get: { model.isQuiet }, set: { on in Task { await model.setQuiet(on) } }))
                Toggle("Watch reads replies", isOn: $model.watchSpeaks)
            } footer: { Text("Quiet: nothing is said aloud. Replies stay on the watch.") }
            if let phone = model.phone {
                Section("iPhone") {
                    Toggle("Hey Claude", isOn: Binding(get: { phone.handsFree }, set: { on in Task { await model.setPhone("handsFree", on) } }))
                    Toggle("Glasses read replies", isOn: Binding(get: { phone.glassesSpeak }, set: { on in Task { await model.setPhone("glassesSpeak", on) } }))
                }
            }
            Section("Connected") {
                line("iPhone", model.phone != nil, model.phone == nil ? "Not nearby" : "Yes")
                line("Glasses", model.phone?.glasses != nil, model.phone?.glasses ?? "Not connected")
                line("Camera", model.phone?.cameraReady == true, model.phone?.cameraReady == true ? "Ready" : "Not set up")
                line("Cloud", model.schedule != nil, model.schedule == nil ? "Not yet" : "Yes")
            }
            Button("Check again") { Task { await model.updatePhone(); await model.refresh() } }
        }
        .navigationTitle("Controls")
        .task { await model.updatePhone() }
    }

    private func line(_ name: String, _ good: Bool, _ value: String) -> some View {
        HStack {
            Circle().fill(good ? Color.green : Color.gray).frame(width: 8, height: 8)
            Text(name)
            Spacer()
            Text(value).font(.caption2).foregroundStyle(.secondary).lineLimit(1)
        }
    }
}

/// Add, hide, sort and color the screens.
struct ScreensList: View {
    @ObservedObject var model: WatchModel
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        let hidden = model.schedule?.layout?.hidden ?? []
        List {
            Section {
                Speak(title: "New screen", icon: "plus", prompt: "My gym days and a water counter") { said in
                    model.sheet = nil
                    Task { await model.ask("Make a new watch screen: \(said)") }
                }
            } footer: { Text("Say what should be on it.") }
            Section {
                ForEach(model.pages(withHidden: true), id: \.self) { page in
                    let isHidden = hidden.contains(page.id)
                    Button {
                        Haptic.play(.click)
                        Task { await model.arrange(hidden: isHidden ? hidden.filter { $0 != page.id } : hidden + [page.id]) }
                    } label: {
                        HStack {
                            Image(systemName: model.icon(of: page)).foregroundStyle(model.accent).frame(width: 24)
                            Text(model.name(of: page)).foregroundStyle(isHidden ? .secondary : .primary)
                            Spacer()
                            if page != .ask { Image(systemName: isHidden ? "eye.slash" : "eye").font(.footnote).foregroundStyle(.secondary).contentTransition(.symbolEffect(.replace)) }
                        }
                    }
                    .disabled(page == .ask)
                    .accessibilityValue(isHidden ? "Hidden" : "Shown")
                }
                .onMove { from, to in
                    var order = model.pages(withHidden: true).map(\.id)
                    order.move(fromOffsets: from, toOffset: to)
                    Task { await model.arrange(order: order) }
                }
            } header: { Text("Order") } footer: { Text("Tap to hide or show. Hold and drag to sort.") }
            Section("Color") {
                LazyVGrid(columns: Array(repeating: GridItem(.flexible()), count: 5), spacing: 8) {
                    ForEach(Color.names, id: \.self) { name in
                        Button {
                            Haptic.play(.click)
                            Task { await model.arrange(color: name) }
                        } label: {
                            Circle().fill(Color.named(name)).frame(width: 26, height: 26)
                                .overlay { if (model.schedule?.layout?.color ?? "orange") == name { Image(systemName: "checkmark").font(.caption2.bold()).foregroundStyle(.black) } }
                        }
                        .buttonStyle(.plain).accessibilityLabel(name)
                    }
                }
                .padding(.vertical, 4)
            }
        }
        .navigationTitle("Screens")
    }
}
