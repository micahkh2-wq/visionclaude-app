import SwiftUI

struct TodosScreen: View {
    @ObservedObject var model: WatchModel

    /// Unfinished things from the last three days, then everything from today on.
    private var days: [(day: String, items: [DayItem])] {
        let items = (model.schedule?.items ?? []).filter { $0.date >= model.today || !$0.done }
        return Dictionary(grouping: items, by: \.date).sorted { $0.key < $1.key }.map { (day: $0.key, items: $0.value) }
    }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 8) {
                let all = days.flatMap(\.items), done = all.filter(\.done).count
                HStack(spacing: 10) {
                    Ring(progress: all.isEmpty ? 1 : Double(done) / Double(all.count), color: .named("green"), width: 6) {
                        Text("\(all.count - done)").font(.system(.title3, design: .rounded).bold()).contentTransition(.numericText())
                    }
                    .frame(width: 52, height: 52)
                    Text(all.count == done ? "Nothing left to do this week" : "left this week").font(.headline)
                }
                ForEach(days, id: \.day) { group in
                    Text(NewYork.name(ofDay: group.day)).font(.caption.bold()).foregroundStyle(group.day < model.today ? Color.named("red") : Color.secondary)
                    ForEach(group.items) { ItemRow(item: $0, model: model) }
                }
                HStack {
                    Button { model.sheet = .newTodo } label: { Image(systemName: "plus").frame(maxWidth: .infinity) }.accessibilityLabel("Add a to-do")
                    TextFieldLink(prompt: Text("Finish the worksheet by Friday")) { Image(systemName: "mic.fill").frame(maxWidth: .infinity) } onSubmit: { text in
                        Task { await model.ask("Add this to-do to Docket: \(text)") }
                    }
                    .accessibilityLabel("Add a to-do by voice")
                }
                Speak(title: "Save note", icon: "note.text", prompt: "Your note") { text in Task { await model.saveNote(text) } }
            }
            .padding(.horizontal, 4)
        }
    }
}

/// Tap the circle to tick it off. Tap the text to change it, if he added it himself.
struct ItemRow: View {
    let item: DayItem
    @ObservedObject var model: WatchModel

    var body: some View {
        HStack(alignment: .top, spacing: 8) {
            Button { Task { await model.tick(item) } } label: {
                Image(systemName: item.done ? "checkmark.circle.fill" : "circle").font(.title3)
                    .foregroundStyle(item.done ? Color.named("green") : model.accent)
                    .contentTransition(.symbolEffect(.replace)).symbolEffect(.bounce, value: item.done)
                    .frame(width: 32, height: 32).contentShape(Rectangle())
            }
            .accessibilityLabel("Done").accessibilityValue(item.done ? "Yes" : "No")
            Button { if item.canEdit == true { model.sheet = .editTodo(item) } else { Task { await model.tick(item) } } } label: {
                VStack(alignment: .leading, spacing: 1) {
                    Text(item.text).font(.footnote).strikethrough(item.done).foregroundStyle(item.done ? .secondary : .primary).lineLimit(3)
                    if !item.label.isEmpty { Text(item.label).font(.caption2).foregroundStyle(.secondary) }
                }
                .frame(maxWidth: .infinity, minHeight: 32, alignment: .leading).contentShape(Rectangle())
            }
        }
        .buttonStyle(.plain)
    }
}
