import SwiftUI

struct DayScreen: View {
    @ObservedObject var model: WatchModel
    @State private var offset = 0
    @Namespace private var picked

    private var day: String { NewYork.day(NewYork.add(days: offset, to: Date())) }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 8) {
                days
                Text(NewYork.name(ofDay: day)).font(.headline).id(day).transition(.push(from: .trailing))
                let events = model.schedule?.events(on: day) ?? []
                DayBar(events: events, day: day).id("bar" + day)
                if events.isEmpty { Text("Nothing planned").font(.footnote).foregroundStyle(.secondary).padding(.vertical, 6) }
                ForEach(Array(events.enumerated()), id: \.element.id) { n, event in
                    NavigationLink { EventScreen(event: event, model: model) } label: { EventRow(event: event) }.buttonStyle(.plain).arrive(n)
                }
                HStack {
                    Button { model.sheet = .newEvent(day) } label: { Image(systemName: "plus").frame(maxWidth: .infinity) }.accessibilityLabel("Add an event")
                    TextFieldLink(prompt: Text("Dentist Friday at 3")) { Image(systemName: "mic.fill").frame(maxWidth: .infinity) } onSubmit: { text in
                        Task { await model.ask("Add this to my calendar: \(text)") }
                    }
                    .accessibilityLabel("Add an event by voice")
                }
                .padding(.top, 4)
            }
            .padding(.horizontal, 4)
        }
    }

    private var days: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 4) {
                ForEach(0..<8, id: \.self) { n in
                    let date = NewYork.add(days: n, to: Date()), name = NewYork.letterAndNumber(date), busy = !(model.schedule?.events(on: NewYork.day(date)).isEmpty ?? true)
                    Button { withAnimation(.spring(duration: 0.35)) { offset = n } } label: {
                        VStack(spacing: 1) {
                            Text(name.0).font(.system(size: 10)).foregroundStyle(.secondary)
                            Text(name.1).font(.footnote.bold())
                            Circle().fill(busy ? Color.named("blue") : .clear).frame(width: 4, height: 4)
                        }
                        .frame(width: 30, height: 42)
                        .background { if n == offset { RoundedRectangle(cornerRadius: 10).fill(Color.named("blue").opacity(0.4)).matchedGeometryEffect(id: "day", in: picked) } }
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel(NewYork.name(ofDay: NewYork.day(date)))
                    .accessibilityAddTraits(n == offset ? .isSelected : [])
                }
            }
        }
    }
}

struct EventRow: View {
    let event: DayEvent
    var showsDay = false

    var body: some View {
        HStack(spacing: 8) {
            Capsule().fill(event.color).frame(width: 4)
            VStack(alignment: .leading, spacing: 1) {
                Text(event.title).font(.footnote.weight(.semibold)).lineLimit(2)
                Text((showsDay ? NewYork.name(ofDay: NewYork.day(event.start)) + ", " : "") + (showsDay && !event.allDay ? NewYork.short(event.start) : event.when)).font(.caption2).foregroundStyle(.secondary).lineLimit(1).minimumScaleFactor(0.6)
            }
            Spacer(minLength: 0)
            Image(systemName: event.icon).font(.caption).foregroundStyle(event.color)
        }
        .fixedSize(horizontal: false, vertical: true)
        .card(event.color)
        .opacity(event.end < Date() ? 0.5 : 1)
    }
}

struct EventScreen: View {
    let event: DayEvent
    @ObservedObject var model: WatchModel
    @Environment(\.dismiss) private var dismiss
    @State private var confirming = false

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 8) {
                HStack(spacing: 10) {
                    Image(systemName: event.icon).font(.title3).foregroundStyle(event.color).frame(width: 40, height: 40).background(event.color.opacity(0.25), in: Circle())
                    Text(event.title).font(.headline)
                }
                Label("\(NewYork.name(ofDay: NewYork.day(event.start))), \(event.when)", systemImage: "clock").font(.footnote).foregroundStyle(.secondary)
                if !event.location.isEmpty { Label(event.location, systemImage: "mappin").font(.footnote).foregroundStyle(.secondary) }
                if event.canChange {
                    if !event.allDay {
                        HStack {
                            moveButton("+15 min", .later(minutes: 15))
                            moveButton("+1 hour", .later(minutes: 60))
                        }
                        moveButton("Tomorrow", .tomorrow)
                    }
                    Button { model.sheet = .editEvent(event) } label: { Label("Edit", systemImage: "pencil").frame(maxWidth: .infinity) }.tint(event.color)
                }
                if event.isRemovable {
                    Button(role: .destructive) { confirming = true } label: { Text(event.canChange ? "Cancel event" : "I'm not going").frame(maxWidth: .infinity) }
                } else { Text("This one can't be changed here.").font(.caption2).foregroundStyle(.secondary) }
            }
            .padding(.horizontal, 4)
        }
        .confirmationDialog("Cancel \(event.title)?", isPresented: $confirming, titleVisibility: .visible) {
            Button("Cancel event", role: .destructive) { finish { await model.cancel(event) } }
            Button("Keep it", role: .cancel) {}
        }
        // Saved in the form: what this shows is out of date.
        .onChange(of: model.busy) { _, now in if now == "Saving" { dismiss() } }
    }

    private func moveButton(_ title: String, _ move: Move) -> some View {
        Button { finish { await model.move(event, move) } } label: { Text(title).frame(maxWidth: .infinity).lineLimit(1).minimumScaleFactor(0.7) }
    }

    private func finish(_ work: @escaping () async -> Void) {
        dismiss()
        Task { await work() }
    }
}
