import AVFoundation
import SwiftUI

/// A screen: one of the five that come with the app, or one of his own.
struct Page: Hashable {
    let id: String
    static let now = Page(id: "now"), ask = Page(id: "ask"), camera = Page(id: "camera"), day = Page(id: "day"), todos = Page(id: "todos")
    static let builtIn = [now, ask, camera, day, todos]

    var name: String { ["now": "Now", "ask": "Ask", "camera": "Camera", "day": "Day", "todos": "To-dos"][id] ?? "" }
    var icon: String { ["now": "sparkles", "ask": "mic.fill", "camera": "camera.fill", "day": "calendar", "todos": "checklist"][id] ?? "square.grid.2x2" }
}

/// What can open on top of the screens.
enum Sheet: Identifiable, Equatable {
    case controls, screens, drawing(Drawing), newEvent(String), editEvent(DayEvent), newTodo, editTodo(DayItem)

    var id: String {
        switch self {
        case .controls: return "controls"
        case .screens: return "screens"
        case .drawing(let d): return "drawing" + d.title
        case .newEvent: return "newEvent"
        case .editEvent(let e): return "event" + e.id
        case .newTodo: return "newTodo"
        case .editTodo(let i): return "todo" + i.id
        }
    }
}

struct Message: Identifiable, Equatable {
    let id = UUID()
    let role: Turn.Role
    let text: String
    var drawing: Drawing?
}

struct GlassesPicture: Equatable {
    let id: String
    let preview: Data
}

@MainActor
final class WatchModel: ObservableObject {
    static let shared = WatchModel()

    @Published var page = Page.now
    @Published private(set) var schedule: Schedule?
    @Published private(set) var messages: [Message] = []
    @Published private(set) var phone: PhoneStatus?
    @Published private(set) var picture: GlassesPicture?
    @Published private(set) var isReading = false
    /// What is going on right now, such as "Thinking". Nil when idle.
    @Published private(set) var busy: String?
    /// A problem, or a short confirmation, to show over the screen.
    @Published var notice: String?
    @Published var toast: Toast?
    @Published var sheet: Sheet?
    @Published var watchSpeaks = UserDefaults.standard.object(forKey: "watchSpeaks") as? Bool ?? true {
        didSet {
            UserDefaults.standard.set(watchSpeaks, forKey: "watchSpeaks")
            if !watchSpeaks { stopReading() }
        }
    }

    private let keys: KeyStore
    private let cloud: Cloud
    private let askPhone: ([String: Any]) async throws -> [String: Any]
    private let voice = Voice()
    private let live: Bool
    private var lastAsk = Date.distantPast
    private var counting: [String: Task<Void, Never>] = [:]

    init(keys: KeyStore = Keychain(), cloud: Cloud? = nil, live: Bool = true, askPhone: (([String: Any]) async throws -> [String: Any])? = nil) {
        self.keys = keys
        self.cloud = cloud ?? Cloud(keys: keys)
        self.live = live
        self.askPhone = askPhone ?? { try await PhoneLink.shared.send($0) }
        voice.onChange = { [weak self] in self?.isReading = $0 }
        if live, let data = UserDefaults.standard.data(forKey: "schedule") { schedule = try? JSONDecoder().decode(Schedule.self, from: data) }
        #if DEBUG
        if !live { showSample() }
        #endif
    }

    var lastReply: String? { messages.last { $0.role == .assistant }?.text }
    var today: String { NewYork.day(Date()) }
    var accent: Color { .named(schedule?.layout?.color) }
    var ownScreens: [OwnScreen] { schedule?.screens ?? [] }

    /// All screens in his order. The hidden ones only for the list where he can bring them back.
    func pages(withHidden: Bool = false) -> [Page] {
        let all = Page.builtIn + ownScreens.map { Page(id: $0.id) }
        guard let layout = schedule?.layout else { return all }
        let ordered = layout.order.map { Page(id: $0) }.filter(all.contains)
        return (ordered + all.filter { !ordered.contains($0) }).filter { withHidden || !layout.hidden.contains($0.id) }
    }

    func name(of page: Page) -> String { ownScreens.first { $0.id == page.id }?.title ?? page.name }
    func icon(of page: Page) -> String { ownScreens.first { $0.id == page.id }?.icon ?? page.icon }

    // MARK: - Starting

    func appeared() async {
        guard live else { return }
        PhoneLink.shared.start()
        await refresh()
        await updatePhone()
    }

