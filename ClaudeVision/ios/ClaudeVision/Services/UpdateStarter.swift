import UIKit
import UserNotifications

/// Starts the owner's shortcut "Update VisionClaude" (its name on the phone, from before this app was called Sidekick), which has SideStore install the newest version. iOS lets an app open
/// Shortcuts only while it is on screen. Otherwise this leaves a notification, and the update starts when he comes back.
@MainActor
final class UpdateStarter {
    static let link = URL(string: "shortcuts://run-shortcut?name=Update%20VisionClaude")!
    private static let waitingKey = "updateWaiting"

    private let installed: Int
    private let store: UserDefaults
    let isOnScreen: @MainActor () -> Bool
    private let open: @MainActor (URL) async -> Bool
    private let remind: @MainActor () async -> Void

    init(installed: Int = Updates().installed, store: UserDefaults = .standard,
         isOnScreen: @escaping @MainActor () -> Bool = { UIApplication.shared.applicationState == .active },
         open: @escaping @MainActor (URL) async -> Bool = { await UIApplication.shared.open($0) },
         remind: @escaping @MainActor () async -> Void = UpdateStarter.notify) {
        self.installed = installed
        self.store = store
        self.isOnScreen = isOnScreen
        self.open = open
        self.remind = remind
    }

    /// The build he asked for, as long as it isn't on this phone. Kept on disk, in case iOS closes the app meanwhile.
    var isWaiting: Bool { store.integer(forKey: Self.waitingKey) > installed }

    /// Waiting, and nothing stops it from starting now.
    var isReady: Bool { isWaiting && isOnScreen() }

    func want(_ build: Int) async {
        store.set(build, forKey: Self.waitingKey)
        if isWaiting, !isOnScreen() { await remind() }
    }

    /// Does nothing unless an update is waiting and the app is on screen. Tries once, so a failed update can't keep starting.
    func startIfWaiting() async throws {
        guard isReady else { return }
        store.removeObject(forKey: Self.waitingKey)
        guard await open(Self.link) else {
            throw CloudError(message: "Shortcuts didn't open. Say \u{201C}Hey Siri, Update VisionClaude\u{201D} instead.")
        }
    }

    static func notify() async {
        let content = UNMutableNotificationContent()
        content.title = "Update Sidekick"
        content.body = "Tap to install the new version."
        content.sound = .default
        // Always the same name, so that asking twice doesn't leave two.
        try? await UNUserNotificationCenter.current().add(UNNotificationRequest(identifier: "update", content: content, trigger: nil))
    }
}
