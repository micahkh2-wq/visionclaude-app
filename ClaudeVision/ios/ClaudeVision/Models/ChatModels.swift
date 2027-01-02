import Foundation

struct TranscriptMessage: Identifiable {
    enum Role { case user, assistant }

    let id = UUID()
    let role: Role
    var text: String
    let timestamp = Date()
}