    func refresh() async {
        guard live else { return }
        do {
            let fresh = try await withKey { try await $0.schedule(from: NewYork.day(NewYork.add(days: -3, to: Date())), to: NewYork.day(NewYork.add(days: 7, to: Date()))) }
            withAnimation { schedule = fresh }
            if !pages().contains(page) { page = pages().first ?? .ask }
            UserDefaults.standard.set(try? JSONEncoder().encode(fresh), forKey: "schedule")
        } catch { if schedule == nil { show(error) } }
    }

    /// The iPhone's key, fetched once and then kept in the watch's own keychain. If the cloud no longer accepts it,
    /// the iPhone is asked for the current one.
    @discardableResult
    private func withKey<T>(_ work: (Cloud) async throws -> T) async throws -> T {
        if keys.key == nil { try await fetchKey() }
        do { return try await work(cloud) } catch let error as CloudError where error.isNotPaired {
            let old = keys.key
            try await fetchKey()
            guard keys.key != old else { throw CloudError(message: "Docket no longer accepts this iPhone. Open VisionClaude on it to fix that.") }
            return try await work(cloud)
        }
    }

    private func fetchKey() async throws {
        let out = try await askPhone(["do": "status"])
        guard let key = out["key"] as? String, !key.isEmpty else { throw CloudError(message: "Set up VisionClaude on your iPhone first.") }
        keys.key = key
        phone = PhoneStatus(out)
    }

    // MARK: - Asking

    func ask(_ said: String) async {
        let text = said.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else { return }
        await run("Thinking") {
            self.page = .ask
            let history = self.history()
            self.messages.append(Message(role: .user, text: text))
            var extra: [String: Any] = ["device": "watch"]
            // "Slower" or "make it red" is about the drawing he just saw.
            if !history.isEmpty, let drawing = self.messages.last(where: { $0.drawing != nil })?.drawing?.json { extra["showing"] = drawing }
            let out = try await self.withKey { try await $0.answer(text, image: nil, history: history, style: "No picture came with this. ", extra: extra) }
            self.answered(out)
        }
    }

    private func history() -> [Turn] {
        if lastAsk.timeIntervalSinceNow < -1800 { messages.removeAll() } // a new conversation
        return messages.suffix(8).map { Turn(role: $0.role, text: $0.text) }
    }

    private func answered(_ out: [String: Any]) {
        let reply = out["reply"] as? String ?? "", drawing = Drawing.decode(out["drawing"])
        withAnimation(.spring(duration: 0.4)) { messages.append(Message(role: .assistant, text: reply, drawing: drawing)) }
        lastAsk = Date()
        Haptic.play(.notification)
        if watchSpeaks { read(reply) }
        if let drawing { sheet = .drawing(drawing) }
        Task { // Claude may have changed something, or made a screen to look at
            await refresh()
            if let id = out["screen"] as? String, pages().contains(Page(id: id)) { withAnimation { page = Page(id: id) } }
        }
    }

    func newChat() {
        stopReading()
        messages.removeAll()
    }

    func read(_ text: String) { if live { voice.read(text) } }
    func stopReading() { voice.stop() }

    // MARK: - Camera

    func takePicture() async {
        await run("Taking a picture") {
            self.page = .camera
            self.picture = nil
            let out = try await self.askPhone(["do": "picture"])
            guard let id = out["id"] as? String, let preview = out["preview"] as? Data else { throw CloudError(message: "The picture didn't arrive. Try again.") }
            withAnimation(.spring(duration: 0.5)) { self.picture = GlassesPicture(id: id, preview: preview) }
            Haptic.play(.success)
        }
    }

    func dropPicture() { picture = nil }

    func sendPictureToDocket() async {
        guard let picture else { return }
        await run("Sending") {
            let out = try await self.askPhone(["do": "docket", "id": picture.id])
            self.picture = nil
            self.toast = Toast(text: out["note"] as? String ?? "It's in Docket.")
        }
    }

    func askAboutPicture(_ said: String) async {
        let text = said.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let picture, !text.isEmpty else { return }
        await run("Thinking") {
            let history = self.history().suffix(4).map { ["role": $0.role.rawValue, "text": String($0.text.prefix(2000))] }
            self.messages.append(Message(role: .user, text: text))
            self.page = .ask
            let out = try await self.askPhone(["do": "ask", "id": picture.id, "text": text, "history": history])
            guard out["reply"] is String else { throw CloudError(message: "Claude sent no answer. Try again.") }
            self.picture = nil
            self.answered(out)
        }
    }

    // MARK: - Schedule and to-dos

