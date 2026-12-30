import Foundation
import WatchConnectivity

/// What the iPhone app says about itself.
struct PhoneStatus: Equatable {
    var handsFree = false
    var listening = false
    var glassesSpeak = true
    var glasses: String?
    var cameraReady = false

    init(_ m: [String: Any] = [:]) {
        handsFree = m["handsFree"] as? Bool ?? false
        listening = m["listening"] as? Bool ?? false
        glassesSpeak = m["glassesSpeak"] as? Bool ?? true
        glasses = m["glasses"] as? String
        cameraReady = m["cameraReady"] as? Bool ?? false
    }
}

/// Asks the iPhone app for things only it can do: the key, glasses pictures and its own switches.
/// A message starts the iPhone app in the background when it isn't open.
final class PhoneLink: NSObject, WCSessionDelegate {
    static let shared = PhoneLink()

    func start() {
        guard WCSession.isSupported(), WCSession.default.delegate == nil else { return }
        WCSession.default.delegate = self
        WCSession.default.activate()
    }

    func send(_ message: [String: Any]) async throws -> [String: Any] {
        for _ in 0..<15 where WCSession.default.activationState != .activated || !WCSession.default.isReachable {
            try await Task.sleep(for: .milliseconds(200))
        }
        guard WCSession.default.activationState == .activated, WCSession.default.isReachable else {
            throw CloudError(message: "I can't reach your iPhone. Keep it nearby and try again.")
        }
        let out: [String: Any] = try await withCheckedThrowingContinuation { done in
            WCSession.default.sendMessage(message, replyHandler: { done.resume(returning: $0) }, errorHandler: { _ in
                done.resume(throwing: CloudError(message: "Your iPhone didn't answer. Open VisionClaude on it and try again."))
            })
        }
        if let problem = out["problem"] as? String { throw CloudError(message: problem) }
        return out
    }

    func session(_ session: WCSession, activationDidCompleteWith state: WCSessionActivationState, error: Error?) {}
}
