import Foundation

/// The server plans in New York time, so days and clock times here do too.
enum NewYork {
    static let calendar: Calendar = {
        var c = Calendar(identifier: .gregorian)
        c.timeZone = TimeZone(identifier: "America/New_York")!
        c.locale = Locale(identifier: "en_US")
        return c
    }()

    /// "2027-01-06"
    static func day(_ date: Date) -> String {
        let p = calendar.dateComponents([.year, .month, .day], from: date)
        return String(format: "%04d-%02d-%02d", p.year!, p.month!, p.day!)
    }

    /// "16:15"
    static func time(_ date: Date) -> String {
        let p = calendar.dateComponents([.hour, .minute], from: date)
        return String(format: "%02d:%02d", p.hour!, p.minute!)
    }

    static func add(days: Int, to date: Date) -> Date { calendar.date(byAdding: .day, value: days, to: date)! }

    /// "Today", "Tomorrow" or "Fri, Jan 8" for a day such as "2027-01-08".
    static func name(ofDay day: String, now: Date = Date()) -> String {
        for (offset, name) in [(-1, "Yesterday"), (0, "Today"), (1, "Tomorrow")] where NewYork.day(add(days: offset, to: now)) == day { return name }
        let parts = day.split(separator: "-").compactMap { Int($0) }
        guard parts.count == 3, let date = calendar.date(from: DateComponents(year: parts[0], month: parts[1], day: parts[2], hour: 12)) else { return day }
        return text(date, "EEE, MMM d")
    }

    static func date(_ day: String, hour: Int) -> Date {
        let parts = day.split(separator: "-").compactMap { Int($0) }
        guard parts.count == 3 else { return Date() }
        return calendar.date(from: DateComponents(year: parts[0], month: parts[1], day: parts[2], hour: hour)) ?? Date()
    }

    /// "2027-01-08T09:00", as his own screens store it.
    static func date(at text: String) -> Date? {
        let parts = text.split(whereSeparator: { "-T:".contains($0) }).compactMap { Int($0) }
        guard parts.count == 5 else { return nil }
        return calendar.date(from: DateComponents(year: parts[0], month: parts[1], day: parts[2], hour: parts[3], minute: parts[4]))
    }

    /// "W" and "6", for the row of days.
    static func letterAndNumber(_ date: Date) -> (String, String) { (text(date, "EEEEE"), text(date, "d")) }

    static func short(_ date: Date) -> String { text(date, "h:mm a") }

    private static func text(_ date: Date, _ format: String) -> String {
        let f = DateFormatter()
        f.calendar = calendar
        f.timeZone = calendar.timeZone
        f.locale = calendar.locale
        f.dateFormat = format
        return f.string(from: date)
    }
}

struct DayEvent: Codable, Identifiable, Equatable {
    let id: String
    let title: String
    let start: Date
    let end: Date
    let allDay: Bool
    let kind: String
    let location: String
    let canChange: Bool
    /// Also true for shifts, practices and games: their time is set by someone else, but he can say he isn't going.
    var canCancel: Bool?

    var isRemovable: Bool { canCancel ?? canChange }
    var when: String { allDay ? "All day" : "\(NewYork.short(start)) \u{2013} \(NewYork.short(end))" }

    func isOn(_ day: String) -> Bool {
        NewYork.day(start) <= day && NewYork.day(end.addingTimeInterval(-1)) >= day
    }
}

struct DayItem: Codable, Identifiable, Equatable {
    let id: String
    let text: String
    let date: String
    let course: String
    let kind: String
    var done: Bool
    /// He added it himself, so he can change it. The rest comes from school.
    var canEdit: Bool?

    var label: String {
        let type = ["test": "Test", "due": "Due", "homework": "Homework"][kind] ?? ""
        return [course, type].filter { !$0.isEmpty }.joined(separator: " \u{00B7} ")
    }
}

struct Schedule: Codable, Equatable {
    var today: String
    var events: [DayEvent]
    var items: [DayItem]
    var screens: [OwnScreen]?
    var layout: Layout?

    static func decode(_ json: [String: Any]) throws -> Schedule {
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .custom { decoder in
            let text = try decoder.singleValueContainer().decode(String.self)
            let f = ISO8601DateFormatter()
            f.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
            guard let date = f.date(from: text) else {
                throw DecodingError.dataCorrupted(.init(codingPath: decoder.codingPath, debugDescription: "Not a date: \(text)"))
            }
            return date
        }
        do { return try decoder.decode(Schedule.self, from: JSONSerialization.data(withJSONObject: json)) } catch {
            throw CloudError(message: "The cloud sent a schedule this app doesn't understand.")
        }
    }

