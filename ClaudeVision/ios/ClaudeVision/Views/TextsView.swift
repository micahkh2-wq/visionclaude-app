import SwiftUI

/// Sets up texts, once: the shortcut that sends them, and a test.
struct TextsView: View {
    @AppStorage("ownNumber") private var number = ""
    @State private var isWorking = false
    @State private var result: String?
    @State private var byHand = false

    private let steps = [
        "Open Shortcuts, go to Automation, tap + and choose Notification. App: Sidekick. Title is: Do it. Choose Run Immediately and Allow Running When Locked.",
        "Tap New Blank Automation. Add \u{201C}Get Text to Send\u{201D} from Sidekick.",
        "Add \u{201C}If\u{201D}. Tap its input, choose Text to Send, tap it again and choose Number. Set it to: is not, none.",
        "Inside the If, add \u{201C}Send Message\u{201D} from Messages. Message: Text to Send, Message. Recipient: Text to Send, Number. Turn Show Compose Sheet off.",
        "Below it, still inside the If, add \u{201C}Text Was Sent\u{201D} from Sidekick. Tap Done.",
    ]

    var body: some View {
        List {
            Section {
                Button { UIApplication.shared.open(URL(string: "shortcuts://")!) } label: { Label("Open Shortcuts", systemImage: "square.on.square") }
            } header: {
                Text("Once")
            } footer: {
                Text("Open the file \u{201C}Do it\u{201D} from your chat with Claude and tap Add Shortcut. Then open it in Shortcuts and turn its automation on, if it is off.")
            }
            Section {
                DisclosureGroup("Make it by hand", isExpanded: $byHand) {
                    ForEach(Array(steps.enumerated()), id: \.offset) { index, step in
                        Label { Text(step) } icon: { Text("\(index + 1)").fontWeight(.semibold) }
                    }
                }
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
        .scrollContentBackground(.hidden)
        .background(Color.room)
        .fontDesign(.rounded)
        .headerProminence(.increased)
        .navigationTitle("Texts")
    }
}
