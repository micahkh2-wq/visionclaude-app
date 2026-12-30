import SwiftUI
import WatchKit

extension Color {
    static let claude = Color(red: 0.85, green: 0.47, blue: 0.34)

    /// The colors Claude can name for drawings and screens.
    static func named(_ name: String?) -> Color {
        switch name {
        case "blue": return Color(red: 0.36, green: 0.62, blue: 1)
        case "green": return Color(red: 0.35, green: 0.83, blue: 0.48)
        case "red": return Color(red: 1, green: 0.38, blue: 0.36)
        case "yellow": return Color(red: 1, green: 0.82, blue: 0.3)
        case "purple": return Color(red: 0.7, green: 0.52, blue: 1)
        case "teal": return Color(red: 0.3, green: 0.8, blue: 0.82)
        case "pink": return Color(red: 1, green: 0.5, blue: 0.7)
        case "white": return .white
        case "gray": return Color(white: 0.6)
        default: return .claude
        }
    }

    static let names = ["orange", "blue", "green", "red", "yellow", "purple", "teal", "pink", "white", "gray"]
}

extension DayEvent {
    var color: Color {
        switch kind {
        case "gym": return .named("green")
        case "study": return .named("blue")
        case "shift": return .named("yellow")
        case "practice", "game": return .named("purple")
        case "test": return .named("red")
        case "class": return .named("teal")
        case "appointment": return .named("pink")
        default: return .claude
        }
    }

    var icon: String {
        switch kind {
        case "gym": return "dumbbell.fill"
        case "study": return "book.fill"
        case "shift": return "briefcase.fill"
        case "practice": return "figure.run"
        case "game": return "trophy.fill"
        case "test": return "pencil"
        case "class": return "graduationcap.fill"
        case "appointment": return "clock.fill"
        default: return "calendar"
        }
    }
}

enum Haptic {
    static func play(_ type: WKHapticType) { WKInterfaceDevice.current().play(type) }
}

/// A ring that fills up when it comes on screen and glides when its value changes.
struct Ring<Inside: View>: View {
    let progress: Double
    var color: Color = .claude
    var width: CGFloat = 8
    @ViewBuilder var inside: Inside
    @State private var shown = 0.0
    @Environment(\.accessibilityReduceMotion) private var still

    var body: some View {
        ZStack {
            Circle().stroke(color.opacity(0.2), lineWidth: width)
            Circle().trim(from: 0, to: shown)
                .stroke(AngularGradient(colors: [color.opacity(0.55), color], center: .center, startAngle: .zero, endAngle: .degrees(360 * max(0.01, shown))),
                        style: StrokeStyle(lineWidth: width, lineCap: .round))
                .rotationEffect(.degrees(-90))
            inside
        }
        .padding(width / 2)
        .onAppear { go(delay: 0.15) }
        .onChange(of: progress) { go(delay: 0) }
    }

    private func go(delay: Double) {
        let target = min(1, max(0, progress))
        if still { shown = target } else { withAnimation(.spring(duration: 0.9).delay(delay)) { shown = target } }
    }
}

/// Slides and fades in, each a little after the one above it.
private struct Arrive: ViewModifier {
    let place: Int
    @State private var here = false
    @Environment(\.accessibilityReduceMotion) private var still

    func body(content: Content) -> some View {
        content
            .opacity(here ? 1 : 0)
            .offset(y: here || still ? 0 : 14)
            .onAppear { withAnimation(.spring(duration: 0.45).delay(Double(min(place, 8)) * 0.05)) { here = true } }
    }
}

extension View {
    func arrive(_ place: Int) -> some View { modifier(Arrive(place: place)) }

    func card(_ color: Color = .gray) -> some View {
        padding(8).frame(maxWidth: .infinity, alignment: .leading).background(color.opacity(0.18), in: RoundedRectangle(cornerRadius: 14))
    }

    /// The glow behind a page.
    func glow(_ color: Color) -> some View {
        containerBackground(for: .tabView) { LinearGradient(colors: [color.opacity(0.45), .black], startPoint: .top, endPoint: .center) }
    }
}

/// Moves while Claude thinks.
struct Orb: View {
    var color: Color = .claude
    @Environment(\.accessibilityReduceMotion) private var still

    var body: some View {
        TimelineView(.animation(minimumInterval: 1 / 30, paused: still)) { context in
            let time = context.date.timeIntervalSinceReferenceDate
            Canvas { canvas, size in
                let side = min(size.width, size.height), middle = CGPoint(x: size.width / 2, y: size.height / 2)
                for i in 0..<6 {
                    let turn = Double(i) / 6 * 2 * .pi + time * 1.4
                    let away = side * (0.2 + 0.09 * sin(time * 2.6 + Double(i) * 1.7)), r = side * (0.13 + 0.05 * sin(time * 3.1 + Double(i)))
                    let spot = CGRect(x: middle.x + cos(turn) * away - r, y: middle.y + sin(turn) * away - r, width: 2 * r, height: 2 * r)
                    canvas.fill(Path(ellipseIn: spot), with: .color(color.opacity(0.55)))
                }
            }
        }
        .accessibilityHidden(true)
    }
}

/// The hours from 6 AM to midnight, with the events as blocks and a mark for now.
struct DayBar: View {
    let events: [DayEvent]
    let day: String
    @State private var grown = false

    private func place(_ date: Date) -> Double {
        let start = NewYork.date(day, hour: 6)
        return min(1, max(0, date.timeIntervalSince(start) / (18 * 3600)))
    }

    var body: some View {
        GeometryReader { box in
            ZStack(alignment: .leading) {
                Capsule().fill(.gray.opacity(0.25))
                ForEach(events.filter { !$0.allDay }) { event in
                    let from = place(event.start), to = place(event.end)
                    Capsule().fill(event.color).frame(width: grown ? max(5, (to - from) * box.size.width) : 0).offset(x: from * box.size.width)
                }
                if NewYork.day(Date()) == day {
                    TimelineView(.everyMinute) { context in
                        Capsule().fill(.white).frame(width: 2.5, height: 16).offset(x: place(context.date) * box.size.width)
                    }
                }
            }
        }
        .frame(height: 10)
        .padding(.vertical, 4)
        .onAppear { withAnimation(.spring(duration: 0.8).delay(0.2)) { grown = true } }
        .accessibilityHidden(true)
    }
}

/// A short confirmation at the bottom of the screen, with a way back when there is one.
struct Toast: Equatable {
    let id = UUID()
    let text: String
    var undo: (() -> Void)?
    static func == (a: Toast, b: Toast) -> Bool { a.id == b.id }
}

struct ToastBar: View {
    let toast: Toast
    let close: () -> Void

    var body: some View {
        HStack(spacing: 8) {
            Text(toast.text).font(.caption2).lineLimit(4).frame(maxWidth: .infinity, alignment: .leading)
            if let undo = toast.undo {
                Button("Undo") { close(); undo() }.font(.caption.bold()).buttonStyle(.plain).padding(.horizontal, 10).padding(.vertical, 6).background(.white.opacity(0.2), in: Capsule())
            }
        }
        .padding(.horizontal, 12).padding(.vertical, 8)
        .background(.ultraThinMaterial, in: RoundedRectangle(cornerRadius: 16))
        .onTapGesture(perform: close)
        .transition(.move(edge: .bottom).combined(with: .opacity))
        .task(id: toast.id) {
            try? await Task.sleep(for: .seconds(toast.undo == nil ? 4 : 7))
            if !Task.isCancelled { close() }
        }
    }
}
