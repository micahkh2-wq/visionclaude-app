import SwiftUI

struct NowScreen: View {
    @ObservedObject var model: WatchModel

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 10) {
                TimelineView(.everyMinute) { _ in next }.arrive(0)
                DayBar(events: model.schedule?.events(on: model.today) ?? [], day: model.today).arrive(1)
                HStack(spacing: 6) {
                    tile("Ask", "mic.fill", model.accent) { withAnimation { model.page = .ask } }
                    tile("Picture", "camera.fill", .named("teal")) { Task { await model.takePicture() } }
                    tile("Event", "plus", .named("blue")) { model.sheet = .newEvent(model.today) }
                }
                .arrive(2)
                todos.arrive(3)
                if let reply = model.lastReply {
                    Button { withAnimation { model.page = .ask } } label: {
                        VStack(alignment: .leading, spacing: 2) {
                            Label("Claude said", systemImage: "sparkles").font(.caption2.bold()).foregroundStyle(model.accent)
                            Text(reply).font(.footnote).lineLimit(3)
                        }
                        .card(model.accent)
                    }
                    .buttonStyle(.plain)
                    .arrive(4)
                }
            }
            .padding(.horizontal, 4)
        }
    }

    private func tile(_ name: String, _ icon: String, _ color: Color, _ action: @escaping () -> Void) -> some View {
        Button(action: action) {
            VStack(spacing: 3) {
                Image(systemName: icon).font(.body.bold()).foregroundStyle(color).frame(height: 20)
                Text(name).font(.system(size: 11)).lineLimit(1).minimumScaleFactor(0.8)
            }
            .frame(maxWidth: .infinity, minHeight: 46)
            .background(color.opacity(0.2), in: RoundedRectangle(cornerRadius: 12))
        }
        .buttonStyle(.plain)
    }

    @ViewBuilder private var todos: some View {
        let today = (model.schedule?.items ?? []).filter { $0.date == model.today }
        if !today.isEmpty {
            let done = today.filter(\.done).count
            VStack(alignment: .leading, spacing: 4) {
                HStack {
                    Text(done == today.count ? "All done today" : "Due today").font(.caption.bold())
                    Spacer()
                    Text("\(done) of \(today.count)").font(.caption2).foregroundStyle(.secondary).contentTransition(.numericText())
                }
                Meter(share: Double(done) / Double(today.count), color: .named("green"))
                ForEach(today.filter { !$0.done }) { ItemRow(item: $0, model: model) }
            }
            .card(.named("green"))
        }
    }

    @ViewBuilder private var next: some View {
        if let event = model.schedule?.next() {
            let now = Date(), started = event.start <= now
            // Fills over the last three hours before the event, then again while it is on.
            let share = started ? now.timeIntervalSince(event.start) / max(1, event.end.timeIntervalSince(event.start)) : 1 - event.start.timeIntervalSince(now) / 10800
            NavigationLink { EventScreen(event: event, model: model) } label: {
                HStack(spacing: 10) {
                    Ring(progress: share, color: event.color, width: 6) { Image(systemName: event.icon).font(.title3).foregroundStyle(event.color) }.frame(width: 60, height: 60)
                    VStack(alignment: .leading, spacing: 1) {
                        HStack(spacing: 3) {
                            Text(started ? "Ends in" : "In")
                            Text(started ? event.end : event.start, style: .relative)
                        }
                        .font(.caption2).foregroundStyle(event.color).lineLimit(1).minimumScaleFactor(0.7)
                        Text(event.title).font(.headline).lineLimit(2).minimumScaleFactor(0.8)
                        Text(NewYork.day(event.start) == model.today ? event.when : "\(NewYork.name(ofDay: NewYork.day(event.start))), \(NewYork.short(event.start))")
                            .font(.caption2).foregroundStyle(.secondary).lineLimit(1).minimumScaleFactor(0.55)
                    }
                    Spacer(minLength: 0)
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
        } else if model.schedule == nil {
            HStack {
                Orb(color: model.accent).frame(width: 44, height: 44)
                Text("Loading your schedule").font(.headline)
            }
        } else {
            Label("Nothing coming up this week", systemImage: "moon.stars.fill").font(.headline)
        }
    }
}
