import Charts
import SwiftUI

/// A screen of his own. Claude puts it together from the parts below, and the cloud keeps it.
struct OwnScreen: Codable, Identifiable, Equatable {
    let id: String
    let title: String
    let icon: String
    var color = "orange"
    var parts: [Part]
}

struct Part: Codable, Equatable {
    struct Point: Codable, Equatable {
        let label: String
        let value: Double
    }

    let kind: String
    var label, color, text, style, unit, to, match, ask: String?
    var value, total, step: Double?
    var points: [Point]?
    var items: [String]?
    var days: Int?
    var drawing: Drawing?
}

/// The order of all screens, which are hidden, and the main color.
struct Layout: Codable, Equatable {
    var order: [String]
    var hidden: [String]
    var color: String
}

struct OwnScreenView: View {
    let screen: OwnScreen
    @ObservedObject var model: WatchModel
    @State private var removing = false

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 10) {
                ForEach(Array(screen.parts.enumerated()), id: \.offset) { n, part in
                    PartView(part: part, screen: screen, place: n, model: model).arrive(n)
                }
                HStack {
                    TextFieldLink(prompt: Text("Add a ring for reading")) { Image(systemName: "wand.and.stars").frame(maxWidth: .infinity) } onSubmit: { said in
                        Task { await model.ask("Change my watch screen \u{201C}\(screen.title)\u{201D}: \(said)") }
                    }
                    .accessibilityLabel("Change this screen")
                    Button { Task { await model.undoScreen(screen.id) } } label: { Image(systemName: "arrow.uturn.backward").frame(maxWidth: .infinity) }.accessibilityLabel("Undo the last change")
                    Button(role: .destructive) { removing = true } label: { Image(systemName: "trash").frame(maxWidth: .infinity) }.accessibilityLabel("Remove this screen")
                }
                .disabled(model.busy != nil)
                .padding(.top, 6)
            }
            .padding(.horizontal, 4)
        }
        .confirmationDialog("Remove \(screen.title)?", isPresented: $removing, titleVisibility: .visible) {
            Button("Remove", role: .destructive) { Task { await model.removeScreen(screen) } }
            Button("Keep it", role: .cancel) {}
        }
    }
}

private struct PartView: View {
    let part: Part
    let screen: OwnScreen
    let place: Int
    @ObservedObject var model: WatchModel

    private var color: Color { .named(part.color ?? screen.color) }
    private var value: Double { part.value ?? 0 }
    private var share: Double { value / max(part.total ?? 1, 0.001) }

    private func number(_ v: Double) -> String { v.formatted(.number.precision(.fractionLength(0...1))) }
    private var amount: String { number(value) + (part.total.map { " of " + number($0) } ?? "") + (part.unit.map { " " + $0 } ?? "") }

    var body: some View {
        switch part.kind {
        case "text":
            Text(part.text ?? "")
                .font(part.style == "title" ? .title3.bold() : part.style == "small" ? .caption2 : .body)
                .foregroundStyle(part.style == "small" ? AnyShapeStyle(.secondary) : AnyShapeStyle(part.color == nil ? Color.white : color))
        case "ring":
            HStack(spacing: 10) {
                Ring(progress: share, color: color, width: 7) { Text(share, format: .percent.precision(.fractionLength(0))).font(.caption2.bold()).minimumScaleFactor(0.6) }.frame(width: 58, height: 58)
                VStack(alignment: .leading) {
                    if let label = part.label { Text(label).font(.headline) }
                    Text(amount).font(.caption2).foregroundStyle(.secondary)
                }
            }
        case "bar":
            VStack(alignment: .leading, spacing: 3) {
                HStack {
                    Text(part.label ?? "").font(.footnote)
                    Spacer()
                    Text(amount).font(.caption2).foregroundStyle(.secondary)
                }
                Meter(share: share, color: color)
            }
        case "countdown":
            if let to = part.to.flatMap(NewYork.date(at:)) { Countdown(label: part.label, to: to, color: color).card(color) }
        case "chart":
            VStack(alignment: .leading, spacing: 4) {
                heading
                PartChart(points: part.points ?? [], line: part.style == "line", color: color)
            }
        case "list":
            VStack(alignment: .leading, spacing: 5) {
                heading
                ForEach(Array((part.items ?? []).enumerated()), id: \.offset) { _, item in
                    HStack(alignment: .firstTextBaseline, spacing: 6) {
                        Circle().fill(color).frame(width: 5, height: 5)
                        Text(item).font(.footnote)
                    }
                }
            }
        case "events":
            VStack(alignment: .leading, spacing: 6) {
                heading
                let events = model.schedule?.events(days: part.days ?? 1, matching: part.match) ?? []
                if events.isEmpty { Text("Nothing planned").font(.footnote).foregroundStyle(.secondary) }
                ForEach(events.prefix(12)) { event in
                    NavigationLink { EventScreen(event: event, model: model) } label: { EventRow(event: event, showsDay: true) }.buttonStyle(.plain)
                }
            }
        case "todos":
            VStack(alignment: .leading, spacing: 2) {
                heading
                let items = model.schedule?.items(days: part.days ?? 1, matching: part.match) ?? []
                if items.isEmpty { Text("Nothing to do").font(.footnote).foregroundStyle(.secondary) }
                ForEach(items.prefix(15)) { ItemRow(item: $0, model: model) }
            }
        case "counter":
            HStack {
                Button { model.count(screen, place, by: -(part.step ?? 1)) } label: { Image(systemName: "minus").frame(width: 34, height: 34).background(.gray.opacity(0.3), in: Circle()) }.accessibilityLabel("Less")
                VStack(spacing: 1) {
                    if let label = part.label { Text(label).font(.caption2).foregroundStyle(.secondary) }
                    Text(number(value)).font(.system(.title2, design: .rounded).bold()).contentTransition(.numericText(value: value))
                    if part.total != nil { Meter(share: share, color: color) }
                }
                .frame(maxWidth: .infinity)
                .accessibilityElement(children: .ignore).accessibilityLabel(part.label ?? "Counter").accessibilityValue(amount)
                Button { model.count(screen, place, by: part.step ?? 1) } label: { Image(systemName: "plus").frame(width: 34, height: 34).background(color, in: Circle()) }.accessibilityLabel("More")
            }
            .buttonStyle(.plain)
            .card()
            .animation(.spring(duration: 0.3), value: value)
        case "button":
            Button { Task { await model.ask(part.ask ?? "") } } label: { Text(part.label ?? "Ask").frame(maxWidth: .infinity) }.tint(color).disabled(model.busy != nil)
        case "drawing":
            if let drawing = part.drawing {
                Button { model.sheet = .drawing(drawing) } label: { DrawingLoop(drawing: drawing) }.buttonStyle(.plain)
            }
        default:
            Text("This part needs a newer version of the app.").font(.caption2).foregroundStyle(.secondary)
        }
    }

