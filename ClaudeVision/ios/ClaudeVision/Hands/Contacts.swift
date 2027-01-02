import Contacts

/// Numbers, addresses and birthdays from his contacts. Only the people he asks about leave the phone.
extension Hands {
    func addContacts() {
        addLook("contact") { [screen] ask, _ in
            try screen.needs("your contacts", unless: CNContactStore.authorizationStatus(for: .contacts) != .notDetermined)
            return .text(try await Self.contacts(ask))
        }
    }

    nonisolated static func contacts(_ name: String) async throws -> String {
        let store = CNContactStore()
        guard try await store.requestAccess(for: .contacts) else { throw CloudError(message: "I may not look in your contacts. Allow it for Sidekick in iPhone Settings.") }
        let keys = [CNContactGivenNameKey, CNContactFamilyNameKey, CNContactNicknameKey, CNContactOrganizationNameKey, CNContactJobTitleKey, CNContactPhoneNumbersKey,
                    CNContactEmailAddressesKey, CNContactPostalAddressesKey, CNContactBirthdayKey] as [CNKeyDescriptor]
        var found = try store.unifiedContacts(matching: CNContact.predicateForContacts(matchingName: name), keysToFetch: keys)
        // "Mom" may be saved as Mama, and a nickname is not part of Apple's search.
        if found.isEmpty, let one = try? Person.find(name, in: try await PhoneTexts.contacts()) {
            found = try store.unifiedContacts(matching: CNContact.predicateForContacts(matchingName: one.name), keysToFetch: keys)
        }
        guard !found.isEmpty else { return "Nobody called \(name) is in his contacts." }
        return found.prefix(5).map(describe).joined(separator: "\n") + (found.count > 5 ? "\nAnd \(found.count - 5) more." : "")
    }

    nonisolated static func describe(_ c: CNContact) -> String {
        func label(_ text: String?) -> String { text.map { CNLabeledValue<NSString>.localizedString(forLabel: $0) + " " } ?? "" }
        var parts = [[c.givenName, c.familyName].filter { !$0.isEmpty }.joined(separator: " ")]
        if !c.nickname.isEmpty { parts.append("called \(c.nickname)") }
        if !c.organizationName.isEmpty { parts.append([c.jobTitle, c.organizationName].filter { !$0.isEmpty }.joined(separator: ", ")) }
        parts += c.phoneNumbers.map { label($0.label) + $0.value.stringValue }
        parts += c.emailAddresses.map { label($0.label) + ($0.value as String) }
        parts += c.postalAddresses.map { label($0.label) + CNPostalAddressFormatter.string(from: $0.value, style: .mailingAddress).replacingOccurrences(of: "\n", with: ", ") }
        if let day = c.birthday, let month = day.month, let number = day.day { parts.append("birthday \(month)/\(number)" + (day.year.map { "/\($0)" } ?? "")) }
        return parts.filter { !$0.isEmpty }.joined(separator: "; ")
    }
}
