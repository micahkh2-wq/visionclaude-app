import SwiftUI

struct EventForm: View {
    @ObservedObject var model: WatchModel
    let event: DayEvent?
    @State private var draft: EventDraft
    @Environment(\.dismiss) private var dismiss

    init(model: WatchModel, event: DayEvent?, day: String) {
        self.model = model
        self.event = event
        _draft = State(initialValue: event.map(EventDraft.init) ?? EventDraft(day: day))
    }

    private var isReady: Bool {
        guard !draft.title.trimmingCharacters(in: .whitespaces).isEmpty, draft.allDay || draft.end > draft.start else { return false }
        return event.map { draft.changes(to: $0) != nil } ?? true
    }

    var body: some View {
        Form {
            TextField("Title", text: $draft.title)
            DatePicker("Day", selection: $draft.start, displayedComponents: .date)
            // The cloud can turn an all-day event into one with a time, but not the other way around.
            if event == nil || event?.allDay == true { Toggle("All day", isOn: $draft.allDay) }
            if !draft.allDay {
                DatePicker("Starts", selection: $draft.start, displayedComponents: .hourAndMinute)
                DatePicker("Ends", selection: $draft.end, displayedComponents: .hourAndMinute)
            }
            TextField("Place", text: $draft.place)
            Button(event == nil ? "Add" : "Save") {
                let draft = draft
                dismiss()
                Task { if let event { await model.edit(event, draft) } else { await model.add(draft) } }
            }
            .frame(maxWidth: .infinity).bold().disabled(!isReady)
        }
        .onChange(of: draft.start) { old, _ in draft.move(from: old) }
        .onChange(of: draft.end) { _, end in
            // Earlier than the start means after midnight.
            if end <= draft.start { draft.end = end.addingTimeInterval(86400) } else if end.timeIntervalSince(draft.start) > 86400 { draft.end = end.addingTimeInterval(-86400) }
        }
        .environment(\.timeZone, NewYork.calendar.timeZone)
        .environment(\.calendar, NewYork.calendar)
        .navigationTitle(event == nil ? "New event" : "Edit")
    }
}

struct TodoForm: View {
    @ObservedObject var model: WatchModel
    let item: DayItem?
    @State private var text: String
    @State private var day: Date
    @State private var kind: String
    @State private var course: String
    @State private var removing = false
    @Environment(\.dismiss) private var dismiss

    init(model: WatchModel, item: DayItem?) {
        self.model = model
        self.item = item
        _text = State(initialValue: item?.text ?? "")
        _day = State(initialValue: item.map { NewYork.date($0.date, hour: 12) } ?? Date())
        _kind = State(initialValue: item?.kind ?? "todo")
        _course = State(initialValue: item?.course ?? "")
    }

    var body: some View {
        Form {
            TextField("What to do", text: $text)
            DatePicker("Day", selection: $day, displayedComponents: .date)
            Picker("Kind", selection: $kind) {
                Text("To-do").tag("todo")
                Text("Due").tag("due")
                Text("Test").tag("test")
            }
            TextField("Course", text: $course)
            Button(item == nil ? "Add" : "Save") {
                let text = text, day = NewYork.day(day), kind = kind, course = course
                dismiss()
                Task {
                    if let item { await model.edit(item, text: text, day: day, kind: kind, course: course) } else { await model.add(todo: text, day: day, kind: kind, course: course) }
                }
            }
            .frame(maxWidth: .infinity).bold().disabled(text.trimmingCharacters(in: .whitespaces).isEmpty)
            if let item {
                Button("Remove", role: .destructive) { removing = true }.frame(maxWidth: .infinity)
                    .confirmationDialog("Remove \(item.text)?", isPresented: $removing, titleVisibility: .visible) {
                        Button("Remove", role: .destructive) {
                            dismiss()
                            Task { await model.remove(item) }
                        }
                        Button("Keep it", role: .cancel) {}
                    }
            }
        }
        .environment(\.timeZone, NewYork.calendar.timeZone)
        .environment(\.calendar, NewYork.calendar)
        .navigationTitle(item == nil ? "New to-do" : "Edit")
    }
}
