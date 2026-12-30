import AVFoundation
import XCTest
@testable import ClaudeVision

final class VoiceTests: XCTestCase {
    private var files = VoiceFiles(folder: FileManager.default.temporaryDirectory.appending(path: UUID().uuidString))
    private let engine = Bundle.main.url(forResource: "Kokoro", withExtension: nil)
    private let line = "Your shift is off the schedule. You have gym at noon, and a Physics lab report due at 11:59 PM."

    private func put(_ data: Data, as name: String) throws -> URL {
        let url = FileManager.default.temporaryDirectory.appending(path: name)
        try data.write(to: url)
        return url
    }

    private func seconds(_ wav: Data) throws -> Double { try AVAudioPlayer(data: wav).duration }

    func testTakesARealVoiceFileAndRefusesOthers() throws {
        let real = try XCTUnwrap(Bundle(for: Self.self).url(forResource: "af_heart", withExtension: "pt"))
        XCTAssertEqual(try files.add(real).id, "file:af_heart")
        // The engine has the same voice, so what was read out of the file can be checked number by number.
        let all = try Data(contentsOf: XCTUnwrap(engine).appending(path: "voices.bin")), size = VoiceFiles.size
        let known = Data(all[(3 * size)..<(4 * size)])
        XCTAssertEqual(try Data(contentsOf: files.url("af_heart")), known)
        XCTAssertEqual(try files.add(put(known, as: "Mine: v2!.bin")).name, "Mine v2")
        XCTAssertEqual(files.all().map(\.name), ["Mine v2", "af_heart"])
        for bad in [Data(), Data("ID3 song".utf8), Data(count: size), Data(repeating: 0xFF, count: size), Data([0x50, 0x4B, 3, 4]), try Data(contentsOf: real).prefix(300_000)] {
            XCTAssertThrowsError(try files.add(put(bad, as: "bad.bin")))
        }
        files.remove(.file("af_heart"))
        XCTAssertEqual(files.all().map(\.name), ["Mine v2"])
    }

    func testSpeaksWithIncludedAndAddedVoices() async throws {
        let size = VoiceFiles.size, all = try Data(contentsOf: XCTUnwrap(engine).appending(path: "voices.bin"))
        let added = try files.add(put(Data(all[(16 * size)..<(17 * size)]), as: "copy.bin"))
        let voice = PhoneVoice(files: files)
        await voice.warmUp("af_heart")
        let began = Date()
        let heart = try await voice.wav(line, voice: "af_heart")
        let took = Date().timeIntervalSince(began), length = try seconds(heart)
        print("error: (not one) \(String(format: "%.1f", length)) s of speech took \(String(format: "%.1f", took)) s")
        XCTAssertTrue((3...15).contains(length), "\(length)")
        let michael = try await voice.wav(line, voice: "am_michael"), same = try await voice.wav(line, voice: added.id)
        // The engine does not always come out at the same length: 0.052 s apart once. Heart is about 0.8 s shorter.
        XCTAssertEqual(try seconds(michael), try seconds(same), accuracy: 0.2, "an added file speaks as itself")
        XCTAssertNotEqual(heart.count, same.count)
        let folder = URL(fileURLWithPath: "/tmp/visionclaude-screens")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        for (name, wav) in [("heart", heart), ("michael", michael), ("added", same)] { try wav.write(to: folder.appending(path: "voice-\(name).wav")) }
        do {
            _ = try await voice.wav("Hi.", voice: "file:gone")
            XCTFail("a missing file must be reported")
        } catch {}
    }

    @MainActor func testSaysAWholeAnswerThenListensAgain() async throws {
        let speech = SpeechManager()
        let finished = expectation(description: "finished")
        speech.onSpeechFinished = { finished.fulfill() }
        speech.speak("First sentence, which is long enough to stand alone. Second sentence, also long enough to stand alone.")
        // Only there to notice when it hangs. A Mac with an Intel chip needs about 5 s for each second of speech.
        await fulfillment(of: [finished], timeout: 300)
        XCTAssertFalse(speech.isSpeaking)
        speech.speak("This one is stopped.")
        speech.stopSpeaking()
        try await Task.sleep(for: .seconds(1))
        XCTAssertFalse(speech.isSpeaking)
        speech.stop()
    }

    func testPieces() {
        XCTAssertEqual(PhoneVoice.pieces("Done. It's off. You have gym at noon tomorrow, then nothing. Anything else?"),
                       ["Done. It's off. You have gym at noon tomorrow, then nothing.", "Anything else?"])
        XCTAssertEqual(PhoneVoice.pieces("ok"), ["ok"])
    }

    func testOldSettingsAreKept() throws {
        let old = Data(#"{"speechPauseThreshold":2.5,"handsFree":false,"elevenLabsAPIKey":"","elevenLabsVoiceId":"x"}"#.utf8)
        let config = try JSONDecoder().decode(ClaudeConfig.self, from: old)
        XCTAssertEqual(config.speechPauseThreshold, 2.5)
        XCTAssertFalse(config.handsFree)
        XCTAssertEqual(config.voice, "af_heart")
    }

    func testTheOldPauseIsShortenedOnce() throws {
        let old = Data(#"{"speechPauseThreshold":1.5,"handsFree":true}"#.utf8)
        var config = try JSONDecoder().decode(ClaudeConfig.self, from: old)
        XCTAssertEqual(config.speechPauseThreshold, 1)
        config.speechPauseThreshold = 1.5 // chosen in Settings now, so it stays
        XCTAssertEqual(try JSONDecoder().decode(ClaudeConfig.self, from: JSONEncoder().encode(config)).speechPauseThreshold, 1.5)
    }
}
