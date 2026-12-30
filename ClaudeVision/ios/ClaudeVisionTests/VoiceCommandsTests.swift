import AVFoundation
import XCTest
@testable import ClaudeVision

final class VoiceCommandsTests: XCTestCase {
    func testHeyClaude() {
        XCTAssertEqual(VoiceCommands.afterWake("Hey Claude, what's due tomorrow?"), "what's due tomorrow?")
        XCTAssertEqual(VoiceCommands.afterWake("so anyway hey cloud take a picture"), "take a picture")
        for only in ["Hey Claude", "hey, Claude.", "Okay Claude", "Hey clawed", "Hi Clyde"] { XCTAssertEqual(VoiceCommands.afterWake(only), "", only) }
        for no in ["", "Claude is a name", "they clouded over", "hey there", "a cloud", "okay class"] { XCTAssertNil(VoiceCommands.afterWake(no), no) }
    }

    func testPicturesForDocket() {
        for text in ["Take a picture.", "Can you take a photo please?", "Snap a quick pic", "take another picture", "Take a picture of the whiteboard",
                     "Send this to Docket", "put this in brain tutor", "Add this page to dock it", "take a picture and send it to Docket",
                     "Send a picture of my homework to the tutor", "Save what I\u{2019}m looking at to Docket"] {
            XCTAssertEqual(VoiceCommands.parse(text), .pictureToDocket, text)
        }
        for text in ["Send that to Docket", "Put it in Brain Tutor.", "send the last picture to docket"] { XCTAssertEqual(VoiceCommands.parse(text), .lastPictureToDocket, text) }
    }

    func testQuestionsAboutWhatHeSees() {
        for text in ["What am I looking at?", "Look at this", "What does this say?", "What's this?", "Solve this problem", "Can you read this to me",
                     "How do I do this one?", "Is this right?", "Translate these words", "What do you see", "What\u{2019}s in front of me"] {
            XCTAssertEqual(VoiceCommands.parse(text), .ask(picture: true, docket: false), text)
        }
        XCTAssertEqual(VoiceCommands.parse("Take a picture of this and tell me what it says"), .ask(picture: true, docket: true))
    }

    func testEverythingElseGoesToClaudeWithoutAPicture() {
        for text in ["I have an appointment tomorrow at 7", "What's due this week?", "What do I have this Friday", "How does this weekend look", "What's on my calendar this afternoon",
                     "Add read chapter 4 to Docket for Friday", "Add this to docket read chapter four", "I have picture day tomorrow", "Take a picture tomorrow at 3",
                     "What is that", "No, I meant 7 AM", "What's the weather", "Remind me to stop at the store", "Get a shot tomorrow at 3"] {
            XCTAssertEqual(VoiceCommands.parse(text), .ask(picture: false, docket: false), text)
        }
        for text in ["Never mind.", "Stop", "cancel that"] { XCTAssertEqual(VoiceCommands.parse(text), .cancel, text) }
    }

    func testHeardKeepsTheFirstHalf() {
        var heard = Heard()
        ["I have", "I have an appointment", "I have an appointment tomorrow", "at", "at 7"].forEach { heard.take($0) }
        XCTAssertEqual(heard.text, "I have an appointment tomorrow at 7")
        var plain = Heard()
        ["What's", "What's do", "What's due tomorrow"].forEach { plain.take($0) }
        XCTAssertEqual(plain.text, "What's due tomorrow")
    }

    func testChimeIsAPlayableSound() throws {
        for chime in [Chime.listening, .picture, .done, .problem] { XCTAssertGreaterThan(try AVAudioPlayer(data: chime.wav).duration, 0.08) }
    }
}
