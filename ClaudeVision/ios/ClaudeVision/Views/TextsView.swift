import SwiftUI

/// Sets up texts, once: the shortcut that sends them, and a test.
struct TextsView: View {
    @AppStorage("ownNumber") private var number = ""
    @State private var isWorking = false
    @State private var result: String?

    private let steps = [
        "Open Shortcuts, go to Automation, tap + and choose Notification. App: VisionClaude. Title is: Do it. Choose Run Immediately and Allow Running When Locked.",
        "Tap New Blank Automation. Add \u{201C}Get Text to Send\u{201D} from VisionClaude.",
        "Add \u{201C}If\u{201D}. Tap its input, choose Text to Send, tap it again and choose Number. Set it to: is not, none.",
        "Inside the If, add \u{201C}Send Message\u{201D} from Messages. Message: Text to Send, Message. Recipient: Text to Send, Number. Turn Show Compose Sheet off.",
        "Below it, still inside the If, add \u{201C}Text Was Sent\u{201D} from VisionClaude. Tap Done.",
    ]

    var body: some View {
        List {
            Section {
                ForEach(Array(steps.enumerated()), id: \.offset) { index, step in
                    Label { Text(step) } icon: { Text("\(index + 1)").fontWeight(.semibold) }
                }
                Button("Open Shortcuts") { UIApplication.shared.open(URL(string: "shortcuts://")!) }
            } header: {
                Text("Once, about three minutes")
            } footer: {
                Text("The names in your iOS version can differ a little.")
            }
            Section {
                TextField("Your own number", text: $number).keyboardType(.phonePad)
                Button {
                    isWorking = true
                    Task {
                        do {
                            try await PhoneTexts.shared.prepare()
                            try await PhoneTexts.shared.send(to: number, "Texts from Claire work.")
                            result = "It went out. Now say \u{201C}Hey Claude, text\u{201D}, a name, and your message."
                        } catch { result = error.localizedDescription }
                        isWorking = false
                    }
                } label: {
                    HStack {
                        Text("Text myself a test")
                        Spacer()
                        if isWorking { ProgressView() }
                    }
                }
                .disabled(isWorking || number.filter(\.isNumber).count < 7)
            } header: {
                Text("Try it")
            } footer: {
                Text(result ?? "If iOS asks whether the shortcut may send messages, choose Always Allow. It can ask again for someone new.")
            }
        }
        .navigationTitle("Texts")
    }
}
