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
    private let open: (URLRequest) async throws -> (Lines, URLResponse)
    private let base = URL(string: "https://your-project.supabase.co/functions/v1/")!

    /// An answer line by line, as it arrives.
    typealias Lines = AsyncThrowingStream<Data, Error>

    init(keys: KeyStore, session: URLSession = .shared) {
        self.keys = keys
        load = { try await session.data(for: $0) }
        open = { request in
            let (bytes, response) = try await session.bytes(for: request)
            return (Self.lines(bytes), response)
        }
    }

    /// Tests put their own answers here. The watch ignores URLProtocol, so there a fake session would reach the real cloud.
    init(keys: KeyStore, load: @escaping (URLRequest) async throws -> (Data, URLResponse)) {
        self.keys = keys
        self.load = load
        open = { request in
            let (data, response) = try await load(request)
            return (Lines { out in
                data.split(separator: 10).forEach { out.yield(Data($0)) }
                out.finish()
            }, response)
        }
    }

    /// Cut here and not with `bytes.lines`, which also cuts at signs that can be inside a sentence.
    private static func lines(_ bytes: URLSession.AsyncBytes) -> Lines {
        Lines { out in
            let work = Task {
                do {
                    var line = Data()
                    for try await byte in bytes {
                        if byte != 10 { line.append(byte); continue }
                        out.yield(line)
                        line.removeAll(keepingCapacity: true)
                    }
                    out.yield(line)
                    out.finish()
                } catch { out.finish(throwing: error) }
            }
            out.onTermination = { _ in work.cancel() }
        }
    }

    func address(_ function: String) -> URL { base.appendingPathComponent(function) }

    var isPaired: Bool { keys.key != nil }
    func unpair() { keys.key = nil }

    /// Swaps the 10-minute code from Docket (Settings, Phone) for a key of this phone's own.
    func pair(code: String) async throws {
        let out = try await post("docket", ["action": "pair", "code": code, "label": "Sidekick (iPhone)"], paired: false)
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
    /// `say` hears each sentence as soon as it is written. The answer then also has `rest`: what `say` has not heard.
    func answer(_ text: String, image: Data?, history: [Turn], style: String, extra: [String: Any] = [:], say: ((String) async -> Void)? = nil) async throws -> [String: Any] {
        var body = extra.merging(["action": "ask", "text": text, "style": style]) { $1 }
        if let image { body["image"] = image.base64EncodedString() }
        body["history"] = history.map { turn -> [String: Any] in
            var h: [String: Any] = ["role": turn.role.rawValue, "text": turn.text]
            if let image = turn.image { h["image"] = image.base64EncodedString() }
            return h
        }
        let out: [String: Any]
        if let say { out = try await listen(body, say) } else { out = try await post("glasses", body, timeout: 120) }
        guard let reply = out["reply"] as? String else { throw CloudError(message: "Claire sent no answer. Try again.") }
        if out["error"] != nil { throw CloudError(message: reply) }
        return out
    }

    /// Puts a picture in Docket's "From your phone" tray, next to Brain Tutor.
    func sendPicture(_ jpeg: Data) async throws {
        _ = try await post("docket-photos", ["action": "photo_put", "mime": "image/jpeg", "data": jpeg.base64EncodedString()], timeout: 90)
    }

    /// Asks for the answer in pieces: one JSON object a line, `say` for each sentence and the whole answer last. A cloud that
    /// doesn't know this sends only the last one. Never tried again by itself: the cloud finishes its work also when the
    /// connection is gone, and would do it twice.
    private func listen(_ body: [String: Any], _ say: (String) async -> Void) async throws -> [String: Any] {
        let request = try request("glasses", body.merging(["stream": true]) { $1 }, paired: true, timeout: 120) // the longest silence, not the whole answer
        let lines: Lines, response: URLResponse
        do { (lines, response) = try await open(request) } catch { throw Self.unreachable(error) }
        let status = (response as? HTTPURLResponse)?.statusCode ?? 0
        var last: [String: Any] = [:], broke = false
        do {
            for try await line in lines {
                guard let out = (try? JSONSerialization.jsonObject(with: line)) as? [String: Any] else { continue } // the first line is only spaces
                if status == 200, let words = out["say"] as? String { await say(words) } else { last = out }
            }
        } catch { broke = true }
        try Self.check(status, last)
        guard !broke, !last.isEmpty else { throw CloudError(message: "The connection broke off. I may have finished it anyway, so check before you ask again.") }
        return last
    }

    func post(_ function: String, _ body: [String: Any], paired: Bool = true, timeout: TimeInterval = 30) async throws -> [String: Any] {
        let request = try request(function, body, paired: paired, timeout: timeout)
        let data: Data, response: URLResponse
        do { (data, response) = try await load(request) } catch { throw Self.unreachable(error) }
        let out = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] ?? [:]
        try Self.check((response as? HTTPURLResponse)?.statusCode ?? 0, out)
        return out
    }

    private func request(_ function: String, _ body: [String: Any], paired: Bool, timeout: TimeInterval) throws -> URLRequest {
        var request = URLRequest(url: address(function), timeoutInterval: timeout)
        request.httpMethod = "POST"
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.setValue("us-east-2", forHTTPHeaderField: "x-region") // run next to the database: an answer needs it many times
        if paired {
            guard let key = keys.key else { throw CloudError(message: "Pair this phone with Docket first, in Settings.", status: 401) }
            request.setValue(key, forHTTPHeaderField: "x-docket-key")
        }
        request.httpBody = try JSONSerialization.data(withJSONObject: body)
        return request
    }

    private static func unreachable(_ error: Error) -> CloudError {
        CloudError(message: (error as? URLError)?.code == .timedOut ? "That took too long. Try again." : "I can't reach the internet right now.")
    }

    private static func check(_ status: Int, _ out: [String: Any]) throws {
        guard status != 200 else { return }
        if status == 401 { throw CloudError(message: "This phone isn't paired with Docket any more. Pair it again in Settings.", status: 401) }
        throw CloudError(message: out["error"] as? String ?? "The cloud had a problem (\(status)). Try again.", status: status)
    }
}
