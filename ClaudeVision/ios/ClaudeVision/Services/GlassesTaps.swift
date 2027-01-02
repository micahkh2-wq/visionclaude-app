import MediaPlayer

/// Taps on the side of the glasses. To the phone they are a headset's buttons, which needs nothing from Meta: one tap is
/// play or pause, two are the next song, three the one before. iOS gives them to the app that made sound last, so while
/// music is on they stay with the music.
@MainActor
final class GlassesTaps {
    /// Each gives false if there was nothing to do. `quiet` is a pause, which a headset also sends when it is taken off.
    func start(one: @escaping @MainActor () -> Bool, quiet: @escaping @MainActor () -> Bool, two: @escaping @MainActor () -> Bool) {
        let center = MPRemoteCommandCenter.shared()
        func on(_ command: MPRemoteCommand, _ work: @escaping @MainActor () -> Bool) {
            command.isEnabled = true
            command.addTarget { _ in MainActor.assumeIsolated { work() } ? .success : .noActionableNowPlayingItem }
        }
        on(center.togglePlayPauseCommand, one)
        on(center.pauseCommand, quiet)
        on(center.stopCommand, quiet)
        // Not "play": a headset or a car sends that by itself when it connects.
        on(center.nextTrackCommand, two)
    }

    /// The name on the lock screen, which iOS wants from an app that gets the taps.
    func show(speaking: Bool) {
        MPNowPlayingInfoCenter.default().nowPlayingInfo = [MPMediaItemPropertyTitle: "Claire", MPNowPlayingInfoPropertyIsLiveStream: true,
                                                           MPNowPlayingInfoPropertyPlaybackRate: speaking ? 1.0 : 0.0]
    }
}
