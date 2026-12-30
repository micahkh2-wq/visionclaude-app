import SwiftUI

/// A moving drawing. Claude describes it as data (see cloud/functions/glasses/screens.js) on a canvas of 100 by 100,
/// and the watch draws and moves it.
struct Drawing: Codable, Equatable {
    struct Move: Codable, Equatable {
        let at: Double
        var dx, dy, scale, turn, show, draw: Double?
    }

    struct Shape: Codable, Equatable {
        let kind: String
        var color = "white"
        var points: [[Double]]?
        var x, y, r, w, h, size, width: Double?
        var smooth, closed, fill, steady: Bool?
        var text: String?
        var pivot: [Double]?
        var moves: [Move]?
    }

    struct Caption: Codable, Equatable {
        let at: Double
        let text: String
    }

    let title: String
    let seconds: Double
    var repeats = true
    let shapes: [Shape]
    var captions: [Caption]?

    enum CodingKeys: String, CodingKey { case title, seconds, shapes, captions, repeats = "repeat" }

    static func decode(_ json: Any?) -> Drawing? {
        if let data = json as? Data { return try? JSONDecoder().decode(Drawing.self, from: data) }
        guard let json, JSONSerialization.isValidJSONObject(json), let data = try? JSONSerialization.data(withJSONObject: json) else { return nil }
        return try? JSONDecoder().decode(Drawing.self, from: data)
    }

    var json: Any? { (try? JSONEncoder().encode(self)).flatMap { try? JSONSerialization.jsonObject(with: $0) } }

    func caption(at time: Double) -> String? { captions?.last { $0.at <= time }?.text }

    /// Where the drawing is after this long. It rests a moment at the end before it starts over, unless something in it
    /// turns or flows without end.
    func time(after elapsed: Double) -> Double {
        guard repeats else { return min(seconds, max(0, elapsed)) }
        let rest = shapes.contains { $0.steady == true } ? 0 : 0.9
        return min(seconds, max(0, elapsed).truncatingRemainder(dividingBy: seconds + rest))
    }
}

// MARK: - Motion

extension Drawing.Shape {
    /// Place, size, turn, opacity and how much of the line is there, in this order: dx, dy, scale, turn, show, draw.
    typealias Pose = [Double]

    func pose(at time: Double) -> Pose {
        let moves = self.moves ?? []
        guard let first = moves.first else { return [0, 0, 1, 0, 1, 1] }
        var pose: Pose = [0, 0, 1, 0, moves.lazy.compactMap(\.show).first ?? 1, moves.lazy.compactMap(\.draw).first ?? 1]
        var stops: [(at: Double, pose: Pose)] = first.at > 0 ? [(0, pose)] : []
        for move in moves {
            pose = zip([move.dx, move.dy, move.scale, move.turn, move.show, move.draw], pose).map { $0 ?? $1 }
            if stops.last?.at == move.at { stops.removeLast() } // two at the same moment: the later one counts
            stops.append((move.at, pose))
        }
        guard let next = stops.firstIndex(where: { $0.at > time }) else { return stops[stops.count - 1].pose }
        guard next > 0 else { return stops[0].pose }
        let a = stops[next - 1], b = stops[next], span = b.at - a.at, t = (time - a.at) / span
        return a.pose.indices.map { i in
            let from = a.pose[i], to = b.pose[i]
            if steady == true { return from + (to - from) * t }
            // A smooth curve through all the stops that never goes past one of them.
            let slope = (to - from) / span
            let before = next > 1 ? (from - stops[next - 2].pose[i]) / (a.at - stops[next - 2].at) : 0
            let after = next + 1 < stops.count ? (stops[next + 1].pose[i] - to) / (stops[next + 1].at - b.at) : 0
            let out = Self.blend(before, slope) * span, into = Self.blend(slope, after) * span
            let t2 = t * t, t3 = t2 * t
            return (2 * t3 - 3 * t2 + 1) * from + (t3 - 2 * t2 + t) * out + (3 * t2 - 2 * t3) * to + (t3 - t2) * into
        }
    }

    private static func blend(_ a: Double, _ b: Double) -> Double { a * b <= 0 ? 0 : 2 * a * b / (a + b) }
}

// MARK: - Drawing it

