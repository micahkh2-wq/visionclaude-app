import XCTest
@testable import ClaudeVision

/// Answers that come sentence by sentence, and cutting in on them.
@MainActor
final class StreamTests: XCTestCase {
    private var session: SessionViewModel!
    private let hands = Hands(screen: OnScreen(isOn: { true }, remind: { _ in }))

    override func setUp() async throws {
        FakeCloud.reset()
        let cloud = FakeCloud.make(), folder = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        session = SessionViewModel(cloud: cloud, outbox: PictureOutbox(cloud: cloud, folder: folder), glasses: Glasses(), speech: SpeechManager(), hands: hands)
        session.config.voice = Voice.iPhone.id // quick to start
        session.config.muted = false
    }

    override func tearDown() async throws {
        session.speechManager.stop()
        session = nil
    }

    private var said: String? { session.transcript.last?.text }
    private func history(_ call: Int) -> [String] { (FakeCloud.calls[call].body["history"] as? [[String: Any]])?.compactMap { $0["text"] as? String } ?? [] }
    private func until(_ seconds: Double = 5, _ ready: () -> Bool) async throws { for _ in 0..<Int(seconds * 50) where !ready() { try await Task.sleep(for: .milliseconds(20)) } }

    func testEachSentenceComesAtOnce() async throws {
        FakeCloud.answer("glasses", .lines([["say": "You have gym at noon."], ["say": "Then \u{2028}physics."], ["reply": "You have gym at noon. Then physics. Anything else?", "rest": "Anything else?"]]))
        var heard: [String] = []
        let out = try await FakeCloud.make().ask("What's today?", image: nil, history: [], style: "") { heard.append($0) }
        XCTAssertEqual(heard, ["You have gym at noon.", "Then \u{2028}physics."])
        XCTAssertEqual(out.rest, "Anything else?")
        XCTAssertEqual(out.reply, "You have gym at noon. Then physics. Anything else?")
        XCTAssertEqual(FakeCloud.calls[0].body["stream"] as? Bool, true)
        FakeCloud.answer("glasses", .json(200, ["reply": "Hi."]))
        let old = try await FakeCloud.make().ask("Hi", image: nil, history: [], style: "") { _ in XCTFail("an older cloud") }
        XCTAssertEqual(old.rest, "Hi.")
    }

    func testTheWholeReplyIsRemembered() async throws {
        FakeCloud.answer("glasses", .lines([["say": "Here it is."], ["reply": "Here it is. Text to Sam: \"Hi\" Should I send it?", "rest": "Text to Sam: \"Hi\" Should I send it?"]]), .json(200, ["reply": "Okay."]))
        await session.handle("Write to Sam")
        XCTAssertEqual(session.transcript.map(\.text), ["Write to Sam", "Here it is. Text to Sam: \"Hi\" Should I send it?"])
        XCTAssertFalse(session.isProcessing)
        session.speechManager.stopSpeaking()
        await session.handle("yes")
        XCTAssertEqual(history(1), ["Write to Sam", "Here it is. Text to Sam: \"Hi\" Should I send it?"])
    }

    func testAProblemHalfwayIsHeardOnce() async throws {
        FakeCloud.answer("glasses", .lines([["say": "Let me see."], ["error": "overloaded", "reply": "Claude is busy."]]), .lines([["say": "Let me see."]], breaks: true), .lines([], breaks: true))
        await session.handle("a")
        XCTAssertEqual(session.transcript.map(\.text), ["a", "Let me see. Claude is busy."])
        await session.handle("b")
        XCTAssertEqual(said, "Let me see. The connection broke off. I may have finished it anyway, so check before you ask again.")
        await session.handle("c")
        XCTAssertEqual(said, "The connection broke off. I may have finished it anyway, so check before you ask again.")
        XCTAssertEqual(FakeCloud.calls.count, 3, "never asked twice")
    }

    func testStoppingHerEndsTheAnswer() async throws {
        let late = (0..<12).map { ["say": "Sentence number \($0) of a long story."] as [String: Any] }
        FakeCloud.answer("glasses", .lines(late + [["reply": "x", "rest": "Should I send it?", "phone": [["do": "text", "to": "Mom", "text": "Hi"], ["do": "copy"]]]]), .json(200, ["reply": "Okay."]))
        var copied = 0
        hands.add("copy") { _ in copied += 1 }
        let first = Task { await session.handle("Tell me a story") }
        try await until { session.state == .speaking && session.speechManager.spoken.contains("number 0") }
        XCTAssertTrue(session.isFree)
        session.stopTalking()
        XCTAssertFalse(session.speechManager.isSpeaking)
        XCTAssertFalse(session.isProcessing)
        let shown = said
        await session.handle("Something else")
        await first.value
        XCTAssertEqual(copied, 1, "what is done on this phone still happens")
        XCTAssertTrue(session.transcript.contains { $0.text == shown }, "nothing was added after he stopped her")
        XCTAssertEqual(history(1).first, "Tell me a story")
        XCTAssertTrue(history(1).last?.hasSuffix("[He stopped me here.]") == true)
        session.stopTalking()
        try await until { said?.contains("didn't send the text to Mom") == true }
        XCTAssertEqual(said, "You stopped me, so I didn't send the text to Mom.")
    }

    func testLooksSomethingUpAndAsksAgain() async throws {
        hands.addLook("phone", words: "battery") { _, _ in .text("battery 62 percent") }
        hands.addLook("contact") { ask, _ in .text("\(ask); mobile 555 0100") }
        FakeCloud.answer("glasses", .lines([["say": "One moment please, the owner."], ["reply": "One moment please, the owner. Yes.", "rest": "Yes.", "did": ["set_timer"], "phone": [["do": "look", "what": "contact", "ask": "Sam"]]]]),
                         .lines([["reply": "It's 555 0100.", "rest": "It's 555 0100."]]), .json(200, ["reply": "62."]))
        await session.handle("What's Sam's number?")
        XCTAssertEqual(said, "One moment please, the owner. It's 555 0100.")
        let again = FakeCloud.calls[1].body
        XCTAssertEqual(again["text"] as? String, "What's Sam's number?")
        XCTAssertEqual(again["done"] as? [String], ["set_timer"])
        XCTAssertEqual((again["found"] as? [[String: Any]])?.first?["found"] as? String, "Sam; mobile 555 0100")
        XCTAssertEqual(again["can"] as? [String], ["timer", "update", "news", "look:contact", "look:phone"])
        await session.handle("How is my battery?")
        XCTAssertEqual((FakeCloud.calls[2].body["found"] as? [[String: Any]])?.first?["found"] as? String, "battery 62 percent", "without asking twice")
    }

    func testWhatMakesASoundWaitsForHerAnswer() async throws {
        var order: [String] = []
        hands.add("note") { _ in order.append("note") }
        hands.add("music", late: true) { _ in order.append("music while \(self.session.speechManager.isSpeaking)") }
        FakeCloud.answer("glasses", .json(200, ["reply": "Sure.", "phone": [["do": "music", "what": "play"], ["do": "note", "text": "x"]]]))
        await session.handle("Play something")
        XCTAssertEqual(order, ["note"])
        try await until(20) { order.count == 2 }
        XCTAssertEqual(order, ["note", "music while false"])
    }
}