    func move(_ event: DayEvent, _ move: Move) async {
        await change("Moving") { try await $0.press("change_event", move.input(for: event)) }
    }

    func cancel(_ event: DayEvent) async {
        await change("Cancelling", undo: { await self.change("Putting it back") { try await $0.press("change_event", ["id": event.id, "action": "restore"]) } }) {
            try await $0.press("change_event", ["id": event.id, "action": "cancel"])
        }
    }

    func add(_ draft: EventDraft) async {
        await change("Adding") { try await $0.press("add_event", draft.asNew) }
    }

    func edit(_ event: DayEvent, _ draft: EventDraft) async {
        guard let input = draft.changes(to: event) else { return }
        await change("Saving") { try await $0.press("change_event", input) }
    }

    /// Runs a button's request, says what came of it, and gets the new state.
    private func change(_ label: String, undo: (() async -> Void)? = nil, _ work: @escaping (Cloud) async throws -> [String: Any]) async {
        await run(label) {
            let out = try await self.withKey(work)
            Haptic.play(.success)
            var back: (() -> Void)?
            if let undo { back = { Task { await undo() } } }
            self.toast = Toast(text: Self.summary(of: out), undo: back)
            await self.refresh()
        }
    }

    static func summary(of out: [String: Any]) -> String {
        var words = [outcome(of: out)]
        if let room = out["room"] as? String, room.hasPrefix("To make room") { words.append(room) }
        if let note = out["note"] as? String { words.append(note) }
        return words.joined(separator: " ")
    }

    private static func outcome(of out: [String: Any]) -> String {
        func said(_ key: String) -> String? { out[key] as? String }
        if let title = said("changed") {
            let now: String = said("now") ?? said("day") ?? "changed"
            return "\(title): \(now)."
        }
        if let title = said("added") { return "Added \(title), \(said("when") ?? "")." }
        if let text = said("added_to_docket") { return "Added \(text)." }
        if let title = said("cancelled") { return "Cancelled \(title)." }
        if let title = said("restored") ?? said("back") { return "\(title) is back." }
        if let text = said("removed") { return "Removed \(text)." }
        if let title = said("saved") { return "Saved \(title)." }
        return out["already_there"] == nil ? "Done." : "That was already there."
    }

    // MARK: - To-dos

    func add(todo text: String, day: String, kind: String, course: String) async {
        await change("Adding") { try await $0.press("add_todo", ["text": text, "date": day, "kind": kind, "course": course]) }
    }

    func edit(_ item: DayItem, text: String, day: String, kind: String, course: String) async {
        await change("Saving") { try await $0.press("change_todo", ["id": item.id, "action": "change", "text": text, "date": day, "kind": kind, "course": course]) }
    }

    func remove(_ item: DayItem) async {
        await change("Removing", undo: { await self.add(todo: item.text, day: item.date, kind: item.kind, course: item.course) }) {
            try await $0.press("change_todo", ["id": item.id, "action": "remove"])
        }
    }

    // MARK: - His own screens

    /// Keeps a drawing as a screen, without Claude.
    func keep(_ drawing: Drawing) async {
        guard let json = drawing.json else { return }
        await change("Saving") {
            try await $0.press("save_screen", ["title": String(drawing.title.prefix(24)), "icon": "play.circle.fill", "parts": [["kind": "drawing", "drawing": json]]])
        }
    }

    func removeScreen(_ screen: OwnScreen) async {
        await change("Removing", undo: { await self.undoScreen(screen.id) }) { try await $0.press("remove_screen", ["id": screen.id]) }
    }

    func undoScreen(_ id: String) async { await change("Going back") { try await $0.press("undo_screen", ["id": id]) } }

    /// Shows the new order at once, and gets the real one back if the cloud didn't take it.
    func arrange(order: [String]? = nil, hidden: [String]? = nil, color: String? = nil) async {
        var layout = schedule?.layout ?? Layout(order: pages(withHidden: true).map(\.id), hidden: [], color: "orange")
        layout.order = order ?? layout.order
        layout.hidden = hidden ?? layout.hidden
        layout.color = color ?? layout.color
        withAnimation { schedule?.layout = layout }
        guard live else { return }
        do { try await withKey { try await $0.press("arrange_screens", ["order": layout.order, "hidden": layout.hidden, "color": layout.color]) } } catch {
            show(error)
            await refresh()
        }
    }