extension Drawing.Shape {
    var path: Path {
        let x = self.x ?? 50, y = self.y ?? 50
        switch kind {
        case "circle":
            let r = self.r ?? 5
            return Path(ellipseIn: CGRect(x: x - r, y: y - r, width: 2 * r, height: 2 * r))
        case "rect":
            let w = self.w ?? 10, h = self.h ?? 10
            return Path(roundedRect: CGRect(x: x - w / 2, y: y - h / 2, width: w, height: h), cornerRadius: min(2, min(w, h) / 4))
        case "line", "arrow":
            let points = (self.points ?? []).filter { $0.count == 2 }.map { CGPoint(x: $0[0], y: $0[1]) }
            return Self.line(points, smooth: smooth == true, closed: closed == true)
        default:
            return Path(CGRect(x: x - 5, y: y - 5, width: 10, height: 10)) // text turns around its own middle
        }
    }

    private static func line(_ p: [CGPoint], smooth: Bool, closed: Bool) -> Path {
        var path = Path()
        guard let first = p.first else { return path }
        path.move(to: first)
        if smooth, p.count > 2 {
            let n = p.count
            func at(_ i: Int) -> CGPoint { closed ? p[(i + n) % n] : p[min(max(i, 0), n - 1)] }
            for i in 0..<(closed ? n : n - 1) {
                let a = at(i - 1), b = at(i), c = at(i + 1), d = at(i + 2)
                path.addCurve(to: c, control1: CGPoint(x: b.x + (c.x - a.x) / 6, y: b.y + (c.y - a.y) / 6),
                              control2: CGPoint(x: c.x - (d.x - b.x) / 6, y: c.y - (d.y - b.y) / 6))
            }
        } else { path.addLines(p) }
        if closed { path.closeSubpath() }
        return path
    }

    func draw(in canvas: GraphicsContext, at time: Double) {
        let pose = self.pose(at: time), drawn = min(1, max(0, pose[5]))
        guard pose[4] > 0.01, pose[2] > 0.001 else { return }
        var canvas = canvas
        canvas.opacity = min(1, pose[4])
        let whole = path, box = whole.boundingRect
        let middle = pivot.flatMap { $0.count == 2 ? CGPoint(x: $0[0], y: $0[1]) : nil } ?? CGPoint(x: box.midX, y: box.midY)
        canvas.translateBy(x: pose[0] + middle.x, y: pose[1] + middle.y)
        canvas.rotate(by: .degrees(pose[3]))
        canvas.scaleBy(x: pose[2], y: pose[2])
        canvas.translateBy(x: -middle.x, y: -middle.y)

        let paint = GraphicsContext.Shading.color(.named(color)), line = width ?? 2
        let style = StrokeStyle(lineWidth: line, lineCap: .round, lineJoin: .round)
        switch kind {
        case "text":
            canvas.draw(Text(text ?? "").font(.system(size: size ?? 10, weight: .semibold, design: .rounded)).foregroundStyle(Color.named(color)), at: CGPoint(x: x ?? 50, y: y ?? 50))
        case "arrow":
            guard drawn > 0.02 else { return }
            let shaft = whole.trimmedPath(from: 0, to: drawn)
            canvas.stroke(shaft, with: paint, style: style)
            if let tip = shaft.currentPoint, let tail = whole.trimmedPath(from: 0, to: max(0.01, drawn - 0.05)).currentPoint {
                let angle = atan2(tip.y - tail.y, tip.x - tail.x), length = 3 + line * 1.5
                var head = Path()
                head.move(to: CGPoint(x: tip.x - length * cos(angle - 0.5), y: tip.y - length * sin(angle - 0.5)))
                head.addLine(to: tip)
                head.addLine(to: CGPoint(x: tip.x - length * cos(angle + 0.5), y: tip.y - length * sin(angle + 0.5)))
                canvas.stroke(head, with: paint, style: style)
            }
        default:
            if fill == true {
                canvas.opacity *= drawn
                canvas.fill(whole, with: paint)
            } else if drawn > 0 { canvas.stroke(drawn < 1 ? whole.trimmedPath(from: 0, to: drawn) : whole, with: paint, style: style) }
        }
    }
}

struct DrawingFrame: View {
    let drawing: Drawing
    let time: Double