    /// What is on now, or comes next.
    func next(after now: Date = Date()) -> DayEvent? {
        events.filter { !$0.allDay && $0.end > now }.min { $0.start < $1.start }
    }

    /// Parts of his own screens can ask for certain things only, such as "gym".
    func events(days: Int, matching word: String?, now: Date = Date()) -> [DayEvent] {
        let last = NewYork.day(NewYork.add(days: days - 1, to: now))
        return events.filter { $0.end > now && NewYork.day($0.start) <= last && Self.fits(word, [$0.title, $0.kind]) }.sorted { $0.start < $1.start }
    }

    func items(days: Int, matching word: String?, now: Date = Date()) -> [DayItem] {
        let first = NewYork.day(now), last = NewYork.day(NewYork.add(days: days - 1, to: now))
        return items.filter { $0.date >= first && $0.date <= last && Self.fits(word, [$0.text, $0.kind, $0.course]) }
    }

    private static func fits(_ word: String?, _ texts: [String]) -> Bool {
        guard let word else { return true }
        return texts.contains { $0.localizedCaseInsensitiveContains(word) }
    }

    func events(on day: String) -> [DayEvent] { events.filter { $0.isOn(day) } }
    func due(on day: String) -> [DayItem] { items.filter { $0.date == day && !$0.done } }
}

/// The ways a button can move an event.
enum Move {
    case later(minutes: Int), tomorrow, to(Date)

    /// What `change_event` needs. The end is left out, so the event keeps its length.
    func input(for event: DayEvent) -> [String: Any] {
        let start: Date
        switch self {
        case .later(let minutes): start = event.start.addingTimeInterval(Double(minutes) * 60)
        case .tomorrow: start = NewYork.add(days: 1, to: event.start)
        case .to(let date): start = date
        }
        return ["id": event.id, "action": "change", "date": NewYork.day(start), "start": NewYork.time(start)]
    }
}

/// What the event form holds.
struct EventDraft: Equatable {
    var title = ""
    var start: Date
    var end: Date
    var allDay = false
    var place = ""

    /// A new event starts at the next full hour of the chosen day.
    init(day: String, now: Date = Date()) {
        let hour = NewYork.calendar.nextDate(after: now, matching: DateComponents(minute: 0), matchingPolicy: .nextTime) ?? now
        let time = NewYork.calendar.dateComponents([.hour], from: hour)
        start = NewYork.day(hour) == day ? hour : NewYork.date(day, hour: day > NewYork.day(now) ? max(9, time.hour ?? 9) : time.hour ?? 9)
        end = start.addingTimeInterval(3600)
    }

    init(_ event: DayEvent) {
        title = event.title
        start = event.start
        end = event.end
        allDay = event.allDay
        place = event.location
    }

    /// The length stays the same when the start moves.
    mutating func move(from old: Date) { end = end.addingTimeInterval(start.timeIntervalSince(old)) }

    private var times: [String: Any] {
        guard !allDay else { return ["date": NewYork.day(start)] }
        var out: [String: Any] = ["date": NewYork.day(start), "start": NewYork.time(start)]
        if end > start, end.timeIntervalSince(start) < 86400 { out["end"] = NewYork.time(end) }
        return out
    }

    var asNew: [String: Any] {
        var out = times.merging(["title": title.trimmingCharacters(in: .whitespaces)]) { $1 }
        if !place.isEmpty { out["location"] = place }
        return out
    }

    /// Only what is different, or nil when nothing is.
    func changes(to event: DayEvent) -> [String: Any]? {
        var out: [String: Any] = [:]
        if title != event.title, !title.isEmpty { out["title"] = title }
        if place != event.location, !place.isEmpty { out["location"] = place }
        if start != event.start || (end != event.end && !allDay) || allDay != event.allDay { out.merge(times) { $1 } }
        return out.isEmpty ? nil : out.merging(["id": event.id, "action": "change"]) { $1 }
    }
}

/// The buttons' requests. They don't use Claude, so they are quick and cost nothing.
extension Cloud {
    func schedule(from: String, to: String) async throws -> Schedule {
        try Schedule.decode(try await post("glasses", ["action": "day", "from": from, "to": to]))
    }

    func check(_ id: String, done: Bool) async throws {
        try refuse(try await post("glasses", ["action": "check", "id": id, "done": done]))
    }

    @discardableResult
    func press(_ tool: String, _ input: [String: Any]) async throws -> [String: Any] {
        try refuse(try await post("glasses", ["action": "do", "tool": tool, "input": input]))
    }

    @discardableResult
    private func refuse(_ out: [String: Any]) throws -> [String: Any] {
        if let error = out["error"] as? String { throw CloudError(message: error) }
        return out
    }
}
