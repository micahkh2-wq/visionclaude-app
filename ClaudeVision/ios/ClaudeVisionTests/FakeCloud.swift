import Foundation
@testable import ClaudeVision

final class MemoryKeys: KeyStore { var key: String?; init(_ key: String? = "k") { self.key = key } }

/// Stands in for Supabase: records what the app sent and answers from a list.
final class FakeCloud: URLProtocol {
    struct Call { let function: String; let key: String?; let body: [String: Any] }
    enum Answer { case json(Int, [String: Any]), offline, lines([[String: Any]], breaks: Bool = false) }

    private static let lock = NSLock()
    private static var _calls: [Call] = []
    private static var answers: [String: [Answer]] = [:]

    static var calls: [Call] { lock.withLock { _calls } }
    static func reset() { lock.withLock { _calls = []; answers = [:] } }
    /// The last answer for a function repeats.
    static func answer(_ function: String, _ list: Answer...) { lock.withLock { answers[function] = list } }

    static func make(keys: KeyStore = MemoryKeys()) -> Cloud {
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [FakeCloud.self]
        return Cloud(keys: keys, session: URLSession(configuration: config))
    }

    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func stopLoading() {}

    override func startLoading() {
        let function = request.url!.lastPathComponent
        var data = request.httpBody ?? Data()
        if let stream = request.httpBodyStream {
            stream.open()
            var chunk = [UInt8](repeating: 0, count: 65536)
            while case let n = stream.read(&chunk, maxLength: chunk.count), n > 0 { data.append(contentsOf: chunk[0..<n]) }
            stream.close()
        }
        let body = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] ?? [:]
        let answer: Answer = Self.lock.withLock {
            Self._calls.append(Call(function: function, key: request.value(forHTTPHeaderField: "x-docket-key"), body: body))
            guard var list = Self.answers[function], let first = list.first else { return .json(500, [:]) }
            if list.count > 1 { list.removeFirst(); Self.answers[function] = list }
            return first
        }
        switch answer {
        case .offline: client?.urlProtocol(self, didFailWithError: URLError(.notConnectedToInternet))
        case .lines(let lines, let breaks): // like the cloud: spaces first, then one JSON object at a time
            client?.urlProtocol(self, didReceive: HTTPURLResponse(url: request.url!, statusCode: 200, httpVersion: nil, headerFields: nil)!, cacheStoragePolicy: .notAllowed)
            client?.urlProtocol(self, didLoad: Data((String(repeating: " ", count: 1024) + "\n").utf8))
            DispatchQueue.global().async { [self] in
                for line in lines {
                    Thread.sleep(forTimeInterval: 0.1)
                    let data = try! JSONSerialization.data(withJSONObject: line) + Data("\n".utf8), half = data.count / 2
                    client?.urlProtocol(self, didLoad: data.prefix(half)) // the network cuts where it likes
                    client?.urlProtocol(self, didLoad: data.suffix(from: half))
                }
                if breaks { Thread.sleep(forTimeInterval: 0.3) }
                if breaks { client?.urlProtocol(self, didFailWithError: URLError(.networkConnectionLost)) } else { client?.urlProtocolDidFinishLoading(self) }
            }
        case .json(let status, let out):
            client?.urlProtocol(self, didReceive: HTTPURLResponse(url: request.url!, statusCode: status, httpVersion: nil, headerFields: nil)!, cacheStoragePolicy: .notAllowed)
            client?.urlProtocol(self, didLoad: try! JSONSerialization.data(withJSONObject: out))
            client?.urlProtocolDidFinishLoading(self)
        }
    }
}
