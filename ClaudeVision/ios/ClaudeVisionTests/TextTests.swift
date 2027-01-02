import XCTest
@testable import ClaudeVision

@MainActor
final class TextTests: XCTestCase {
    private let people = [
        Person(name: "Sam Lee", numbers: [.init(label: "_$!<Home>!$_", value: "111 111 1111"), .init(label: "_$!<Mobile>!$_", value: "(222) 222-2222")]),
        Person(name: "Sam Roy", numbers: [.init(value: "333 333 3333")]),
        Person(name: "Ann Marie Fox", nickname: "Annie", numbers: [.init(value: "444 444 4444")]),
        Person(name: "Mama", numbers: [.init(value: "555 555 5555")]),
        Person(name: "José Díaz", numbers: [.init(value: "666 666 6666")]),
        Person(name: "Old Friend", numbers: []),
    ]
    private var store: UserDefaults!

    override func setUp() async throws {
        store = UserDefaults(suiteName: "texts")
        store.removePersistentDomain(forName: "texts")
    }

    private func problem(_ name: String) -> String? {
        do { _ = try Person.find(name, in: people); return nil } catch { return error.localizedDescription }
    }

    func testFindsWhoHeMeans() throws {
        XCTAssertEqual(try Person.find("sam lee", in: people).number, "(222) 222-2222", "the mobile number")
        XCTAssertEqual(try Person.find("Annie", in: people).name, "Ann Marie Fox")
        XCTAssertEqual(try Person.find("Fox", in: people).name, "Ann Marie Fox")
        XCTAssertEqual(try Person.find("Mom", in: people).name, "Mama")
        XCTAssertEqual(try Person.find("jose", in: people).name, "José Díaz")
        XCTAssertEqual(try Person.find("+1 717-555-0123", in: []).number, "+17175550123")
    }

    func testNeverGuesses() {
        XCTAssertEqual(problem("Sam"), "I found Sam Lee and Sam Roy. Which one? Say the full name.")
        XCTAssertEqual(problem("Bob"), "I can't find Bob in your contacts.")
        XCTAssertEqual(problem("Old Friend"), "There's no phone number for Old Friend in your contacts.")
    }

    private func texts(patience: Duration = .seconds(2), knock: @escaping @MainActor () async throws -> Void) -> PhoneTexts {
        let people = self.people
        return PhoneTexts(store: store, patience: patience, people: { people }, knock: knock)
    }

    func testTheShortcutGetsTheTextOnce() async throws {
        var got: [PhoneTexts.Job?] = [], texts: PhoneTexts!
        texts = self.texts {
            got = [texts.take(), texts.take()]
            texts.sent()
        }
        XCTAssertFalse(texts.isReady)
        try await texts.send(to: "Mom", "Late")
        XCTAssertEqual(got, [.init(number: "555 555 5555", message: "Late"), nil])
        XCTAssertTrue(texts.isReady)
        XCTAssertNil(texts!.take()) // without the !, this is Optional.take(), which empties the variable
    }

    func testSaysWhatWentWrong() async {
        func say(_ texts: PhoneTexts) async -> String { do { try await texts.send(to: "Mom", "Late"); return "sent" } catch { return error.localizedDescription } }
        let asleep = texts(patience: .milliseconds(200)) {}
        var said = await say(asleep)
        XCTAssertTrue(said.contains("didn't start"), said)
        XCTAssertNil(asleep.take(), "too late: he was told it didn't go out")
        var stuck: PhoneTexts!
        stuck = texts(patience: .milliseconds(200)) { _ = stuck!.take() }
        said = await say(stuck)
        XCTAssertTrue(said.contains("can't tell"), said)
        XCTAssertFalse(stuck.isReady)
    }

    func testClaireSendsOneThroughThePhone() async {
        FakeCloud.reset()
        let cloud = FakeCloud.make(), folder = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        var texts: PhoneTexts!
        texts = self.texts { if texts.take()?.message == "Late" { texts.sent() } }
        let session = SessionViewModel(cloud: cloud, outbox: PictureOutbox(cloud: cloud, folder: folder), glasses: Glasses(), speech: SpeechManager(), texts: texts, hands: Hands())
        FakeCloud.answer("glasses", .json(200, ["reply": "On its way to Mom.", "phone": [["do": "text", "to": "Mom", "text": "Late"]]]),
                         .json(200, ["reply": "On its way.", "phone": [["do": "text", "to": "Sam", "text": "Late"]]]))
        await session.handle("Text Mom late")
        XCTAssertEqual(session.transcript.last?.text, "On its way to Mom.")
        XCTAssertEqual(FakeCloud.calls[0].body["can"] as? [String], ["timer", "update", "news"], "not set up yet")
        await session.handle("Text Sam late")
        XCTAssertEqual(session.transcript.last?.text, "I found Sam Lee and Sam Roy. Which one? Say the full name.")
        XCTAssertEqual(FakeCloud.calls[1].body["can"] as? [String], ["timer", "update", "news", "text"])
        session.speechManager.stop()
    }

    func testThePlaceGoesOnlyWithQuestionsThatNeedIt() async {
        for text in ["How do I get home from here?", "What\u{2019}s the weather?", "Is there a pharmacy near me", "Remember I parked on level three"] { XCTAssertTrue(Whereabouts.matters(text), text) }
        for text in ["What's on my calendar?", "Text Mom I'm late", "Here is an idea for my essay", "Set a timer"] { XCTAssertFalse(Whereabouts.matters(text), text) }
        FakeCloud.reset()
        let cloud = FakeCloud.make(), folder = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        let session = SessionViewModel(cloud: cloud, outbox: PictureOutbox(cloud: cloud, folder: folder), glasses: Glasses(), speech: SpeechManager(), place: { "12 Test Street" })
        FakeCloud.answer("glasses", .json(200, ["reply": "Left."]), .json(200, ["reply": "Hi."]))
        await session.handle("How do I get home")
        await session.handle("Tell me a joke")
        XCTAssertEqual(FakeCloud.calls[0].body["place"] as? String, "12 Test Street")
        XCTAssertNil(FakeCloud.calls[1].body["place"])
        session.speechManager.stop()
    }
}
