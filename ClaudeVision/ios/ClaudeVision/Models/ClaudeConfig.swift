import Foundation

struct ClaudeConfig: Codable {
    var speechPauseThreshold: TimeInterval = 1
    var handsFree = true
    /// Set from the Apple Watch: replies are shown but not said aloud.
    var muted: Bool?
    var voice = Voice.included[0].id
    /// "Talk slower", "a bit louder": 1 is how the voice was made.
    var speed = 1.0
    var volume = 1.0

    init() {}

    private enum CodingKeys: String, CodingKey { case speechPauseThreshold = "pause", handsFree, muted, voice, speed, volume }
    private enum OldKeys: String, CodingKey { case speechPauseThreshold }

    // Settings saved by an older version may lack some of these. Keep the rest.
    init(from decoder: Decoder) throws {
        let saved = try decoder.container(keyedBy: CodingKeys.self)
        speechPauseThreshold = try saved.decodeIfPresent(TimeInterval.self, forKey: .speechPauseThreshold) ?? speechPauseThreshold
        // Older versions waited 1.5 seconds unless he changed it, and saved that too. Keep only what he chose.
        if !saved.contains(.speechPauseThreshold),
           let old = try decoder.container(keyedBy: OldKeys.self).decodeIfPresent(TimeInterval.self, forKey: .speechPauseThreshold), old != 1.5 {
            speechPauseThreshold = old
        }
        handsFree = try saved.decodeIfPresent(Bool.self, forKey: .handsFree) ?? handsFree
        voice = try saved.decodeIfPresent(String.self, forKey: .voice) ?? voice
        speed = try saved.decodeIfPresent(Double.self, forKey: .speed) ?? speed
        volume = try saved.decodeIfPresent(Double.self, forKey: .volume) ?? volume
        muted = try saved.decodeIfPresent(Bool.self, forKey: .muted)
    }

    // MARK: - Persistence

    private static let storageKey = "ClaudeConfig"

    func save() {
        if let data = try? JSONEncoder().encode(self) {
            UserDefaults.standard.set(data, forKey: Self.storageKey)
        }
    }

    static func load() -> ClaudeConfig {
        guard let data = UserDefaults.standard.data(forKey: storageKey),
              let config = try? JSONDecoder().decode(ClaudeConfig.self, from: data) else {
            return ClaudeConfig()
        }
        return config
    }
}
