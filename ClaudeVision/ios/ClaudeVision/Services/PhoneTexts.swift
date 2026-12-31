import AppIntents
import Contacts
import UIKit
import UserNotifications

/// Someone in his contacts.
struct Person: Equatable {
    struct Number: Equatable {
        var label = ""
        let value: String
    }

    let name: String
    var nickname = ""
    var numbers: [Number]

    /// The one to text: a mobile number if there is one.
    var number: String? { (numbers.first { $0.label.localizedCaseInsensitiveContains("mobile") || $0.label.localizedCaseInsensitiveContains("iphone") } ?? numbers.first)?.value }

    private static func words(_ text: String) -> [String] {
        text.folding(options: [.caseInsensitive, .diacriticInsensitive], locale: nil).split { !$0.isLetter && !$0.isNumber }.map(String.init)
    }

    private static let parents = [["mom", "mum", "mommy", "mother", "mama"], ["dad", "daddy", "father", "papa"]]

    /// Who he means. Never guesses between two people.
    static func find(_ name: String, in people: [Person]) throws -> Person {
        if name.filter(\.isNumber).count >= 7 { return Person(name: name, numbers: [.init(value: name.filter { $0.isNumber || $0 == "+" })]) }
        let wanted = words(name)
        guard !wanted.isEmpty else { throw CloudError(message: "I didn't get who the text is for.") }
        var tries: [(Person) -> Bool] = [
            { words($0.name) == wanted || words($0.nickname) == wanted },
            { words($0.name).first.map { [$0] } == wanted },
            { Set(wanted).isSubset(of: words($0.name) + words($0.nickname)) },
        ]
        if wanted.count == 1, let same = parents.first(where: { $0.contains(wanted[0]) }) {
            tries.append { person in same.contains { words(person.name) == [$0] || words(person.nickname) == [$0] } }
        }
        for fits in tries {
            let found = people.filter(fits), reachable = found.filter { $0.number != nil }
            if reachable.count == 1 { return reachable[0] }
            if reachable.count > 1 {
                let names = Array(Set(reachable.map(\.name))).sorted()
                guard names.count > 1 else { throw CloudError(message: "\(names[0]) is in your contacts more than once. Say the number instead.") }
                throw CloudError(message: "I found \(names.prefix(3).joined(separator: " and ")). Which one? Say the full name.")
            }
            if let one = found.first { throw CloudError(message: "There's no phone number for \(one.name) in your contacts.") }
        }
        throw CloudError(message: "I can't find \(name) in your contacts.")
    }
}

/// Sends a text from his own number. iOS lets no app do that by itself, but a shortcut may. So this puts the text ready and
/// posts a silent notification, which starts his shortcut "Do it" (iOS 27: "When I receive a notification from VisionClaude").
/// The shortcut takes the text from here, sends it with Messages, and reports back. The notification says nothing about it,
/// and a shortcut that runs without a text waiting gets none.
@MainActor
final class PhoneTexts: NSObject, UNUserNotificationCenterDelegate {
    static let shared = PhoneTexts()

    struct Job: Equatable {
        let number: String
        let message: String
    }

    static let nothing = "none"
    private static let readyKey = "textsReady"
    nonisolated private static let category = "do-it"

    private enum Step: Equatable { case none, waiting(Job), taken, sent }
    private var step = Step.none
    private let store: UserDefaults
    private let people: () async throws -> [Person]
    private let knock: @MainActor () async throws -> Void
    private let patience: Duration

    init(store: UserDefaults = .standard, patience: Duration = .seconds(20),
         people: @escaping () async throws -> [Person] = PhoneTexts.contacts, knock: @escaping @MainActor () async throws -> Void = PhoneTexts.notify) {
        self.store = store
        self.patience = patience
        self.people = people
        self.knock = knock
    }

    /// Set once a test text went out. Until then Claire says that texts still have to be set up.
    var isReady: Bool { store.bool(forKey: Self.readyKey) }

    /// Gives when Messages has sent it. A text is never tried twice: it might arrive twice.
    func send(to name: String, _ message: String) async throws {
        guard step == .none else { throw CloudError(message: "The last text is still on its way. Try again in a moment.") }
        let number = name.filter(\.isNumber).count >= 7
        let person = try Person.find(name, in: number ? [] : try await people())
        guard step == .none, let to = person.number else { throw CloudError(message: "The text didn't go out. Try again.") }
        step = .waiting(Job(number: to, message: message))
        defer { step = .none }
        try await knock()
        let end = ContinuousClock.now + patience
        while step != .sent, ContinuousClock.now < end { try? await Task.sleep(for: .milliseconds(100)) }
        switch step {
        case .sent: store.set(true, forKey: Self.readyKey)
        case .taken: throw CloudError(message: "I can't tell if the text to \(person.name) went out. Your iPhone may be asking if it may send it, so unlock it and look before you try again.")
        default: throw CloudError(message: "The text to \(person.name) didn't go out, because the shortcut Do it didn't start. The steps are in VisionClaude's settings, under Texts.")
        }
    }

