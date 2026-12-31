import XCTest
@testable import VisionClaudeWatch

private final class MemoryKeys: KeyStore { var key: String?; init(_ key: String?) { self.key = key } }

/// Stands in for Supabase.
@MainActor
private enum FakeCloud {
    static var calls: [(key: String?, body: [String: Any])] = []
    static var respond: ([String: Any], String?) -> (Int, [String: Any]) = { _, _ in (500, [:]) }

    static func make(_ keys: KeyStore) -> Cloud {
        calls = []
        return Cloud(keys: keys, load: { try await answer($0) })
    }

    private static func answer(_ request: URLRequest) throws -> (Data, URLResponse) {
        let body = try JSONSerialization.jsonObject(with: request.httpBody ?? Data()) as? [String: Any] ?? [:]
        let key = request.value(forHTTPHeaderField: "x-docket-key")
        calls.append((key, body))
        let (status, out) = respond(body, key)
        return (try JSONSerialization.data(withJSONObject: out), HTTPURLResponse(url: request.url!, statusCode: status, httpVersion: nil, headerFields: nil)!)
    }
}

@MainActor
final class WatchTests: XCTestCase {
    private let empty: [String: Any] = ["today": "2027-01-05", "events": [Any](), "items": [Any]()]
    private func date(_ text: String) -> Date { ISO8601DateFormatter().date(from: text)! }

    override func setUp() async throws {
        UserDefaults.standard.removeObject(forKey: "schedule")
        UserDefaults.standard.set(false, forKey: "watchSpeaks")
    }

    func testReadsTheSchedule() throws {
        let schedule = try Schedule.decode(["today": "2027-01-05", "events": [
            ["id": "1", "title": "Haircut", "start": "2027-01-05T21:00:00.000Z", "end": "2027-01-05T22:00:00.000Z", "allDay": false, "kind": "appointment", "location": "", "canChange": true],
        ], "items": [["id": "a", "text": "Lab", "date": "2027-01-05", "course": "Physics", "kind": "due", "done": false]]])
        let event = schedule.events[0]
        XCTAssertEqual(event.when, "4:00 PM \u{2013} 5:00 PM")
        XCTAssertEqual(schedule.next(after: date("2027-01-05T21:30:00Z"))?.id, "1")
        XCTAssertNil(schedule.next(after: date("2027-01-05T22:30:00Z")))
        XCTAssertEqual(schedule.events(on: "2027-01-05").count, 1)
        XCTAssertEqual(schedule.due(on: "2027-01-05")[0].label, "Physics \u{00B7} Due")
        XCTAssertThrowsError(try Schedule.decode(["today": "x"]))
    }

    func testMoves() {
        let event = DayEvent(id: "1", title: "Gym", start: date("2027-01-06T04:50:00Z"), end: date("2027-01-06T05:50:00Z"), allDay: false, kind: "gym", location: "", canChange: true)
        func when(_ move: Move) -> String { let i = move.input(for: event); return "\(i["date"]!) \(i["start"]!)" }
        XCTAssertEqual(when(.later(minutes: 15)), "2027-01-06 00:05", "past midnight is the next day")
        XCTAssertEqual(when(.tomorrow), "2027-01-06 23:50")
        XCTAssertEqual(when(.to(date("2027-01-07T20:00:00Z"))), "2027-01-07 15:00")
        XCTAssertEqual(NewYork.name(ofDay: "2027-01-08", now: date("2027-01-05T17:00:00Z")), "Fri, Jan 8")
        XCTAssertEqual(NewYork.name(ofDay: "2027-01-06", now: date("2027-01-05T17:00:00Z")), "Tomorrow")
    }

    func testGetsTheKeyFromTheIPhoneAndReplacesAnOldOne() async {
        let keys = MemoryKeys("old"), cloud = FakeCloud.make(keys)
        FakeCloud.respond = { [empty] _, key in key == "new" ? (200, empty) : (401, [:]) }
        let model = WatchModel(keys: keys, cloud: cloud, askPhone: { _ in ["key": "new", "glasses": "Ray-Ban"] })
        await model.refresh()
        XCTAssertEqual(keys.key, "new")
        XCTAssertNotNil(model.schedule)
        XCTAssertEqual(FakeCloud.calls.map(\.key), ["old", "new"])
        XCTAssertEqual(model.phone?.glasses, "Ray-Ban")
    }

