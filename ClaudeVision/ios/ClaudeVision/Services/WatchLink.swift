import UIKit
import WatchConnectivity

/// Answers the Apple Watch app. The watch talks to the cloud by itself; it comes here for what only the iPhone can do:
/// hand over the key, take pictures with the glasses, and switch things on this phone.
@MainActor
final class WatchLink: NSObject {
    static let shared = WatchLink()

    /// The open app, when there is one. The watch can also start the app in the background, without a screen.
    weak var model: SessionViewModel?

    private let keys: KeyStore
    private let cloud: Cloud
    private let outbox: PictureOutbox
    private let shoot: () async throws -> Data
    /// The last picture taken for the watch. The watch gets a small copy and decides what happens to this one.
    private var held: (id: String, jpeg: Data)?

    init(keys: KeyStore = Keychain(), cloud: Cloud = .shared, outbox: PictureOutbox = .shared, shoot: (() async throws -> Data)? = nil) {
        self.keys = keys
        self.cloud = cloud
        self.outbox = outbox
        self.shoot = shoot ?? { try await Glasses.shared.takePicture() }
    }

    func start() {
        guard WCSession.isSupported() else { return }
        WCSession.default.delegate = self
        WCSession.default.activate()
    }

    /// Every answer is either what was asked for or `problem`, in words to show as they are.
    func answer(_ message: [String: Any]) async -> [String: Any] {
        let background = UIApplication.shared.beginBackgroundTask()
        defer { UIApplication.shared.endBackgroundTask(background) }
        do {
            switch message["do"] as? String {
            case "status": return status(withKey: true)
            case "set": return set(message)
            case "picture": return try await picture()
            case "docket": return try await toDocket(try find(message))
            case "ask": return try await ask(message, about: try find(message))
            default: return ["problem": "Update VisionClaude on your iPhone."]
            }
        } catch { return ["problem": error.localizedDescription] }
    }

    private func status(withKey: Bool) -> [String: Any] {
        let config = model?.config ?? ClaudeConfig.load()
        var out: [String: Any] = [
            "handsFree": config.handsFree,
            "listening": model?.state == .waiting || model?.state == .listening,
            "glassesSpeak": config.muted != true,
            "cameraReady": Glasses.shared.isRegistered && Glasses.shared.cameraAllowed != false,
        ]
        if let name = Glasses.shared.name { out["glasses"] = name }
        if withKey, let key = keys.key { out["key"] = key }
        return out
    }

    private func set(_ message: [String: Any]) -> [String: Any] {
        var config = model?.config ?? ClaudeConfig.load()
        if let on = message["handsFree"] as? Bool { config.handsFree = on }
        if let on = message["glassesSpeak"] as? Bool { config.muted = !on }
        if let model {
            model.config = config // saves it too
            if config.muted == true, model.state == .speaking { model.stopTalking() }
        } else { config.save() }

        var out = status(withKey: false)
        // iOS doesn't let an app turn the microphone on from the background.
        if message["handsFree"] as? Bool == true, out["listening"] as? Bool != true {
            out["note"] = "Open VisionClaude on your iPhone once so it can start listening."
        }
        return out
    }

    private func picture() async throws -> [String: Any] {
        let raw = try await shoot()
        guard let jpeg = Pictures.jpeg(from: raw, side: 2000), let preview = Pictures.jpeg(from: raw, side: 320, quality: 0.5) else {
            throw GlassesProblem.failed("The picture was damaged on the way.")
        }
        let id = UUID().uuidString
        held = (id, jpeg)
        return ["id": id, "preview": preview]
    }

    private func find(_ message: [String: Any]) throws -> Data {
        guard let held, held.id == message["id"] as? String else { throw CloudError(message: "Your iPhone no longer has that picture. Take it again.") }
        return held.jpeg
    }

    private func toDocket(_ jpeg: Data) async throws -> [String: Any] {
        try await outbox.add(jpeg)
        held = nil
        let report = await outbox.send()
        if let problem = report.problem {
            return ["note": report.waiting > 0 ? "It isn't in Docket yet. \(problem) Your iPhone will keep trying." : problem]
        }
        return ["note": "It's in Docket."]
    }

    private func ask(_ message: [String: Any], about jpeg: Data) async throws -> [String: Any] {
        guard let text = message["text"] as? String, !text.isEmpty else { throw CloudError(message: "I didn't catch that.") }
        let history = (message["history"] as? [[String: String]] ?? []).compactMap { h -> Turn? in
            guard let role = Turn.Role(rawValue: h["role"] ?? ""), let text = h["text"] else { return nil }
            return Turn(role: role, text: text)
        }
        let answer = try await cloud.answer(text, image: Pictures.jpeg(from: jpeg, side: 1568, quality: 0.75), history: history,
                                            style: "", extra: ["device": "watch"])
        var out: [String: Any] = ["reply": answer["reply"] ?? ""]
        if let screen = answer["screen"] { out["screen"] = screen }
        // As data, because a watch message can't hold everything JSON can. It also can't be bigger than about 65 KB.
        if let drawing = answer["drawing"], let data = try? JSONSerialization.data(withJSONObject: drawing), data.count < 50_000 { out["drawing"] = data }
        return out
    }
}

extension WatchLink: WCSessionDelegate {
    nonisolated func session(_ session: WCSession, activationDidCompleteWith state: WCSessionActivationState, error: Error?) {}
    nonisolated func sessionDidBecomeInactive(_ session: WCSession) {}
    /// A different watch was put on.
    nonisolated func sessionDidDeactivate(_ session: WCSession) { session.activate() }

    nonisolated func session(_ session: WCSession, didReceiveMessage message: [String: Any], replyHandler: @escaping ([String: Any]) -> Void) {
        Task { @MainActor in
            Glasses.shared.start() // does nothing when the app is already open
            replyHandler(await WatchLink.shared.answer(message))
        }
    }
}
