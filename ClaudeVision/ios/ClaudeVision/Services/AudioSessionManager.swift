import Foundation
import AVFoundation

class AudioSessionManager {
    static let shared = AudioSessionManager()

    private init() {
        setupNotifications()
    }

    /// Configure for voice chat with Bluetooth mic support (Meta Ray-Ban glasses)
    /// `besideMusic`: music goes on, in full quality. The glasses can't do that and be a microphone, so the iPhone listens.
    func configureForVoiceChat(besideMusic: Bool = false) throws {
        let session = AVAudioSession.sharedInstance()
        if besideMusic {
            try session.setCategory(.playAndRecord, mode: .default, options: [.defaultToSpeaker, .allowBluetoothA2DP, .mixWithOthers])
            try? session.setPreferredInput(nil)
            try? session.setAllowHapticsAndSystemSoundsDuringRecording(true)
            return try session.setActive(true)
        }

        // .allowBluetooth = HFP (Hands-Free Profile) — enables Bluetooth MIC INPUT
        // .allowBluetoothA2DP = A2DP — high-quality Bluetooth OUTPUT only
        // .defaultToSpeaker = fallback to speaker when no Bluetooth connected
        // We need BOTH for glasses: mic input (HFP) + audio output (A2DP)
        try session.setCategory(
            .playAndRecord,
            mode: .voiceChat,
            options: [.defaultToSpeaker, .allowBluetoothHFP, .allowBluetoothA2DP]
        )
        // The microphone stays on in a pocket, and iOS would otherwise keep a timer's sound and buzz quiet meanwhile.
        try? session.setAllowHapticsAndSystemSoundsDuringRecording(true)
        try session.setActive(true)

        // If Ray-Ban glasses are connected via Bluetooth, prefer their mic
        routeToBluetoothMicIfAvailable()
    }

    /// For reading an answer aloud when the microphone is off.
    func configureForPlayback() {
        let session = AVAudioSession.sharedInstance()
        try? session.setCategory(.playback, mode: .spokenAudio, options: [.duckOthers])
        try? session.setActive(true)
    }

    /// Use the glasses' microphone when they are connected.
    func routeToBluetoothMicIfAvailable() {
        let session = AVAudioSession.sharedInstance()
        let inputs = session.availableInputs ?? []
        let glasses = inputs.first { $0.portType == .bluetoothHFP && $0.portName.range(of: "ray-ban|meta|oakley", options: [.regularExpression, .caseInsensitive]) != nil }
        guard let input = glasses ?? inputs.first(where: { $0.portType == .bluetoothHFP || $0.portType == .bluetoothLE }) else { return }
        if session.preferredInput?.uid != input.uid { try? session.setPreferredInput(input) }
    }

    func deactivate() {
        try? AVAudioSession.sharedInstance().setActive(false, options: .notifyOthersOnDeactivation)
    }

    private func setupNotifications() {
        NotificationCenter.default.addObserver(
            self,
            selector: #selector(handleInterruption),
            name: AVAudioSession.interruptionNotification,
            object: nil
        )

        // Monitor audio route changes (glasses connect/disconnect)
        NotificationCenter.default.addObserver(
            self,
            selector: #selector(handleRouteChange),
            name: AVAudioSession.routeChangeNotification,
            object: nil
        )
    }

    @objc private func handleRouteChange(notification: Notification) {
        guard let userInfo = notification.userInfo,
              let reasonValue = userInfo[AVAudioSessionRouteChangeReasonKey] as? UInt,
              let reason = AVAudioSession.RouteChangeReason(rawValue: reasonValue) else {
            return
        }

        if reason == .newDeviceAvailable, AVAudioSession.sharedInstance().category == .playAndRecord, AVAudioSession.sharedInstance().mode == .voiceChat {
            routeToBluetoothMicIfAvailable()
        }
    }

    @objc private func handleInterruption(notification: Notification) {
        guard let userInfo = notification.userInfo,
              let typeValue = userInfo[AVAudioSessionInterruptionTypeKey] as? UInt,
              let type = AVAudioSession.InterruptionType(rawValue: typeValue) else {
            return
        }

        switch type {
        case .began:
            NotificationCenter.default.post(name: .audioInterruptionBegan, object: nil)
        case .ended:
            NotificationCenter.default.post(name: .audioInterruptionEnded, object: nil)
        @unknown default:
            break
        }
    }
}

extension Notification.Name {
    static let audioInterruptionBegan = Notification.Name("audioInterruptionBegan")
    static let audioInterruptionEnded = Notification.Name("audioInterruptionEnded")
}