    func testAskKeepsTheConversation() async {
        let cloud = FakeCloud.make(MemoryKeys("k"))
        FakeCloud.respond = { [empty] body, _ in body["action"] as? String == "ask" ? (200, ["reply": "Gym at 5."]) : (200, empty) }
        let model = WatchModel(keys: MemoryKeys("k"), cloud: cloud, askPhone: { _ in [:] })
        await model.ask("What's next?")
        await model.ask("And then?")
        XCTAssertEqual(model.messages.map(\.text), ["What's next?", "Gym at 5.", "And then?", "Gym at 5."])
        XCTAssertEqual(model.page, .ask)
        let last = FakeCloud.calls.last { $0.body["action"] as? String == "ask" }
        XCTAssertEqual((last?.body["history"] as? [Any])?.count, 2)
        try? await Task.sleep(for: .milliseconds(500)) // let the refresh that follows a question finish before the next test
    }

    func testATickThatFailsIsPutBack() async throws {
        let cloud = FakeCloud.make(MemoryKeys("k"))
        let item: [String: Any] = ["id": "a", "text": "Lab", "date": "2027-01-05", "course": "", "kind": "todo", "done": false]
        FakeCloud.respond = { body, _ in body["action"] as? String == "day" ? (200, ["today": "2027-01-05", "events": [Any](), "items": [item]]) : (500, [:]) }
        let model = WatchModel(keys: MemoryKeys("k"), cloud: cloud, askPhone: { _ in [:] })
        await model.refresh()
        await model.tick(try XCTUnwrap(model.schedule?.items.first))
        XCTAssertEqual(model.schedule?.items.first?.done, false)
        XCTAssertNotNil(model.notice)
    }

    // MARK: - Drawings

    private func shape(_ moves: [Drawing.Move], steady: Bool? = nil) -> Drawing.Shape { .init(kind: "circle", x: 10, y: 10, r: 2, steady: steady, moves: moves) }

    func testShapesGlideBetweenTheirStops() {
        let up = shape([.init(at: 2, dy: -40), .init(at: 4, dy: 0)])
        XCTAssertEqual(up.pose(at: 0)[1], 0)
        XCTAssertEqual(up.pose(at: 2)[1], -40, accuracy: 0.001)
        XCTAssertEqual(up.pose(at: 9)[1], 0)
        for t in stride(from: 0.0, through: 4, by: 0.1) { XCTAssertTrue((-40.001...0.001).contains(up.pose(at: t)[1]), "never past a stop") }
        let wheel = shape([.init(at: 4, turn: 360)], steady: true)
        XCTAssertEqual(wheel.pose(at: 1)[3], 90, accuracy: 0.001)
        let late = shape([.init(at: 2, show: 0), .init(at: 3, show: 1)])
        XCTAssertEqual(late.pose(at: 1)[4], 0, "hidden until it is its turn")
        let kept = shape([.init(at: 0, dx: 10), .init(at: 1, dy: 5), .init(at: 2, scale: 2)])
        XCTAssertEqual(kept.pose(at: 2), [10, 5, 2, 0, 1, 1], "what is left out stays")
        XCTAssertEqual(shape([]).pose(at: 1), [0, 0, 1, 0, 1, 1])
    }

    func testDrawingsStartOver() {
        var drawing = Drawing(title: "x", seconds: 4, shapes: [shape([])])
        XCTAssertEqual(drawing.time(after: 4.5), 4, "rests at the end")
        XCTAssertEqual(drawing.time(after: 5.9), 1, accuracy: 0.001)
        drawing.repeats = false
        XCTAssertEqual(drawing.time(after: 100), 4)
        XCTAssertEqual(Drawing.decode(drawing.json), drawing)
        XCTAssertNil(Drawing.decode(["title": "Sum"]))
    }

    func testADrawingOpensAndSlowerIsAboutIt() async throws {
        let json: [String: Any] = ["title": "Ball", "seconds": 3, "repeat": true, "shapes": [["kind": "circle", "color": "red", "x": 5, "y": 5, "r": 2]]]
        let cloud = FakeCloud.make(MemoryKeys("k"))
        FakeCloud.respond = { [empty] body, _ in body["action"] as? String == "ask" ? (200, ["reply": "Here.", "drawing": json]) : (200, empty) }
        let model = WatchModel(keys: MemoryKeys("k"), cloud: cloud, askPhone: { _ in [:] })
        await model.ask("Show me a ball")
        XCTAssertEqual(model.sheet, .drawing(try XCTUnwrap(Drawing.decode(json))))
        await model.ask("Slower")
        let asks = FakeCloud.calls.filter { $0.body["action"] as? String == "ask" }
        XCTAssertEqual(asks.first?.body["device"] as? String, "watch")
        XCTAssertNil(asks.first?.body["showing"])
        XCTAssertEqual((asks.last?.body["showing"] as? [String: Any])?["title"] as? String, "Ball")
        try? await Task.sleep(for: .milliseconds(500))
    }

    // MARK: - Screens and forms

