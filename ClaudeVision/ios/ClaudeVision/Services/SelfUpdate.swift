import Foundation

/// SideStore keeps this app up to date by itself: once a minute it asks the cloud for a newer version and installs it.
/// That needs our own SideStore, from the repository sidestore-autoinstall, and to be allowed there once.
enum SelfUpdate {
    /// Opens SideStore, which asks whether it may. The token in it is good for one thing: getting new versions.
    static func link(cloud: Cloud = .shared, bundleID: String = Bundle.main.bundleIdentifier ?? "") async throws -> URL {
        guard let token = try await cloud.post("glasses-updates", ["action": "token"])["token"] as? String else {
            throw CloudError(message: "The cloud sent an answer this app doesn't understand.")
        }
        var parts = URLComponents(string: "sidestore://autoupdate")!
        parts.queryItems = [
            URLQueryItem(name: "app", value: bundleID),
            URLQueryItem(name: "feed", value: cloud.address("glasses-updates").absoluteString),
            URLQueryItem(name: "token", value: token),
        ]
        return parts.url!
    }
}

/// What SideStore and this app tell each other around an update. The words are Darwin notifications, which work between
/// any two apps: SideStore's `AppSignals.swift` explains them.
@MainActor
final class UpdateSignals {
    static let shared = UpdateSignals()
    static let words = ["ping", "prepare", "cancel"]

    private var answer: ((String) -> String?)?
    private var prefix = ""

    /// `answer` gets SideStore's word and gives this app's.
    func start(bundleID: String = Bundle.main.bundleIdentifier ?? "", answer: @escaping (String) -> String?) {
        self.answer = answer
        let prefix = "\(bundleID).update."
        guard prefix != self.prefix else { return }
        self.prefix = prefix
        CFNotificationCenterRemoveEveryObserver(CFNotificationCenterGetDarwinNotifyCenter(), Unmanaged.passUnretained(self).toOpaque())
        for word in Self.words {
            CFNotificationCenterAddObserver(CFNotificationCenterGetDarwinNotifyCenter(), Unmanaged.passUnretained(self).toOpaque(), { _, _, name, _, _ in
                guard let word = (name?.rawValue as String?)?.components(separatedBy: ".").last else { return }
                Task { @MainActor in UpdateSignals.shared.heard(word) }
            }, (prefix + word) as CFString, nil, .deliverImmediately)
        }
    }

    private func heard(_ word: String) {
        guard let reply = answer?(word) else { return }
        CFNotificationCenterPostNotification(CFNotificationCenterGetDarwinNotifyCenter(), CFNotificationName((prefix + reply) as CFString), nil, nil, true)
    }
}