    var body: some View {
        Canvas { canvas, size in
            let unit = min(size.width, size.height) / 100
            canvas.translateBy(x: (size.width - 100 * unit) / 2, y: (size.height - 100 * unit) / 2)
            canvas.scaleBy(x: unit, y: unit)
            for shape in drawing.shapes { shape.draw(in: canvas, at: time) }
        }
        .aspectRatio(1, contentMode: .fit)
        .accessibilityElement()
        .accessibilityLabel("Drawing: \(drawing.title)")
        .accessibilityValue(drawing.captions?.map(\.text).joined(separator: ". ") ?? "")
    }
}

/// Plays by itself, on a page or in an answer.
struct DrawingLoop: View {
    let drawing: Drawing
    @State private var start = Date()
    @Environment(\.isLuminanceReduced) private var wristDown

    var body: some View {
        TimelineView(.animation(minimumInterval: 1 / 30, paused: wristDown)) { context in
            let time = drawing.time(after: context.date.timeIntervalSince(start))
            VStack(spacing: 2) {
                DrawingFrame(drawing: drawing, time: time)
                if drawing.captions != nil { CaptionLine(text: drawing.caption(at: time)) }
            }
        }
        .onChange(of: drawing) { start = Date() }
    }
}

struct CaptionLine: View {
    let text: String?

    var body: some View {
        Text(text ?? " ")
            .font(.caption2).multilineTextAlignment(.center).lineLimit(2, reservesSpace: true).minimumScaleFactor(0.8)
            .frame(maxWidth: .infinity)
            .id(text)
            .transition(.opacity)
            .animation(.easeInOut(duration: 0.25), value: text)
    }
}

/// The whole screen for one drawing. Tap to pause, turn the crown to go back and forth.
struct DrawingScreen: View {
    let drawing: Drawing
    @ObservedObject var model: WatchModel
    @Environment(\.dismiss) private var dismiss
    @Environment(\.isLuminanceReduced) private var wristDown
    @State private var playing = true
    @State private var from = 0.0 // seconds into the drawing when it last started or stopped
    @State private var since = Date()
    @State private var crown = 0.0

    private func time(_ now: Date) -> Double { playing ? drawing.time(after: from + now.timeIntervalSince(since)) : from }

    var body: some View {
        ScrollView {
            VStack(spacing: 6) {
                TimelineView(.animation(minimumInterval: 1 / 30, paused: !playing || wristDown)) { context in
                    let time = self.time(context.date)
                    VStack(spacing: 3) {
                        DrawingFrame(drawing: drawing, time: time)
                            .overlay { if !playing { Image(systemName: "pause.fill").font(.title3).padding(10).background(.ultraThinMaterial, in: Circle()) } }
                        ProgressView(value: min(time, drawing.seconds), total: drawing.seconds).tint(model.accent).accessibilityHidden(true)
                        if drawing.captions != nil { CaptionLine(text: drawing.caption(at: time)) }
                    }
                }
                .contentShape(Rectangle())
                .onTapGesture { playing ? pause(at: time(Date())) : play(from: from >= drawing.seconds ? 0 : from) }
                .focusable()
                .digitalCrownRotation($crown, from: 0, through: drawing.seconds, by: 0.05, sensitivity: .medium, isContinuous: true, isHapticFeedbackEnabled: false)
                .onChange(of: crown) { old, new in
                    let turned = new - old
                    guard abs(turned) < drawing.seconds / 2 else { return } // it went around
                    pause(at: min(drawing.seconds, max(0, time(Date()) + turned)))
                }
                HStack {
                    Button { play(from: 0) } label: { Image(systemName: "arrow.counterclockwise").frame(maxWidth: .infinity) }.accessibilityLabel("Play again")
                    TextFieldLink(prompt: Text("Slower, in blue")) { Image(systemName: "wand.and.stars").frame(maxWidth: .infinity) } onSubmit: { said in
                        dismiss()
                        Task { await model.ask("Change the drawing: \(said)") }
                    }
                    .accessibilityLabel("Change it")
                    Button { dismiss(); Task { await model.keep(drawing) } } label: { Image(systemName: "plus.square.on.square").frame(maxWidth: .infinity) }.accessibilityLabel("Keep as a screen")
                }
            }
            .padding(.horizontal, 2)
        }
        .navigationTitle(drawing.title)
    }

    private func play(from second: Double) {
        from = second
        since = Date()
        playing = true
    }

    private func pause(at second: Double) {
        from = second
        playing = false
    }
}
