import Foundation

/// Works out what a sentence needs before Claude sees it: a picture, or nothing special.
enum VoiceCommands {
    enum Request: Equatable {
        case cancel
        case hold // "wait": be quiet and keep listening
        case pictureToDocket
        case lastPictureToDocket
        case ask(picture: Bool, docket: Bool)
    }

    // MARK: "Hey Claude"

    // Speech recognition often writes "Claude" as another word, so the usual mix-ups count too.
    private static let wake = regex(#"\b(?:hey|hay|hi|okay|ok)[\s,]+(?:claude?|claudes?|clouds?|clod|clawe?d|claw|clyde|klaude?|quad)\b[\s,.!?:;-]*"#)

    /// What came after "Hey Claude": nil if it wasn't said, "" if nothing has followed yet.
    static func afterWake(_ text: String) -> String? {
        let all = NSRange(text.startIndex..., in: text)
        guard let match = wake.firstMatch(in: text, range: all), let range = Range(match.range, in: text) else { return nil }
        return String(text[range.upperBound...]).trimmingCharacters(in: .whitespacesAndNewlines)
    }

    // MARK: Requests

    private static let docket = #"(?:my |the )?(?:docket'?s?|dockett|dock ?it|doc ?it|pocket|brain ?tutor|tutor)(?: app)?"#
    private static let send = #"(?:send|put|add|save|upload|share)"#
    private static let into = #"(?:over )?(?:to|in|into|on)"#

    private static let cancel = regex(#"^(?:never ?mind|cancel|cancel that|stop|stop listening|stop talking|forget it|nothing|go away|quiet|be quiet|shh+|hush|enough|that'?s enough)$"#)
    private static let hold = regex(#"^(?:wait|wait a (?:second|minute|moment|sec)|hold on|hang on|one second|pause)$"#)
    private static let sendLast = regex("^\(send) (?:that|it|that one|(?:that|the last|my last) (?:picture|photo|pic|one)) \(into) \(docket)$")
    private static let sendThis = regex("^\(send) (?:this|these|this (?:picture|photo|page)|what i'?m (?:looking at|seeing)|a (?:picture|photo)(?: of .+)?) \(into) \(docket)$")
    private static let take = regex(#"^(?:take|snap|get|grab|capture) (?:me )?(?:a|an|another|one more|the) ?(?:quick |new )?(?:picture|photo|pic|photograph|snapshot)\b(?! day)(.*)$"#)
    private static let thenAsk = regex(#"\b(?:and|then) (?:please )?(?:tell|explain|solve|read|describe|translate|help|answer|check|what|how|is|are|give|show|summarize|figure|work|do)\b"#)
    private static let later = regex(#"\b(?:tomorrow|tonight|later|next|at \d|on (?:mon|tues|wednes|thurs|fri|satur|sun)day)\b"#)

    private static let thisThing = #"\b(?:this|these)\b(?! (?:week|weekend|morning|afternoon|evening|month|year|semester|quarter|summer|winter|spring|fall|time|days|coming|mon|tues|wednes|thurs|fri|satur|sun))"#
    private static let look: [NSRegularExpression] = [
        regex(#"\blook(?:ing)? at (?:this|that|these|those|it|what)\b"#),
        regex(#"\bwhat am i (?:looking at|seeing|holding)\b"#),
        regex(#"\b(?:what|can|do) (?:do |can )?you see\b"#),
        regex(#"\bin front of me\b"#),
        regex(#"\bwhat (?:does|do) (?:that|it|those) say\b"#),
        regex(#"\b(?:what|what's|who|who's|which|how|why|where)\b.*"# + thisThing),
        regex(#"\b(?:is|are|does|do|can|should) "# + thisThing),
        regex(#"\b(?:read|solve|explain|translate|describe|identify|check|fix|answer|summarize|do|with) (?:me )?"# + thisThing),
    ]

    static func parse(_ said: String) -> Request {
        let text = plain(said)
        if matches(cancel, text) { return .cancel }
        if matches(hold, text) { return .hold }
        if matches(sendLast, text) { return .lastPictureToDocket }
        if matches(sendThis, text) { return .pictureToDocket }
        if let match = take.firstMatch(in: text, range: NSRange(text.startIndex..., in: text)), let rest = Range(match.range(at: 1), in: text) {
            if matches(later, String(text[rest])) { return .ask(picture: false, docket: false) }
            return matches(thenAsk, String(text[rest])) ? .ask(picture: true, docket: true) : .pictureToDocket
        }
        return .ask(picture: look.contains { matches($0, text) }, docket: false)
    }

    // MARK: The end of a request

    /// More is always coming after these.
    private static let hanging = regex(#"\b(?:and|or|but|because|so|if|when|while|the|a|an|my|your|his|her|our|their|um+|uh+|like|than|then|also|plus|i|we|i'm|i'll)[.,…]?$"#)
    /// After these too, unless it became a question: "What is it for?"
    private static let dangling = regex(#"\b(?:to|for|of|in|on|at|from|by|with|about|as|into|that|is|are|was|it's)[,…]?$"#)

    /// How much longer or shorter than the chosen pause to wait, by how finished it sounds. The recognizer writes a period or
    /// a question mark only once it has heard a sentence end.
    static func patience(_ text: String) -> Double {
        let t = text.replacingOccurrences(of: "\u{2019}", with: "'").trimmingCharacters(in: .whitespacesAndNewlines)
        if matches(hanging, t) || matches(dangling, t) { return 1.6 }
        if let last = t.last, ".?!".contains(last) { return 0.6 }
        switch parse(t) { // a whole command needs no period
        case .cancel, .lastPictureToDocket: return 0.6
        default: return 1
        }
    }

    /// Lower case, no punctuation, none of the polite words around the request.
    private static func plain(_ text: String) -> String {
        var t = text.lowercased().replacingOccurrences(of: "\u{2019}", with: "'")
        t = t.replacingOccurrences(of: #"[^\p{L}\p{N}' ]+"#, with: " ", options: .regularExpression)
        t = t.replacingOccurrences(of: #"\s+"#, with: " ", options: .regularExpression).trimmingCharacters(in: .whitespaces)
        t = t.replacingOccurrences(of: #"^(?:(?:please|okay|ok|now|so|um|uh|claude|can you|could you|will you|would you|just|go ahead and) )+"#, with: "", options: .regularExpression)
        t = t.replacingOccurrences(of: #"(?: (?:please|now|thanks|thank you|for me|claude))+$"#, with: "", options: .regularExpression)
        return t
    }

    private static func regex(_ pattern: String) -> NSRegularExpression {
        // The patterns are fixed and covered by tests.
        try! NSRegularExpression(pattern: pattern, options: .caseInsensitive)
    }

    private static func matches(_ regex: NSRegularExpression, _ text: String) -> Bool {
        regex.firstMatch(in: text, range: NSRange(text.startIndex..., in: text)) != nil
    }
}

/// Joins what was heard. The recognizer sometimes starts its text over after a short pause; without this, the first
/// half of the sentence would be lost.
struct Heard {
    private var before = ""
    private(set) var now = ""

    var text: String { [before, now].filter { !$0.isEmpty }.joined(separator: " ") }

    mutating func take(_ new: String) {
        let startedOver = now.count >= 12 && new.count < now.count / 2
            && !now.lowercased().hasPrefix(String(new.lowercased().prefix(4)))
        if startedOver, !new.isEmpty { before = text }
        if !new.isEmpty { now = new }
    }
}