    /// Counts at once on screen. The cloud gets the last number, once the tapping stops.
    func count(_ screen: OwnScreen, _ part: Int, by step: Double) {
        guard let i = schedule?.screens?.firstIndex(where: { $0.id == screen.id }), let old = schedule?.screens?[i].parts[part] else { return }
        let value = max(0, (old.value ?? 0) + step)
        schedule?.screens?[i].parts[part].value = value
        let reached = old.total.map { (old.value ?? 0) < $0 && value >= $0 } ?? false
        Haptic.play(reached ? .success : .click)
        guard live else { return }
        let key = "\(screen.id) \(part)"
        counting[key]?.cancel()
        counting[key] = Task {
            try? await Task.sleep(for: .milliseconds(700))
            guard !Task.isCancelled else { return }
            do { try await withKey { try await $0.press("set_count", ["id": screen.id, "part": part, "value": value]) } } catch { show(error) }
        }
    }

    // MARK: - Ticking off and notes

    /// Ticks at once on screen, and puts it back if the cloud didn't take it.
    func tick(_ item: DayItem) async {
        let done = !item.done
        withAnimation(.spring(duration: 0.35)) { set(item.id, done: done) }
        Haptic.play(done ? .success : .click)
        guard live else { return }
        do { try await withKey { try await $0.check(item.id, done: done) } } catch {
            set(item.id, done: item.done)
            show(error)
        }
    }

    private func set(_ id: String, done: Bool) {
        guard let i = schedule?.items.firstIndex(where: { $0.id == id }) else { return }
        schedule?.items[i].done = done
    }

    func saveNote(_ text: String) async {
        guard !text.trimmingCharacters(in: .whitespaces).isEmpty else { return }
        await run("Saving") {
            try await self.withKey { try await $0.press("save_note", ["text": text]) }
            Haptic.play(.success)
            self.toast = Toast(text: "Saved to your Inbox.")
        }
    }

    // MARK: - The iPhone's switches

    func updatePhone() async {
        guard live, let out = try? await askPhone(["do": "status"]) else {
            if live { phone = nil }
            return
        }
        phone = PhoneStatus(out)
        if let key = out["key"] as? String, !key.isEmpty, key != keys.key { keys.key = key }
    }

    func setPhone(_ name: String, _ on: Bool) async {
        do {
            let out = try await askPhone(["do": "set", name: on])
            phone = PhoneStatus(out)
            if let note = out["note"] as? String { notice = note }
        } catch { show(error) }
    }

    /// Nothing is said aloud anywhere. Replies are only on the watch's screen.
    var isQuiet: Bool { !watchSpeaks && phone?.glassesSpeak == false }

    func setQuiet(_ quiet: Bool) async {
        watchSpeaks = !quiet
        await setPhone("glassesSpeak", !quiet)
    }

    // MARK: - Helpers

    private func run(_ label: String, _ work: @escaping () async throws -> Void) async {
        guard live, busy == nil else { return }
        stopReading()
        busy = label
        notice = nil
        toast = nil
        let awake = StayAwake()
        defer {
            awake.end()
            busy = nil
        }
        do { try await work() } catch {
            Haptic.play(.failure)
            show(error)
        }
    }

    private func show(_ error: Error) { notice = error.localizedDescription }

    #if DEBUG
    /// The kind of drawing Claude sends.
    static let throwing: Drawing = {
        func height(_ t: Double) -> Double { -240 * t * (1 - t) }
        var arc: [[Double]] = [], along: [Drawing.Move] = []
        for n in 0...10 {
            let t = Double(n) / 10
            arc.append([10 + 80 * t, 80 + height(t)])
            along.append(Drawing.Move(at: 4 * t, dx: 80 * t, dy: height(t)))
        }
        typealias Shape = Drawing.Shape
        let ground = Shape(kind: "line", color: "gray", points: [[5, 85], [95, 85]], width: 1.5)
        let way = Shape(kind: "line", color: "blue", points: arc, width: 1.5, smooth: true, moves: [.init(at: 0, draw: 0), .init(at: 4, draw: 1)])
        let speed = Shape(kind: "arrow", color: "green", points: [[10, 80], [30, 80]], moves: along)
        let ball = Shape(kind: "circle", color: "orange", x: 10, y: 80, r: 5, fill: true, moves: along)
        let top = Shape(kind: "text", color: "white", x: 50, y: 10, size: 9, text: "top: up speed 0", moves: [.init(at: 1.7, show: 0), .init(at: 2, show: 1)])
        return Drawing(title: "A throw", seconds: 5, shapes: [ground, way, speed, ball, top],
                       captions: [.init(at: 0, text: "Sideways speed stays the same"), .init(at: 2, text: "Gravity turns up into down")])
    }()

