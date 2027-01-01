import Foundation

/// Claire's page: her yeses, jobs, talks, abilities and permissions. The page itself comes from the cloud and is kept on the
/// phone, so it can get better without a new version of this app. It has no internet of its own and never sees the phone's
/// key: what it wants goes through here, and only what is on this list.
@MainActor
final class ClairePage {
    static let allowed: Set<String> = ["list", "add", "answer", "cancel", "laptop", "view", "change", "talks", "talk"]

    private let cloud: Cloud
    private let file: URL
    /// Asks him outside the page, so that nothing in the page can say yes for him.
    var confirm: (_ title: String, _ detail: String) async -> Bool = { _, _ in false }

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
        guard let body = body as? [String: Any], let action = body["action"] as? String, Self.allowed.contains(action) else { return ["error": "This version of the app can't do that. Install the newest one."] }
        if action == "change", body["what"] as? String == "permit", body["level"] as? String == "go" {
            let name = (body["name"] as? String ?? "").prefix(60)
            guard await confirm("Let Claire do this without asking you?", "\(name). If a web page or an email fools her, nothing stops it first. You can change this back at any time.") else { return ["kept": true] }
        }
        do { return try await cloud.post("claire", body) } catch { return ["error": error.localizedDescription] }
    }
}
