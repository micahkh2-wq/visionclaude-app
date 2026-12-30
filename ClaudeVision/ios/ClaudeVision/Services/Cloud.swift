import Foundation

/// A problem worth showing or saying as it is.
struct CloudError: LocalizedError, Equatable {
    let message: String
    var status = 0
    var errorDescription: String? { message }
    var isNotPaired: Bool { status == 401 }
}

/// Without this, Shortcuts shows "an unknown error occurred" and not the message.
extension CloudError: CustomLocalizedStringResourceConvertible {
    var localizedStringResource: LocalizedStringResource { "\(message)" }
}

struct Turn {
    enum Role: String { case user, assistant }
    let role: Role
    let text: String
    var image: Data?
}

/// Talks to the owner's Supabase project: `glasses` (Claude) and Docket's own `docket` and `docket-photos`.
/// Nothing here needs the PC to be on.
final class Cloud {
    static let shared = Cloud(keys: Keychain())

    private let keys: KeyStore
    private let load: (URLRequest) async throws -> (Data, URLResponse)
    private let base = URL(string: "https://your-project.supabase.co/functions/v1/")!

    convenience init(keys: KeyStore, session: URLSession = .shared) {
        self.init(keys: keys, load: { try await session.data(for: $0) })
    }

    /// Tests put their own answers here. The watch ignores URLProtocol, so there a fake session would reach the real cloud.
    init(keys: KeyStore, load: @escaping (URLRequest) async throws -> (Data, URLResponse)) {
        self.keys = keys
        self.load = load
    }

    func address(_ function: String) -> URL { base.appendingPathComponent(function) }

    var isPaired: Bool { keys.key != nil }
    func unpair() { keys.key = nil }

    /// Swaps the 10-minute code from Docket (Settings, Phone) for a key of this phone's own.
    func pair(code: String) async throws {
        let out = try await post("docket", ["action": "pair", "code": code, "label": "VisionClaude (glasses)"], paired: false)
        guard let key = out["key"] as? String else { throw CloudError(message: "Docket sent an answer this app doesn't understand.") }
        keys.key = key
    }

    /// True when an Anthropic key is saved.
    func hasClaudeKey() async throws -> Bool {
        try await post("glasses", ["action": "ping"])["hasKey"] as? Bool ?? false
    }

    /// Starts the cloud while he is still talking. It sleeps after a minute, and waking it takes a moment.
    /// If this fails, the request itself will say what is wrong.
    func wakeUp() { Task { _ = try? await hasClaudeKey() } }

    /// Docket's cloud checks the key with Anthropic and stores it encrypted. It is not kept on the phone.
    func saveClaudeKey(_ key: String) async throws {
        _ = try await post("docket", ["action": "setkey", "key": key])
    }

    /// The whole answer: `reply`, and for the watch perhaps a `drawing` to play or the `screen` to open.
    func answer(_ text: String, image: Data?, history: [Turn], style: String, extra: [String: Any] = [:]) async throws -> [String: Any] {
        var body = extra.merging(["action": "ask", "text": text, "style": style]) { $1 }
        if let image { body["image"] = image.base64EncodedString() }
        body["history"] = history.map { turn -> [String: Any] in
            var h: [String: Any] = ["role": turn.role.rawValue, "text": turn.text]
            if let image = turn.image { h["image"] = image.base64EncodedString() }
            return h
        }
        let out = try await post("glasses", body, timeout: 120)
        guard let reply = out["reply"] as? String else { throw CloudError(message: "Claude sent no answer. Try again.") }
        if out["error"] != nil { throw CloudError(message: reply) }
        return out
    }

    /// Puts a picture in Docket's "From your phone" tray, next to Brain Tutor.
    func sendPicture(_ jpeg: Data) async throws {
        _ = try await post("docket-photos", ["action": "photo_put", "mime": "image/jpeg", "data": jpeg.base64EncodedString()], timeout: 90)
    }

    func post(_ function: String, _ body: [String: Any], paired: Bool = true, timeout: TimeInterval = 30) async throws -> [String: Any] {
        var request = URLRequest(url: address(function), timeoutInterval: timeout)
        request.httpMethod = "POST"
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        if paired {
            guard let key = keys.key else { throw CloudError(message: "Pair this phone with Docket first, in Settings.", status: 401) }
            request.setValue(key, forHTTPHeaderField: "x-docket-key")
        }
        request.httpBody = try JSONSerialization.data(withJSONObject: body)

        let data: Data, response: URLResponse
        do { (data, response) = try await load(request) } catch {
            throw CloudError(message: (error as? URLError)?.code == .timedOut ? "That took too long. Try again." : "I can't reach the internet right now.")
        }
        let status = (response as? HTTPURLResponse)?.statusCode ?? 0
        let out = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] ?? [:]
        guard status == 200 else {
            if status == 401 { throw CloudError(message: "This phone isn't paired with Docket any more. Pair it again in Settings.", status: 401) }
            throw CloudError(message: out["error"] as? String ?? "The cloud had a problem (\(status)). Try again.", status: status)
        }
        return out
    }
}