    private func showSample() {
        let hour = 3600.0, now = Date(), today = NewYork.day(now), tomorrow = NewYork.day(NewYork.add(days: 1, to: now))
        func event(_ id: String, _ title: String, _ from: Double, _ length: Double, _ kind: String, _ place: String = "") -> DayEvent {
            DayEvent(id: id, title: title, start: now.addingTimeInterval(from * hour), end: now.addingTimeInterval((from + length) * hour), allDay: false, kind: kind, location: place, canChange: kind != "test", canCancel: kind != "test")
        }
        let minutes: [Part.Point] = [.init(label: "Mon", value: 40), .init(label: "Tue", value: 0), .init(label: "Wed", value: 55), .init(label: "Thu", value: 30), .init(label: "Fri", value: 62)]
        schedule = Schedule(today: today, events: [event("1", "Gym", 0.6, 1, "gym"), event("2", "Haircut", 2.2, 0.5, "appointment", "Main Street"), event("3", "Physics test", 24, 1, "test")], items: [
            DayItem(id: "a", text: "Lab report", date: today, course: "Physics", kind: "due", done: false),
            DayItem(id: "b", text: "Pack bag", date: today, course: "", kind: "todo", done: true, canEdit: true),
            DayItem(id: "c", text: "Unit 4 test", date: tomorrow, course: "Physics", kind: "test", done: false),
        ], screens: [
            OwnScreen(id: "s_1", title: "Training", icon: "dumbbell.fill", color: "green", parts: [
                Part(kind: "ring", label: "Gym this week", unit: "days", value: 3, total: 5),
                Part(kind: "counter", label: "Water", color: "blue", unit: "cups", value: 5, total: 8, step: 1),
                Part(kind: "chart", label: "Minutes", points: minutes),
                Part(kind: "events", label: "Coming up", match: "gym", days: 7),
            ]),
        ], layout: Layout(order: ["now", "ask", "camera", "day", "todos", "s_1"], hidden: [], color: "orange"))
        messages = [Message(role: .user, text: "Am I free tonight?"), Message(role: .assistant, text: "After your haircut you're free. Your lab report is due today, so finish that first."),
                    Message(role: .user, text: "Show me how a throw works"), Message(role: .assistant, text: "Gravity only slows the up and down part. Sideways speed never changes.", drawing: Self.throwing)]
        phone = PhoneStatus(["handsFree": true, "listening": true, "glassesSpeak": true, "glasses": "Ray-Ban Meta", "cameraReady": true])
    }
    #endif
}

/// Asks watchOS for a little more time when the wrist goes down while waiting for an answer.
private final class StayAwake {
    private let done = DispatchSemaphore(value: 0)
    init() {
        let done = self.done
        ProcessInfo.processInfo.performExpiringActivity(withReason: "Waiting for an answer") { expired in
            if expired { done.signal() } else { done.wait() }
        }
    }
    func end() { done.signal() }
}

/// Reads replies aloud on the watch, or on headphones connected to it.
private final class Voice: NSObject, AVSpeechSynthesizerDelegate {
    var onChange: ((Bool) -> Void)?
    private let synthesizer = AVSpeechSynthesizer()

    override init() {
        super.init()
        synthesizer.delegate = self
    }

    func read(_ text: String) {
        synthesizer.stopSpeaking(at: .immediate)
        let session = AVAudioSession.sharedInstance()
        try? session.setCategory(.playback, mode: .spokenAudio, options: .duckOthers)
        try? session.setActive(true)
        synthesizer.speak(AVSpeechUtterance(string: text))
    }

    func stop() { synthesizer.stopSpeaking(at: .immediate) }

    private func tell(_ reading: Bool) {
        DispatchQueue.main.async {
            // A new reply may have started by the time the last one reports that it ended.
            let reading = reading || self.synthesizer.isSpeaking
            if !reading { try? AVAudioSession.sharedInstance().setActive(false, options: .notifyOthersOnDeactivation) }
            self.onChange?(reading)
        }
    }

    func speechSynthesizer(_ s: AVSpeechSynthesizer, didStart u: AVSpeechUtterance) { tell(true) }
    func speechSynthesizer(_ s: AVSpeechSynthesizer, didFinish u: AVSpeechUtterance) { tell(false) }
    func speechSynthesizer(_ s: AVSpeechSynthesizer, didCancel u: AVSpeechUtterance) { tell(false) }
}