    /// For the shortcut. Each text is given once.
    func take() -> Job? {
        guard case .waiting(let job) = step else { return nil }
        step = .taken
        return job
    }

    func sent() { if step == .taken { step = .sent } }

    /// Asks for what texts need, while he is looking at the phone.
    func prepare() async throws {
        guard try await CNContactStore().requestAccess(for: .contacts) else { throw CloudError(message: "Allow contacts for VisionClaude in iPhone Settings, so that a name is enough.") }
        guard try await UNUserNotificationCenter.current().requestAuthorization(options: [.alert, .sound]) else { throw CloudError(message: "Allow notifications for VisionClaude in iPhone Settings. One of them starts the shortcut.") }
    }

    // MARK: - The phone itself

    nonisolated static func contacts() async throws -> [Person] {
        let store = CNContactStore()
        guard try await store.requestAccess(for: .contacts) else { throw CloudError(message: "I may not look in your contacts. Allow it for VisionClaude in iPhone Settings.") }
        let request = CNContactFetchRequest(keysToFetch: [CNContactGivenNameKey, CNContactFamilyNameKey, CNContactNicknameKey, CNContactOrganizationNameKey, CNContactPhoneNumbersKey] as [CNKeyDescriptor])
        var people: [Person] = []
        try store.enumerateContacts(with: request) { contact, _ in
            let name = [contact.givenName, contact.familyName].filter { !$0.isEmpty }.joined(separator: " ")
            people.append(Person(name: name.isEmpty ? contact.organizationName : name, nickname: contact.nickname,
                                 numbers: contact.phoneNumbers.map { .init(label: $0.label ?? "", value: $0.value.stringValue) }))
        }
        return people
    }

    nonisolated static func notify() async throws {
        let center = UNUserNotificationCenter.current()
        guard await center.notificationSettings().authorizationStatus == .authorized else { throw CloudError(message: "The text didn't go out. Allow notifications for VisionClaude in iPhone Settings first.") }
        center.removeDeliveredNotifications(withIdentifiers: [category])
        let content = UNMutableNotificationContent()
        content.title = "Do it"
        content.body = "Claire has something for the shortcut."
        content.categoryIdentifier = category
        content.interruptionLevel = .passive
        try await center.add(UNNotificationRequest(identifier: category, content: content, trigger: nil))
    }

    /// With the app on screen, iOS would otherwise swallow the notification, and the shortcut would never start.
    nonisolated func userNotificationCenter(_ center: UNUserNotificationCenter, willPresent notification: UNNotification) async -> UNNotificationPresentationOptions {
        notification.request.content.categoryIdentifier == Self.category ? [.list] : []
    }
}

// MARK: - For the shortcut "Do it"

struct TextToSend: TransientAppEntity {
    static var typeDisplayRepresentation = TypeDisplayRepresentation(name: "Text to Send")

    @Property(title: "Number") var number: String
    @Property(title: "Message") var message: String

    var displayRepresentation: DisplayRepresentation { DisplayRepresentation(title: "\(number)") }

    init() {
        number = PhoneTexts.nothing
        message = ""
    }
}

/// Never fails: after a shortcut that failed, iOS may not start any for a while.
struct GetTextToSend: AppIntent {
    static var title: LocalizedStringResource = "Get Text to Send"
    static var description = IntentDescription("Gives the text you just asked Claire to send, once. Without one, its number is \"none\".")
    static var openAppWhenRun = false

    func perform() async throws -> some IntentResult & ReturnsValue<TextToSend> {
        var text = TextToSend()
        if let job = await PhoneTexts.shared.take() {
            text.number = job.number
            text.message = job.message
        }
        return .result(value: text)
    }
}

struct TextWasSent: AppIntent {
    static var title: LocalizedStringResource = "Text Was Sent"
    static var description = IntentDescription("Tells VisionClaude that Messages has sent the text.")
    static var openAppWhenRun = false

    func perform() async throws -> some IntentResult {
        await PhoneTexts.shared.sent()
        return .result()
    }
}