    func testScreensFollowHisOrder() async throws {
        let cloud = FakeCloud.make(MemoryKeys("k"))
        let screen: [String: Any] = ["id": "s_1", "title": "Gym", "icon": "dumbbell.fill", "color": "green", "parts": [["kind": "counter", "value": 1, "step": 2], ["kind": "from the future"]]]
        FakeCloud.respond = { body, _ in
            body["action"] as? String == "day" ? (200, ["today": "2027-01-05", "events": [Any](), "items": [Any](), "screens": [screen], "layout": ["order": ["day", "s_1", "now", "ask", "camera", "todos"], "hidden": ["camera", "now"], "color": "blue"]]) : (200, ["ok": true])
        }
        let model = WatchModel(keys: MemoryKeys("k"), cloud: cloud, askPhone: { _ in [:] })
        await model.refresh()
        XCTAssertEqual(model.pages().map(\.id), ["day", "s_1", "ask", "todos"])
        XCTAssertEqual(model.page, .day, "the one he was on is hidden now")
        XCTAssertEqual(model.name(of: Page(id: "s_1")), "Gym")
        model.count(try XCTUnwrap(model.ownScreens.first), 0, by: 2)
        model.count(try XCTUnwrap(model.ownScreens.first), 0, by: 2)
        XCTAssertEqual(model.ownScreens.first?.parts.first?.value, 5)
        // It is sent a moment after the last tap. A watch that has just started can take longer. A second request would come right after.
        for _ in 0..<100 where !FakeCloud.calls.contains(where: { $0.body["tool"] as? String == "set_count" }) { try await Task.sleep(for: .milliseconds(100)) }
        try await Task.sleep(for: .milliseconds(500))
        let sent = FakeCloud.calls.filter { $0.body["tool"] as? String == "set_count" }
        XCTAssertEqual(sent.count, 1, "one request for all the taps")
        XCTAssertEqual((sent.first?.body["input"] as? [String: Any])?["value"] as? Double, 5)
    }

    func testTheEventFormSendsOnlyWhatChanged() {
        let event = DayEvent(id: "1", title: "Dinner", start: date("2027-01-06T23:00:00Z"), end: date("2027-01-07T00:30:00Z"), allDay: false, kind: "other", location: "Home", canChange: true)
        var draft = EventDraft(event)
        XCTAssertNil(draft.changes(to: event))
        draft.title = "Dinner with Sam"
        XCTAssertEqual(draft.changes(to: event)?.keys.sorted(), ["action", "id", "title"])
        let old = draft.start
        draft.start = old.addingTimeInterval(3600)
        draft.move(from: old)
        let sent = draft.changes(to: event)
        XCTAssertEqual(sent?["start"] as? String, "19:00")
        XCTAssertEqual(sent?["end"] as? String, "20:30", "keeps its length")
        let new = EventDraft(day: "2027-01-09", now: date("2027-01-05T17:20:00Z"))
        XCTAssertEqual(new.asNew["date"] as? String, "2027-01-09")
        XCTAssertEqual(new.asNew["start"] as? String, "13:00")
    }

    func testCancellingCanBeUndone() async throws {
        let cloud = FakeCloud.make(MemoryKeys("k"))
        FakeCloud.respond = { [empty] body, _ in body["action"] as? String == "do" ? (200, ["cancelled": "Gym", "room": "Nothing else had to move."]) : (200, empty) }
        let model = WatchModel(keys: MemoryKeys("k"), cloud: cloud, askPhone: { _ in [:] })
        await model.cancel(DayEvent(id: "1", title: "Gym", start: Date(), end: Date(), allDay: false, kind: "gym", location: "", canChange: true))
        XCTAssertEqual(model.toast?.text, "Cancelled Gym.")
        model.toast?.undo?()
        try await Task.sleep(for: .milliseconds(500))
        let actions = FakeCloud.calls.compactMap { ($0.body["input"] as? [String: Any])?["action"] as? String }
        XCTAssertEqual(actions, ["cancel", "restore"])
    }

    func testPictureIsAskedAboutThroughTheIPhone() async {
        var asked: [String] = []
        let model = WatchModel(keys: MemoryKeys("k"), cloud: FakeCloud.make(MemoryKeys("k")), askPhone: { message in
            asked.append(message["do"] as? String ?? "")
            return message["do"] as? String == "picture" ? ["id": "p", "preview": Data([1])] : ["reply": "x is 4."]
        })
        await model.takePicture()
        XCTAssertEqual(model.picture?.id, "p")
        await model.askAboutPicture("Solve this")
        XCTAssertEqual(asked, ["picture", "ask"])
        XCTAssertEqual(model.lastReply, "x is 4.")
        XCTAssertNil(model.picture)
    }
}
