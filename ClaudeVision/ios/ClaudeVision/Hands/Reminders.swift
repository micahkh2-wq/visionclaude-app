import CoreLocation
import EventKit
import MapKit

/// Apple's Reminders. One with a place attached is watched by iOS itself, so it also comes when this app is closed.
extension Hands {
    private static let store = EKEventStore()

    func addReminders() {
        let isAllowed = { @MainActor in EKEventStore.authorizationStatus(for: .reminder) == .fullAccess }
        let open = { @MainActor [screen] in
            try screen.needs("Reminders", unless: EKEventStore.authorizationStatus(for: .reminder) != .notDetermined)
            guard try await Self.store.requestFullAccessToReminders() else { throw CloudError(message: "I may not use Reminders. Allow it for Sidekick in iPhone Settings.") }
        }
        addLook("reminders", words: "reminders?|grocer(?:y|ies)|shopping list", allowed: isAllowed) { _, _ in
            try await open()
            return .text(Self.list(await Self.undone()))
        }
        add("reminder") { input in
            try await open()
            try Self.store.save(try await Self.reminder(input), commit: true)
        }
        add("reminder_done") { input in
            try await open()
            let id = try Self.pick(input["text"] as? String ?? "", from: await Self.undone())
            guard let one = Self.store.calendarItem(withIdentifier: id) as? EKReminder else { throw CloudError(message: "That reminder is gone.") }
            one.isCompleted = true
            try Self.store.save(one, commit: true)
        }
    }

    struct Undone {
        let id: String, title: String, list: String
        var due: Date?
    }

    private static func undone() async -> [Undone] {
        await withCheckedContinuation { done in
            store.fetchReminders(matching: store.predicateForIncompleteReminders(withDueDateStarting: nil, ending: nil, calendars: nil)) { all in
                done.resume(returning: (all ?? []).map { Undone(id: $0.calendarItemIdentifier, title: $0.title ?? "", list: $0.calendar?.title ?? "", due: $0.dueDateComponents.flatMap(Calendar.current.date)) })
            }
        }
    }

    static func list(_ all: [Undone]) -> String {
        guard !all.isEmpty else { return "No open reminders." }
        return all.sorted { ($0.due ?? .distantFuture) < ($1.due ?? .distantFuture) }.prefix(60).map { one in
            "\(one.title) (\(one.list)\(one.due.map { ", due " + $0.formatted(date: .abbreviated, time: .shortened) } ?? ""))"
        }.joined(separator: "\n")
    }

    /// Never ticks off the wrong one.
    static func pick(_ text: String, from all: [Undone]) throws -> String {
        let same = all.filter { $0.title.compare(text, options: [.caseInsensitive, .diacriticInsensitive]) == .orderedSame }
        let found = same.isEmpty ? all.filter { $0.title.localizedStandardContains(text) } : same
        guard let one = found.first, !text.isEmpty else { throw CloudError(message: "I can't find a reminder called \(text).") }
        guard found.count == 1 else { throw CloudError(message: "There are \(found.count) reminders like that: \(found.prefix(3).map(\.title).joined(separator: ", ")). Which one?") }
        return one.id
    }

    private static func reminder(_ input: [String: Any]) async throws -> EKReminder {
        let new = EKReminder(eventStore: store)
        new.title = input["text"] as? String ?? "Reminder"
        let list = input["list"] as? String
        guard let calendar = store.calendars(for: .reminder).first(where: { $0.title.compare(list ?? "", options: .caseInsensitive) == .orderedSame }) ?? store.defaultCalendarForNewReminders() else {
            throw CloudError(message: "There is no list in Reminders to put it in.")
        }
        new.calendar = calendar
        if let at = (input["at"] as? String).flatMap({ try? Date($0, strategy: .iso8601) }) {
            new.dueDateComponents = Calendar.current.dateComponents([.year, .month, .day, .hour, .minute], from: at)
            new.addAlarm(EKAlarm(absoluteDate: at))
        }
        if let place = input["place"] as? String, !place.isEmpty {
            let spot = try await Places.find(place)
            let where_ = EKStructuredLocation(title: spot.name ?? place)
            where_.geoLocation = CLLocation(latitude: spot.placemark.coordinate.latitude, longitude: spot.placemark.coordinate.longitude)
            where_.radius = 150
            let alarm = EKAlarm()
            alarm.structuredLocation = where_
            alarm.proximity = input["leaving"] as? Bool == true ? .leave : .enter
            new.addAlarm(alarm)
        }
        return new
    }
}
