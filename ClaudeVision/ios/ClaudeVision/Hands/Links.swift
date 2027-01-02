import UIKit

/// Opens apps, pages, directions, calls, a text that is ready to send, and his own shortcuts. iOS allows all of it only
/// with the app on the screen: see `OnScreen`. Nothing here sends by itself: for a call iOS asks him once more, and a text
/// waits in Messages for his tap.
enum Links {
    /// These open with more than just the app: a page, a place, a song. Any other app is only opened.
    static let withMore: Set<String> = ["https", "maps", "comgooglemaps", "waze", "spotify", "music", "youtube", "instagram", "calshow", "x-apple-reminderkit", "photos-redirect", "mailto", "googlegmail", "fb", "twitter", "reddit", "discord", "notion", "obsidian"]
    /// These have their own, more careful way, or install something.
    static let never: Set<String> = ["http", "tel", "telprompt", "sms", "imessage", "facetime", "facetime-audio", "shortcuts", "workflow", "itms-services", "file", "data", "javascript", "sidestore", "altstore", "claudevision"]

    static func safe(_ text: String) -> URL? {
        guard let url = URL(string: text), let scheme = url.scheme?.lowercased(), !never.contains(scheme) else { return nil }
        if withMore.contains(scheme) { return url }
        return URL(string: scheme + "://")
    }

    static func call(_ number: String, how: String) -> URL? {
        let scheme = how == "video" ? "facetime" : how == "audio" ? "facetime-audio" : "tel"
        let clean = number.contains("@") ? number : number.filter { $0.isNumber || $0 == "+" }
        return clean.isEmpty ? nil : URL(string: "\(scheme):\(clean.addingPercentEncoding(withAllowedCharacters: .urlUserAllowed) ?? clean)")
    }

    static func text(_ number: String, _ message: String) -> URL? {
        let words = message.addingPercentEncoding(withAllowedCharacters: .alphanumerics) ?? ""
        return URL(string: "sms:\(number.filter { $0.isNumber || $0 == "+" })&body=\(words)")
    }

    static func shortcut(_ name: String, _ input: String?) -> URL {
        var link = URLComponents(string: "shortcuts://run-shortcut")!
        link.queryItems = [.init(name: "name", value: name)] + (input.map { [.init(name: "input", value: "text"), .init(name: "text", value: $0)] } ?? [])
        return link.url!
    }

    @MainActor
    static func open(_ url: URL, _ name: String) async throws {
        guard await UIApplication.shared.open(url) else { throw CloudError(message: "\(name) didn't open. It may not be on your iPhone.") }
    }
}

extension Hands {
    func addLinks() {
        func person(_ name: String) async throws -> (name: String, number: String) {
            let digits = name.filter(\.isNumber).count >= 7
            let one = try Person.find(name, in: digits ? [] : try await PhoneTexts.contacts())
            guard let number = one.number else { throw CloudError(message: "There's no phone number for \(one.name) in your contacts.") }
            return (one.name, number)
        }
        add("open", late: true) { [screen] input in
            guard let url = Links.safe(input["link"] as? String ?? "") else { throw CloudError(message: "I don't open that kind of link.") }
            let name = input["name"] as? String ?? "It"
            try await screen.run("Tap to open \(name).") { try await Links.open(url, name) }
        }
        add("call", late: true) { [screen] input in
            let who = try await person(input["who"] as? String ?? "")
            guard let url = Links.call(who.number, how: input["how"] as? String ?? "phone") else { throw CloudError(message: "I can't call \(who.name).") }
            try await screen.run("Tap to call \(who.name).") { try await Links.open(url, "The call") }
        }
        add("draft", late: true) { [screen] input in
            let who = try await person(input["to"] as? String ?? "")
            guard let url = Links.text(who.number, input["text"] as? String ?? "") else { throw CloudError(message: "I can't write to \(who.name).") }
            try await screen.run("Tap to see the text to \(who.name). You send it yourself.") { try await Links.open(url, "Messages") }
        }
        add("shortcut", late: true) { [screen] input in
            let name = input["name"] as? String ?? ""
            try await screen.run("Tap to run \(name).") { try await Links.open(Links.shortcut(name, input["input"] as? String), "Shortcuts") }
        }
    }
}
