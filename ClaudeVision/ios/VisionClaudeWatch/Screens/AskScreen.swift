import SwiftUI

struct AskScreen: View {
    @ObservedObject var model: WatchModel
    private let quick = ["What's next?", "What's due?", "Am I free tonight?"]
    private var thinking: Bool { model.busy == "Thinking" }

    var body: some View {
        ScrollViewReader { scroll in
            ScrollView {
                VStack(spacing: 8) {
                    if thinking {
                        VStack(spacing: 2) {
                            Orb(color: model.accent).frame(width: 64, height: 64)
                            Text("Thinking").font(.caption2).foregroundStyle(.secondary)
                        }
                        .id("thinking").transition(.scale.combined(with: .opacity))
                    } else {
                        Speak(title: "Talk", icon: "mic.fill", prompt: "Ask Claire", big: true) { text in Task { await model.ask(text) } }
                            .buttonStyle(.borderedProminent)
                            .disabled(model.busy != nil)
                    }
                    ForEach(model.messages) { message in
                        bubble(message).id(message.id)
                            .transition(.move(edge: message.role == .user ? .trailing : .leading).combined(with: .opacity))
                    }
                    if model.isReading {
                        Button { model.stopReading() } label: {
                            HStack {
                                Image(systemName: "waveform").symbolEffect(.variableColor.iterative, options: .repeating)
                                Text("Stop")
                            }
                            .frame(maxWidth: .infinity)
                        }
                    } else if let reply = model.lastReply {
                        HStack {
                            Button { model.read(reply) } label: { Image(systemName: "speaker.wave.2.fill").frame(maxWidth: .infinity) }
                                .accessibilityLabel("Read aloud")
                            TextFieldLink(prompt: Text("Reply")) {
                                Image(systemName: "arrowshape.turn.up.left.fill").frame(maxWidth: .infinity)
                            } onSubmit: { text in Task { await model.ask(text) } }
                                .accessibilityLabel("Reply")
                        }
                        .disabled(model.busy != nil)
                    }
                    ForEach(quick, id: \.self) { question in
                        Button(question) { Task { await model.ask(question) } }.disabled(model.busy != nil)
                    }
                    Speak(title: "Show me\u{2026}", icon: "scribble.variable", prompt: "How a pulley works") { text in Task { await model.ask("Show me with a drawing: \(text)") } }
                        .disabled(model.busy != nil)
                    if !model.messages.isEmpty {
                        Button(role: .destructive) { withAnimation { model.newChat() } } label: { Label("New chat", systemImage: "square.and.pencil") }
                    }
                }
                .padding(.horizontal, 4)
                .animation(.spring(duration: 0.4), value: thinking)
            }
            .onChange(of: model.messages) { _, now in
                guard let last = now.last else { return }
                withAnimation { if last.role == .user { scroll.scrollTo("thinking", anchor: .top) } else { scroll.scrollTo(last.id, anchor: .top) } }
            }
        }
    }

    private func bubble(_ message: Message) -> some View {
        let mine = message.role == .user
        return VStack(alignment: .leading, spacing: 4) {
            Text(message.text).font(.footnote)
            if let drawing = message.drawing {
                Button { model.sheet = .drawing(drawing) } label: { DrawingLoop(drawing: drawing).frame(maxHeight: 150) }
                    .buttonStyle(.plain).accessibilityHint("Opens it large")
            }
        }
        .padding(8)
        .background(mine ? model.accent.opacity(0.45) : Color.gray.opacity(0.25), in: RoundedRectangle(cornerRadius: 12))
        .frame(maxWidth: .infinity, alignment: mine ? .trailing : .leading)
    }
}
