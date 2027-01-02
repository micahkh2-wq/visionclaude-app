import AVFoundation
import UIKit

/// The phone itself: battery and so on to look at, and the few settings iOS lets an app change. Focus, Wi-Fi and the volume
/// buttons are not among them.
extension Hands {
    func addSettings() {
        addLook("phone", words: "battery|charg(?:e|ed|ing)|storage|low power|brightness|phone'?s? volume") { _, _ in .text(await Self.state()) }
        addLook("clipboard") { [screen] _, _ in
            try screen.needs("what you copied", unless: false)
            return .text(UIPasteboard.general.string.map { String($0.prefix(4000)) } ?? "No text is copied.")
        }
        add("copy") { [screen] input in
            let text = input["text"] as? String ?? ""
            try await screen.run("Tap to copy it: \(text.prefix(60))") { UIPasteboard.general.string = text }
        }
        add("brightness") { [screen] input in
            let level = min(1, max(0, (input["percent"] as? Double ?? 50) / 100))
            try await screen.run("Tap to set the brightness.") { UIScreen.main.brightness = level }
        }
        add("light") { [screen] input in
            let on = input["on"] as? Bool ?? true
            try await screen.run("Tap to turn the flashlight \(on ? "on" : "off").") {
                guard let lamp = AVCaptureDevice.default(for: .video), lamp.hasTorch else { throw CloudError(message: "I can't reach the flashlight.") }
                try lamp.lockForConfiguration()
                lamp.torchMode = on ? .on : .off
                lamp.unlockForConfiguration()
            }
        }
        // Something to have at hand later: an address, a list, a number.
        add("note") { input in await Self.note(title: input["title"] as? String ?? "Claire", input["text"] as? String ?? "") }
        add("voice") { [weak self] input in self?.changeVoice?(input["speed"] as? Double, input["volume"] as? Double) }
    }

    static func state() async -> String {
        let device = UIDevice.current
        device.isBatteryMonitoringEnabled = true
        var parts: [String] = []
        if device.batteryLevel >= 0 { parts.append("battery \(Int((device.batteryLevel * 100).rounded())) percent" + ([.charging, .full].contains(device.batteryState) ? ", charging" : ", not charging")) }
        parts.append("low power mode \(ProcessInfo.processInfo.isLowPowerModeEnabled ? "on" : "off")")
        parts.append("volume \(Int(AVAudioSession.sharedInstance().outputVolume * 100)) percent")
        parts.append("brightness \(Int(UIScreen.main.brightness * 100)) percent")
        parts.append(UIApplication.shared.isProtectedDataAvailable ? "unlocked" : "locked")
        if let free = try? URL.homeDirectory.resourceValues(forKeys: [.volumeAvailableCapacityForImportantUsageKey]).volumeAvailableCapacityForImportantUsage { parts.append("\(free / 1_000_000_000) GB free") }
        parts.append("iOS \(device.systemVersion)")
        return parts.joined(separator: "; ")
    }
}
