import XCTest
@testable import ClaudeVision

final class TalkOverTests: XCTestCase {
    private let over = TalkOver(hers: "You have gym at noon, and a physics lab report due tonight. Then nothing until Friday.")

    func testHerOwnVoiceIsNotHim() {
        for heard in ["gym at noon and a physics lab", "nothing until Friday", "noon", "You have gym at noon, and a", ""] {
            XCTAssertNil(over.cutIn(heard, freely: true), heard)
            XCTAssertEqual(over.without(heard), "", heard)
        }
        XCTAssertTrue(over.hearsHer("have gym at noon"))
        XCTAssertFalse(over.hearsHer("no I meant Tuesday"))
    }

    func testTheWordsThatAlwaysWork() {
        XCTAssertEqual(over.cutIn("Stop", freely: false), "Stop")
        XCTAssertEqual(over.cutIn("gym at noon and okay wait", freely: false), "okay wait")
        XCTAssertEqual(over.cutIn("physics lab report hey Claude what about Monday", freely: false), "what about Monday")
        XCTAssertEqual(over.cutIn("Hey Claude", freely: false), "")
        XCTAssertNil(over.cutIn("please don't stop", freely: false))
        XCTAssertNil(TalkOver(hers: "The bus will stop at six.").cutIn("stop at", freely: false), "she said it")
        XCTAssertNil(TalkOver(hers: "Say hey Claude to start.").cutIn("hey Claude to start", freely: false))
    }

    func testThreeWordsOfHisOnlyWhereThatIsSafe() {
        XCTAssertEqual(over.cutIn("gym at noon no I meant Tuesday", freely: true), "no I meant Tuesday")
        XCTAssertNil(over.cutIn("no I meant Tuesday", freely: false))
        XCTAssertNil(over.cutIn("uh huh", freely: true))
    }

    func testAMicrophoneHasToProveItself() {
        let store = UserDefaults(suiteName: "echo")!
        store.removePersistentDomain(forName: "echo")
        let echo = EchoCheck(store: store)
        for _ in 0..<19 { echo.add("Glasses", heardHer: false) }
        XCTAssertFalse(echo.isClean("Glasses"))
        echo.add("Glasses", heardHer: true)
        XCTAssertTrue(echo.isClean("Glasses"))
        echo.add("Glasses", heardHer: true)
        XCTAssertFalse(echo.isClean("Glasses"))
        XCTAssertFalse(echo.isClean("iPhone"))
    }

    func testHowLongToWait() {
        for text in ["What's due tomorrow?", "Text Mom I'm late.", "What is it for?", "Who are you talking to?", "stop"] { XCTAssertEqual(VoiceCommands.patience(text), 0.6, text) }
        for text in ["Text Mom and", "Remind me to", "I can't because", "Put it on my", "What about the.", "Set a timer for", "um"] { XCTAssertEqual(VoiceCommands.patience(text), 1.6, text) }
        for text in ["Set a timer for five", "What's on my calendar", "Turn it on."] { XCTAssertEqual(VoiceCommands.patience(text), text.hasSuffix(".") ? 0.6 : 1, text) }
        XCTAssertEqual(VoiceCommands.parse("Wait."), .hold)
        XCTAssertEqual(VoiceCommands.parse("wait for the bus"), .ask(picture: false, docket: false))
    }

    func testALongFirstSentenceIsCutWhenTheVoiceIsSlow() {
        let long = "On Monday you have two classes, and after that there is band practice until six in the evening."
        XCTAssertEqual(PhoneVoice.opening(long, pace: 0.1), [long])
        XCTAssertEqual(PhoneVoice.opening(long, pace: 0.8), ["On Monday you have two classes,", "and after that there is band practice until six in the evening."])
        XCTAssertEqual(PhoneVoice.opening("Short, yes.", pace: 5), ["Short, yes."])
    }
}
