import UIKit
import UserNotifications

/// What this iPhone can do for Claire, and what she can look up on it. Each ability is in its own file in this folder and adds
/// itself to one of the two lists. The cloud asks for them by name: glasses/phone.js.
///
/// A look-up is asked for with an answer, and its result goes back with the same question, so that she can answer it. Things
/// he often asks about are looked up before the question is sent, which saves that round.
@MainActor
final class Hands {
    static let shared = Hands.all()

    struct Hand {
        /// Only when she has said her answer: it makes a sound of its own or leaves the app.
        var late = false
        let run: @MainActor ([String: Any]) async throws -> Void
    }

    enum Finding {
        case text(String)
        case picture(Data)
    }

    struct Look {
        /// Words in a question that need this. Looked up ahead only if iOS doesn't have to ask him first.
        var words: NSRegularExpression?
        var allowed: @MainActor () -> Bool = { true }
        let run: @MainActor (_ ask: String, _ input: [String: Any]) async throws -> Finding
    }

    private(set) var hands: [String: Hand] = [:]
    private(set) var looks: [String: Look] = [:]
    let screen: OnScreen
    // What only the conversation can give or do.
    var lastPicture: (() -> Data?)?
    var changeVoice: ((_ speed: Double?, _ volume: Double?) -> Void)?
    var besideMusic: (() -> Void)?

    init(screen: OnScreen? = nil) { self.screen = screen ?? OnScreen() }

    func add(_ name: String, late: Bool = false, _ run: @escaping @MainActor ([String: Any]) async throws -> Void) { hands[name] = Hand(late: late, run: run) }
    func addLook(_ name: String, words: String? = nil, allowed: @escaping @MainActor () -> Bool = { true }, _ run: @escaping @MainActor (String, [String: Any]) async throws -> Finding) {
        looks[name] = Look(words: words.map { try! NSRegularExpression(pattern: #"\b(?:\#($0))\b"#, options: .caseInsensitive) }, allowed: allowed, run: run)
    }

    private static func all() -> Hands {
        let hands = Hands()
        hands.addContacts()
        hands.addReminders()
        hands.addMusic()
        hands.addLinks()
        hands.addSettings()
        hands.addPictures()
        hands.addPlaces()
        hands.addMotion()
        return hands
    }

    /// For `can`: the hands by name, and the look-ups with "look:" in front.
    var can: [String] { hands.keys.sorted() + looks.keys.sorted().map { "look:" + $0 } }

    /// What a question will need, looked up before it is sent.
    func ahead(of text: String) async -> [Found] {
        let needed = looks.filter { $0.value.words?.firstMatch(in: text, range: NSRange(text.startIndex..., in: text)) != nil && $0.value.allowed() }
        return await find(needed.keys.sorted().map { ["what": $0] }, patience: 2)
    }

    struct Found {
        let what: String
        let ask: String
        var text = ""
        var picture: Data?
        var json: [String: Any] { ["what": what, "ask": ask, "found": picture == nil ? text : "The picture that comes with this message."] }
    }

    /// Never fails: she should know what went wrong, and say it.
    func find(_ wanted: [[String: Any]], patience: Double = 12) async -> [Found] {
        var out: [Found] = []
        for one in wanted {
            let what = one["what"] as? String ?? "", ask = one["ask"] as? String ?? ""
            guard let look = looks[what] else { continue }
            let finding = await within(patience) { () -> Finding in
                do { return try await look.run(ask, one) } catch { return .text("Problem: \(error.localizedDescription)") }
            }
            switch finding {
            case .text(let text): out.append(Found(what: what, ask: ask, text: String(text.prefix(6000))))
            case .picture(let jpeg): out.append(Found(what: what, ask: ask, picture: jpeg))
            case nil: out.append(Found(what: what, ask: ask, text: "Problem: it took too long."))
            }
        }
        return out
    }
}

/// The result of `work`, or nil after so many seconds.
@MainActor
func within<T>(_ seconds: Double, _ work: @escaping @MainActor () async -> T) async -> T? {
    await withCheckedContinuation { done in
        var open = true
        let give: @MainActor (_ value: T?) -> Void = { value in
            guard open else { return }
            open = false
            done.resume(returning: value)
        }
        Task { @MainActor in give(await work()) }
        Task { @MainActor in
            try? await Task.sleep(for: .seconds(seconds))
            give(nil)
        }
    }
}

/// iOS lets an app open other apps, or ask for a permission, only while it is on the screen. What has to wait for that leaves
/// a notification, and happens when he comes back to the app within ten minutes.
@MainActor
final class OnScreen {
    private let isOn: @MainActor () -> Bool
    private let remind: @MainActor (String) async -> Void
    private var waiting: (work: @MainActor () async throws -> Void, until: Date)?

    init(isOn: @escaping @MainActor () -> Bool = { UIApplication.shared.applicationState == .active },
         remind: @escaping @MainActor (String) async -> Void = OnScreen.notify) {
        self.isOn = isOn
        self.remind = remind
    }

    /// `tap` is what the notification says, such as "Tap to call Mom".
    func run(_ tap: String, _ work: @escaping @MainActor () async throws -> Void) async throws {
        if isOn() { return try await work() }
        waiting = (work, Date().addingTimeInterval(600))
        await remind(tap)
    }

    func opened() async throws {
        guard isOn(), let waiting else { return }
        self.waiting = nil
        if waiting.until > Date() { try await waiting.work() }
    }

    /// For permissions: iOS can only ask him while he is looking.
    func needs(_ name: String, unless allowed: Bool) throws {
        guard allowed || isOn() else { throw CloudError(message: "Open Sidekick once and ask me again. Your iPhone has to ask you first if I may use \(name).") }
    }

    static func notify(_ text: String) async { await Hands.note(title: "Claire", text, id: "waiting") }
}

extension Hands {
    static func note(title: String, _ text: String, id: String = "note-" + UUID().uuidString) async {
        let content = UNMutableNotificationContent()
        content.title = title
        content.body = text
        content.sound = .default
        try? await UNUserNotificationCenter.current().add(UNNotificationRequest(identifier: id, content: content, trigger: nil))
    }
}