    @ViewBuilder private var heading: some View { if let label = part.label { Text(label).font(.caption.bold()).foregroundStyle(color) } }
}

/// A flat bar that fills up.
struct Meter: View {
    let share: Double
    let color: Color
    @State private var shown = 0.0

    var body: some View {
        GeometryReader { box in
            ZStack(alignment: .leading) {
                Capsule().fill(color.opacity(0.2))
                Capsule().fill(color).frame(width: box.size.width * shown)
            }
        }
        .frame(height: 7)
        .onAppear { withAnimation(.spring(duration: 0.8).delay(0.15)) { shown = min(1, max(0, share)) } }
        .onChange(of: share) { withAnimation(.spring(duration: 0.4)) { shown = min(1, max(0, share)) } }
        .accessibilityHidden(true)
    }
}

private struct Countdown: View {
    let label: String?
    let to: Date
    let color: Color

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            if let label { Text(label).font(.caption2).foregroundStyle(.secondary) }
            TimelineView(.periodic(from: .now, by: 1)) { context in
                let left = Int(to.timeIntervalSince(context.date))
                Text(Self.text(left)).font(.system(.title2, design: .rounded).bold().monospacedDigit()).foregroundStyle(color)
                    .contentTransition(.numericText(countsDown: true)).animation(.default, value: left).minimumScaleFactor(0.6).lineLimit(1)
            }
        }
    }

    static func text(_ left: Int) -> String {
        guard left > 0 else { return "It's time" }
        let days = left / 86400, hours = left / 3600 % 24, minutes = left / 60 % 60, seconds = left % 60
        return days > 0 ? "\(days)d \(hours)h \(minutes)m" : hours > 0 ? "\(hours)h \(minutes)m \(seconds)s" : "\(minutes)m \(seconds)s"
    }
}

private struct PartChart: View {
    let points: [Part.Point]
    let line: Bool
    let color: Color
    @State private var grown = false

    var body: some View {
        Chart(Array(points.enumerated()), id: \.offset) { n, point in
            let value = grown ? point.value : 0
            if line {
                LineMark(x: .value("Place", Double(n)), y: .value("Value", value)).foregroundStyle(color).interpolationMethod(.monotone)
                PointMark(x: .value("Place", Double(n)), y: .value("Value", value)).foregroundStyle(color).symbolSize(20)
            } else {
                BarMark(x: .value("Place", Double(n)), y: .value("Value", value), width: .fixed(min(16, 110 / Double(max(points.count, 1))))).foregroundStyle(color.gradient).cornerRadius(3)
            }
        }
        .chartXScale(domain: -0.6...(Double(max(points.count, 1)) - 0.4))
        .chartYScale(domain: min(0, points.map(\.value).min() ?? 0)...max(1e-3, points.map(\.value).max() ?? 1))
        .chartXAxis {
            AxisMarks(values: stride(from: 0, to: points.count, by: max(1, points.count / 7)).map(Double.init)) { mark in
                AxisValueLabel { if let n = mark.as(Double.self).map({ Int($0) }), points.indices.contains(n) { Text(points[n].label).font(.system(size: 9)) } }
            }
        }
        .chartYAxis { AxisMarks(values: .automatic(desiredCount: 3)) }
        .frame(height: 90)
        .onAppear { withAnimation(.spring(duration: 0.8).delay(0.2)) { grown = true } }
    }
}
