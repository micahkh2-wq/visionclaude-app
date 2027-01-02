import AlarmKit
import SwiftUI
import UserNotifications

/// Something Claude asks the phone itself to do. The cloud can't: it has no way to make the phone ring.
enum PhoneAction: Equatable {
    case setTimer(seconds: TimeInterval, name: String)
    case cancelTimers
    case update(build: Int)
    case text(to: String, message: String)
    case hand(String, [String: Any])    // one of `Hands`
    case look([String: Any])            // something to look up, and then ask again with what was found

    /// What this app can do, sent along so that Claude doesn't promise more than an older app can keep.
    static let known = ["timer", "update", "news"]
    static let tooOld = "This version of the app can't do that. Install the newest one."

    static func == (a: PhoneAction, b: PhoneAction) -> Bool { String(describing: a) == String(describing: b) }

    /// Another person hears of it, or it leaves the app. Not done any more once he has stopped her.
    var needsHisEar: Bool {
        switch self {
        case .text, .look: return true
        case .hand(let name, _): return ["call", "draft", "open", "shortcut"].contains(name)
        default: return false
        }
    }

    init?(_ json: [String: Any], hands: Set<String> = []) {
        switch json["do"] as? String {
        case "set_timer":
            guard let seconds = json["seconds"] as? Double, seconds >= 1, seconds <= 86400 else { return nil }
            self = .setTimer(seconds: seconds, name: json["name"] as? String ?? "Timer")
        case "cancel_timers": self = .cancelTimers
        case "update":
            guard let build = json["build"] as? Int else { return nil }
            self = .update(build: build)
        case "text":
            guard let to = json["to"] as? String, let message = json["text"] as? String, !to.isEmpty, !message.isEmpty else { return nil }
            self = .text(to: to, message: message)
        case "look": self = .look(json)
        case let name? where hands.contains(name): self = .hand(name, json)
        default: return nil
        }
    }
}

struct Answer {
    let reply: String
    var rest = "" // what was not in the sentences that came before it
    var actions: [PhoneAction] = []
    var did: [String] = []
    var sentChange = false // a coding session or the laptop is at work, and there will be news
}

// Here and not in Cloud.swift, because the watch app uses that file too and has no timers.
extension Cloud {
    /// `found` is what the phone looked up for this question, and `done` what was already done for it.
    func ask(_ text: String, image: Data?, history: [Turn], style: String, canText: Bool = false, place: String? = nil,
             hands: [String] = [], found: [[String: Any]] = [], done: [String] = [], say: ((String) async -> Void)? = nil) async throws -> Answer {
        var extra: [String: Any] = [
            "can": PhoneAction.known + (canText ? ["text"] : []) + hands, "build": Updates().installed,
            "open": await MainActor.run { UIApplication.shared.applicationState == .active },
        ]
        if let place { extra["place"] = place }
        if !found.isEmpty { extra["found"] = found }
        if !done.isEmpty { extra["done"] = done }
        var heard = false
        let out = try await answer(text, image: image, history: history, style: style, extra: extra, say: say.map { say in { heard = true; await say($0) } })
        let wanted = out["phone"] as? [[String: Any]] ?? [], actions = wanted.compactMap { PhoneAction($0, hands: Set(hands)) }
        // Never repeat "the timer is set" over something this app didn't understand.
        guard actions.count == wanted.count else { throw CloudError(message: PhoneAction.tooOld) }
        let did = out["did"] as? [String] ?? []
        let reply = out["reply"] as? String ?? ""
        return Answer(reply: reply, rest: out["rest"] as? String ?? (heard ? "" : reply), actions: actions, did: did, sentChange: did.contains("request_change") || did.contains("send_change") || did.contains("laptop_job") || did.contains("set_order"))
    }
}

/// Rings at a set time, also when the phone is locked or the app is closed.
protocol Bell {
    /// Asks for permission. Only while the app is open: with the phone in a pocket nobody can answer.
    func prepare() async
    func ring(at time: Date, name: String) async throws
    func cancelAll() throws
}

/// iOS keeps the time, so nothing here has to stay running. On iOS 26 it is a real alarm, which also rings through
/// silent mode and Focus. On older versions, or if alarms aren't allowed, it is a notification with a sound.
struct PhoneBell: Bell {
    private var center: UNUserNotificationCenter { .current() }

    func prepare() async {
        if #available(iOS 26.0, *) { _ = try? await AlarmManager.shared.requestAuthorization() }
        _ = try? await center.requestAuthorization(options: [.alert, .sound])
    }

    func ring(at time: Date, name: String) async throws {
        if #available(iOS 26.0, *), AlarmManager.shared.authorizationState == .authorized {
            do { return try await alarm(at: time, name: name) } catch { print("alarm: \(error)") } // then a notification
        }
        guard await center.notificationSettings().authorizationStatus == .authorized else {
            throw CloudError(message: "The timer didn't start. Allow alarms and notifications for Sidekick in iPhone Settings, then ask again.")
        }
        let content = UNMutableNotificationContent()
        content.title = name
        content.body = "Time is up."
        content.sound = .default
        let trigger = UNTimeIntervalNotificationTrigger(timeInterval: max(1, time.timeIntervalSinceNow), repeats: false)
        do { try await center.add(UNNotificationRequest(identifier: UUID().uuidString, content: content, trigger: trigger)) } catch {
            throw CloudError(message: "The timer didn't start. Try again.")
        }
    }

    func cancelAll() throws {
        center.removeAllPendingNotificationRequests() // only timers wait for a time: everything else is shown at once
        guard #available(iOS 26.0, *) else { return }
        do { for alarm in try AlarmManager.shared.alarms { try AlarmManager.shared.cancel(id: alarm.id) } } catch {
            throw CloudError(message: "I couldn't cancel the timer. Try again.")
        }
    }

    // An alarm for a fixed time, not AlarmKit's countdown: that one needs a widget of its own to ring reliably.
    @available(iOS 26.0, *)
    private func alarm(at time: Date, name: String) async throws {
        struct NoDetails: AlarmMetadata {}
        let stop = AlarmButton(text: "Stop", textColor: .white, systemImageName: "stop.fill")
        let alert = AlarmPresentation.Alert(title: LocalizedStringResource(stringLiteral: name), stopButton: stop)
        let attributes = AlarmAttributes<NoDetails>(presentation: AlarmPresentation(alert: alert), metadata: nil, tintColor: .orange)
        let soonest = Date().addingTimeInterval(1)
        _ = try await AlarmManager.shared.schedule(id: UUID(), configuration: .alarm(schedule: .fixed(max(time, soonest)), attributes: attributes))
    }
}

extension Bell {
    /// `asked` is when he said it, so the time Claude takes to answer isn't added to the timer.
    func perform(_ actions: [PhoneAction], asked: Date) async throws {
        for action in actions {
            switch action {
            case .setTimer(let seconds, let name): try await ring(at: asked.addingTimeInterval(seconds), name: name)
            case .cancelTimers: try cancelAll()
            case .update, .text, .hand, .look: break // not the bell's work: SessionViewModel passes them on
            }
        }
    }
}
