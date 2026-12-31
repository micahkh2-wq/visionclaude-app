import SwiftUI
import UserNotifications

@main
struct ClaudeVisionApp: App {
    // Tests run inside the app and set up their own pretend glasses, so the real screen stays out of the way.
    private let isTesting = ProcessInfo.processInfo.environment["XCTestConfigurationFilePath"] != nil

    init() {
        Glasses.configure()
        // Here and not in a screen: a message from the watch starts the app without showing one.
        if !isTesting {
            UNUserNotificationCenter.current().delegate = PhoneTexts.shared
            WatchLink.shared.start()
            Task.detached(priority: .utility) { try? EngineFiles().keep() }
        }
    }

    var body: some Scene {
        WindowGroup {
            if isTesting {
                Text("Testing")
            } else {
                ContentView()
                    .preferredColorScheme(.dark)
                    .onOpenURL { url in Task { _ = await Glasses.shared.handle(url: url) } }
            }
        }
    }
}
