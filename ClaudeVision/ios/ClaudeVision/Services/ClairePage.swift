import Foundation

/// Claire's page: her yeses, jobs, talks, abilities and permissions. The page itself comes from the cloud and is kept on the
/// phone, so it can get better without a new version of this app. It has no internet of its own and never sees the phone's
/// key: what it wants goes through here, and only what is on this list.
@MainActor
final class ClairePage {
    static let allowed: Set<String> = ["list", "add", "answer", "cancel", "laptop", "view", "change", "talks", "talk"]
    /// What the app does itself, without the cloud: the microphone, a picture, the conversation and two screens.
    static let local: Set<String> = ["phone", "mic", "picture", "say", "reset", "fine", "settings", "texts"]
    static let tooOld = "This version of the app can't do that. Install the newest one."

    struct Question {
        let title: String
        let detail: String
        let yes: String
        let no: String
    }

    /// Her instructions as they came from the cloud last, to show what a change would do.
    private var text: String?
    private let cloud: Cloud
    private let file: URL
    /// Asks him outside the page, so that nothing in the page can say yes for him.
    var confirm: (Question) async -> Bool = { _ in false }
    var here: (_ action: String, _ text: String) -> [String: Any] = { _, _ in ["error": ClairePage.tooOld] }

    init(cloud: Cloud = .shared, file: URL = URL.applicationSupportDirectory.appending(path: "claire.json")) {
        self.cloud = cloud
        self.file = file
    }

    private struct Kept: Codable {
        let version: Int
        let html: String
    }

    private var kept: Kept? { (try? Data(contentsOf: file)).flatMap { try? JSONDecoder().decode(Kept.self, from: $0) } }

    /// The page as it was last time, to show at once.
    var saved: String? { kept?.html }

    /// A newer page, or nothing if this phone has the newest.
    func newer() async throws -> String? {
        let have = kept?.version ?? 0
        let out = try await cloud.post("claire", ["action": "page", "have": have])
        guard let version = out["version"] as? Int, version != have, let html = out["html"] as? String, !html.isEmpty else {
            if have == 0 { throw CloudError(message: "It isn't in the cloud yet. Try again later.") }
            return nil
        }
        try? FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
        try? JSONEncoder().encode(Kept(version: version, html: html)).write(to: file, options: .atomic)
        return html
    }

    /// What the page asks for. The answer goes back to it; a problem comes back as `error`, in words.
    func handle(_ body: Any) async -> [String: Any] {
        guard var body = body as? [String: Any], let action = body["action"] as? String else { return ["error": Self.tooOld] }
        body["asked"] = nil // says that he was asked outside the page, so the page can't say it
        if Self.local.contains(action) { return here(action, String((body["text"] as? String ?? "").prefix(4000))) }
        guard Self.allowed.contains(action) else { return ["error": Self.tooOld] }
        if action == "change", body["what"] as? String == "permit", body["level"] as? String == "go" {
            let name = (body["name"] as? String ?? "").prefix(60)
            let question = Question(title: "Let Claire do this without asking you?", detail: "\(name). If a web page or an email fools her, nothing stops it first. You can change this back at any time.",
                                    yes: "Go ahead without asking", no: "Keep asking me")
            guard await confirm(question) else { return ["kept": true] }
        }
        // Every line that changes, as the page could send something else than he sees. His laptop takes more freedom for her
        // only with `asked`.
        if action == "change", body["what"] as? String == "permits", let new = body["text"] as? String {
            guard await confirm(Question(title: "Change Claire's instructions?", detail: Self.changes(from: text, to: new), yes: "Save", no: "Cancel")) else { return ["kept": true] }
            body["asked"] = "yes"
        }
        do {
            let out = try await cloud.post("claire", body)
            if action == "view" { text = (out["permissions"] as? [String: Any])?["text"] as? String }
            return out
        } catch { return ["error": error.localizedDescription] }
    }

    /// What is new and what goes, line by line. All of it if the old text isn't known.
    static func changes(from old: String?, to new: String) -> String {
        guard let old else { return new }
        func lines(_ text: String) -> [String] { text.components(separatedBy: .newlines).map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty } }
        var added: [String] = [], gone: [String] = []
        for change in lines(new).difference(from: lines(old)) {
            switch change {
            case let .insert(_, line, _): added.append(line)
            case let .remove(_, line, _): gone.append(line)
            }
        }
        let parts = [added.isEmpty ? "" : "New:\n" + added.joined(separator: "\n"), gone.isEmpty ? "" : "Gone:\n" + gone.reversed().joined(separator: "\n")].filter { !$0.isEmpty }
        return parts.isEmpty ? "Only the spacing changes." : parts.joined(separator: "\n\n")
    }
}
