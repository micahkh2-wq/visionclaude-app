import Foundation

/// The microphone stays on while Claire speaks, so that the owner can cut in. This tells his words from hers.
///
/// "Hey Claude", "stop" and the like always work, unless she is saying that word herself. Just talking over her works only
/// where the phone has found out that she doesn't hear herself: see `EchoCheck`.
struct TalkOver {
    /// What she has said lately, including the piece being said now.
    var hers = ""

    private static let stop = try! NSRegularExpression(
        pattern: #"^(?:(?:ok|okay|no|hey|claude|claire|please|just) )*(?:stop|wait|hold on|hang on|quiet|be quiet|shh+|hush|never ?mind|cancel|enough|that's enough|pause|one second)\b"#)

    private static func words(_ text: String) -> [(said: Substring, plain: String)] {
        text.replacingOccurrences(of: "\u{2019}", with: "'").split(whereSeparator: \.isWhitespace).compactMap { word in
            let plain = word.lowercased().filter { $0.isLetter || $0.isNumber || $0 == "'" }
            return plain.isEmpty ? nil : (word, plain)
        }
    }

    /// What was heard without her own words: three or more in a row that she said, or all of it if it is shorter.
    func without(_ heard: String) -> String {
        let all = Self.words(heard), her = Self.words(hers).map(\.plain)
        var kept: [Substring] = [], i = 0
        while i < all.count {
            var run = 0
            for j in her.indices where her[j] == all[i].plain {
                var n = 1
                while i + n < all.count, j + n < her.count, all[i + n].plain == her[j + n] { n += 1 }
                run = max(run, n)
            }
            if run >= min(3, all.count) { i += run } else {
                kept.append(all[i].said)
                i += 1
            }
        }
        return kept.joined(separator: " ")
    }

    /// True when some of it was her.
    func hearsHer(_ heard: String) -> Bool { Self.words(heard).count >= 3 && without(heard) != Self.words(heard).map(\.said).joined(separator: " ") }

    /// Words that nobody but him can have said just now.
    func strange(_ heard: String) -> Int {
        let her = Set(Self.words(hers).map(\.plain))
        return Self.words(without(heard)).filter { !her.contains($0.plain) }.count
    }

    /// What he said, if he is cutting in. "" after only "Hey Claude". `freely`: any three words of his will do.
    func cutIn(_ heard: String, freely: Bool) -> String? {
        if VoiceCommands.afterWake(hers) == nil, let rest = VoiceCommands.afterWake(heard) { return rest }
        let his = without(heard), plain = Self.words(his).map(\.plain).joined(separator: " ")
        if let match = Self.stop.firstMatch(in: plain, range: NSRange(plain.startIndex..., in: plain)), let range = Range(match.range, in: plain) {
            let word = plain[range].split(separator: " ").last.map(String.init) ?? ""
            if !Self.words(hers).contains(where: { $0.plain == word }) { return his }
        }
        return freely && strange(heard) >= 3 ? his : nil
    }
}

/// Counts, for each microphone, how often it picked up Claire's own voice while she spoke. Glasses used for calls should
/// filter that out by themselves, but nobody has measured it for these. So talking over her starts to work once a headset has
/// shown that it does: after 20 sentences with next to none of her words in it.
struct EchoCheck {
    var store = UserDefaults.standard
    private static let key = "herOwnVoice"

    private func counts(_ microphone: String) -> [Int] {
        let all = store.dictionary(forKey: Self.key) as? [String: [Int]] ?? [:]
        return all[microphone].flatMap { $0.count == 2 ? $0 : nil } ?? [0, 0]
    }

    func add(_ microphone: String, heardHer: Bool) {
        var all = store.dictionary(forKey: Self.key) as? [String: [Int]] ?? [:], now = counts(microphone)
        if now[0] >= 200 { now = now.map { $0 / 2 } } // what it was like lately counts
        all[microphone] = [now[0] + 1, now[1] + (heardHer ? 1 : 0)]
        store.set(all, forKey: Self.key)
    }

    func isClean(_ microphone: String) -> Bool {
        let now = counts(microphone)
        return now[0] >= 20 && now[1] * 20 <= now[0]
    }

    /// For Settings.
    func words(_ microphone: String) -> String {
        let now = counts(microphone)
        if now[0] < 20 { return "Say \u{201C}stop\u{201D} or \u{201C}Hey Claude\u{201D} to cut in. Checking if this microphone hears her: \(now[0]) of 20 sentences." }
        return isClean(microphone) ? "Just start talking to cut in. This microphone heard her in \(now[1]) of \(now[0]) sentences."
            : "Say \u{201C}stop\u{201D} or \u{201C}Hey Claude\u{201D} to cut in. This microphone hears her own voice (\(now[1]) of \(now[0]) sentences), so just talking doesn't work with it."
    }
}
