import Foundation
import Speech
import AVFoundation

// MARK: - Sounds

/// Short tones, so the owner knows what is happening without looking.
enum Chime {
    case listening, picture, done, problem

    private var notes: [Double] {
        switch self {
        case .listening: return [660, 880]
        case .picture: return [1320]
        case .done: return [880, 660]
        case .problem: return [330, 262]
        }
    }

    /// A small WAV file, made here so the app needs no sound files.
    var wav: Data {
        let rate = 22050.0, length = 0.09
        var samples: [Int16] = []
        for note in notes {
            for n in 0..<Int(rate * length) {
                let t = Double(n) / rate
                let fade = min(1, min(t, length - t) / 0.012)
                samples.append(Int16(sin(2 * .pi * note * t) * fade * 9000))
            }
        }
        return ClaudeVision.wav(samples, rate: Int(rate))
    }
}

func wav(_ samples: [Int16], rate: Int) -> Data {
    var data = Data()
    func put<T: FixedWidthInteger>(_ value: T) { withUnsafeBytes(of: value.littleEndian) { data.append(contentsOf: $0) } }
    let bytes = UInt32(samples.count * 2)
    data.append(Data("RIFF".utf8)); put(36 + bytes); data.append(Data("WAVEfmt ".utf8))
    put(UInt32(16)); put(UInt16(1)); put(UInt16(1)); put(UInt32(rate)); put(UInt32(rate) * 2); put(UInt16(2)); put(UInt16(16))
    data.append(Data("data".utf8)); put(bytes)
    samples.withUnsafeBytes { data.append(contentsOf: $0) } // iPhones are little-endian too
    return data
}

/// Hands microphone sound to whichever recognition is current. The microphone runs on an audio thread and
/// recognitions are swapped on the main thread, so access is locked.
private final class Ear: @unchecked Sendable {
    private let lock = NSLock()
    private var request: SFSpeechAudioBufferRecognitionRequest?

    func set(_ new: SFSpeechAudioBufferRecognitionRequest?) {
        let old = lock.withLock { () -> SFSpeechAudioBufferRecognitionRequest? in
            defer { request = new }
            return request
        }
        old?.endAudio()
    }

    func hear(_ buffer: AVAudioPCMBuffer) { lock.withLock { request }?.append(buffer) }

    // Outside the main actor on purpose: the closure runs on the audio thread.
    func attach(to node: AVAudioInputNode, format: AVAudioFormat) {
        node.installTap(onBus: 0, bufferSize: 4096, format: format) { [self] buffer, _ in hear(buffer) }
    }
}

private struct Hearing: Sendable { var text: String?; var isFinal = false; var failed = false }

// Outside the main actor for the same reason: Apple may call back on any thread.
private func recognize(_ recognizer: SFSpeechRecognizer, _ request: SFSpeechRecognitionRequest, _ heard: @escaping @Sendable (Hearing) -> Void) -> SFSpeechRecognitionTask {
    recognizer.recognitionTask(with: request) { result, error in
        heard(Hearing(text: result?.bestTranscription.formattedString, isFinal: result?.isFinal ?? false, failed: error != nil))
    }
}

private func askForSpeech() async -> Bool {
    await withCheckedContinuation { done in
        SFSpeechRecognizer.requestAuthorization { done.resume(returning: $0 == .authorized) }
    }
}

// MARK: - Speech Manager

/// Ears and voice. The microphone stays on from the first listen until `stop()`, including while Claude thinks and
/// speaks: that is what keeps the app working with the phone locked in a pocket.
@MainActor
class SpeechManager: NSObject, ObservableObject {
    enum Mode {
        case off
        case paused   // microphone on, nothing being recognized
        case waiting  // for "Hey Claude"
        case hearing  // a request
        case minding  // Claire thinks or speaks, and he may cut in
    }

    @Published private(set) var transcribedText = ""
    @Published private(set) var mode: Mode = .off
    @Published private(set) var isSpeaking = false

    var onWake: (() -> Void)?
    var onRequest: ((String) -> Void)?
    var onSilence: (() -> Void)?      // listened for a request and none came
    var onSpeechFinished: (() -> Void)?
    var onCutIn: (() -> Void)?        // he talks while she thinks or speaks; what he says comes as a request
    var onGap: ((Bool) -> Void)?      // true while the next sentence isn't there yet
    var onProblem: ((String) -> Void)?

    // Listening
    private let recognizer = SFSpeechRecognizer(locale: Locale(identifier: "en-US"))
    private let ear = Ear()
    private var engine: AVAudioEngine?
    private var task: SFSpeechRecognitionTask?
    private var session = 0           // recognitions started; a late answer from an older one is ignored
    private var heard = Heard()
    private var woke = false
    private var failures = 0
    private var pauseTimer: Timer?
    private var silenceTimer: Timer?
    private var restartTimer: Timer?
    private var pauseThreshold: TimeInterval = 1
    private var cutInto: TalkOver?    // he cut in: her words may still be at the start of what was heard
    private var heardHer = false      // in the piece being said now
    private var wordsAt = Date.distantPast
    var echo = EchoCheck()

    // Speaking
    private struct Piece {
        let text: String
        var audio: Task<Data, Error>?
    }

    private var pieces: [Piece] = []  // of the answer being said
    private var begun = 0             // how many of them he has heard, or is hearing
    private var isWhole = true        // no more pieces will come
    private var more: CheckedContinuation<Void, Never>?
    private var byApple = false       // the voice engine failed, so the rest comes from the iPhone's own voice
    private var manner = (speed: 1.0, volume: 1.0)
    private var voice = Voice.included[0].id
    private var playing: CheckedContinuation<Bool, Never>?  // waits for the end of one piece
    private let appleSynthesizer = AVSpeechSynthesizer()
    private var uttering: AVSpeechUtterance?
    private var player: AVAudioPlayer?
    private var chime: AVAudioPlayer?
    private var saying = 0            // things said; stopping one must not end the next

    override init() {
        super.init()
        appleSynthesizer.delegate = self
        NotificationCenter.default.addObserver(forName: .AVAudioEngineConfigurationChange, object: nil, queue: .main) { [weak self] note in
            let changed = note.object as? AVAudioEngine
            Task { @MainActor in self?.microphoneChanged(changed) }
        }
    }

    /// "Hey Claude" listens all the time, so it is offered only where that stays on the phone.
    var canWaitForWake: Bool { recognizer?.supportsOnDeviceRecognition == true }

    func requestAuthorization() async -> Bool {
        guard await askForSpeech() else { return false }
        return await AVAudioApplication.requestRecordPermission()
    }

    func setVoice(_ id: String, speed: Double = 1, volume: Double = 1) {
        voice = id
        manner = (speed, volume)
        player?.volume = Float(volume)
    }

    func warmUp() {
        guard voice != Voice.iPhone.id else { return }
        Task { [voice] in await PhoneVoice.shared.warmUp(voice) }
    }

    func setPauseThreshold(_ threshold: TimeInterval) { pauseThreshold = threshold }

    // MARK: - Listening

    /// Listens for a request. If nothing is said within `wait` seconds, gives up.
    func hear(for wait: TimeInterval) {
        // He started before she was done: go on with what he said so far.
        if mode == .minding, isFree, wordsAt.timeIntervalSinceNow > -1.2, TalkOver(hers: recent).strange(heard.text) > 0 {
            let over = TalkOver(hers: recent)
            stopSpeaking()
            return take(over, for: wait)
        }
        stopSpeaking()
        listen(as: .hearing)
        guard mode == .hearing else { return }
        giveUp(after: wait)
    }

    func waitForWake() { listen(as: .waiting) }

    /// Claire is thinking or speaking. Only on the phone itself, like "Hey Claude".
    func mind() {
        guard mode == .paused, engine?.isRunning == true, canWaitForWake else { return }
        mode = .minding
        failures = 0
        startRecognition()
    }

    /// Stops recognizing but leaves the microphone on.
    func pause() {
        endRecognition()
        if mode != .off { mode = .paused }
    }

    func stop() {
        endRecognition()
        stopSpeaking()
        stopEngine()
        mode = .off
        AudioSessionManager.shared.deactivate()
    }

    private func listen(as new: Mode) {
        endRecognition()
        do { try startEngine() } catch {
            stopEngine()
            mode = .off
            onProblem?("The microphone didn't start. \(error.localizedDescription)")
            return
        }
        mode = new
        woke = false
        failures = 0
        startRecognition()
    }

    private func startEngine() throws {
        if engine?.isRunning == true { return }
        stopEngine()
        try AudioSessionManager.shared.configureForVoiceChat(besideMusic: besideMusic)
        // A new engine each time: an old one can keep the sound format of a microphone that is gone.
        let engine = AVAudioEngine()
        let format = engine.inputNode.outputFormat(forBus: 0)
        guard format.channelCount > 0, format.sampleRate > 0 else {
            throw CloudError(message: "It isn't ready yet. Try again.")
        }
        ear.attach(to: engine.inputNode, format: format)
        engine.prepare()
        try engine.start()
        self.engine = engine
    }

    /// Music from the Music app is on, or over. Takes effect when it listens the next time.
    var besideMusic = false {
        didSet { if besideMusic != oldValue, mode != .off { stopEngine() } }
    }

    private func stopEngine() {
        engine?.inputNode.removeTap(onBus: 0)
        engine?.stop()
        engine = nil
    }

    /// The glasses connected or went away: carry on with the microphone that is there now.
    private func microphoneChanged(_ changed: AVAudioEngine?) {
        guard mode != .off, changed === engine else { return }
        restartTimer?.invalidate()
        restartTimer = after(0.5) { [weak self] in
            guard let self, self.mode != .off else { return }
            self.stopEngine()
            switch self.mode {
            case .waiting, .hearing, .minding: self.listen(as: self.mode)
            default: try? self.startEngine()
            }
        }
    }

    private func startRecognition() {
        guard let recognizer, recognizer.isAvailable else {
            retry()
            return
        }
        let request = SFSpeechAudioBufferRecognitionRequest()
        request.shouldReportPartialResults = true
        request.addsPunctuation = true
        request.requiresOnDeviceRecognition = recognizer.supportsOnDeviceRecognition
        request.contextualStrings = ["Hey Claude", "Claude", "Docket", "Brain Tutor"]
        session += 1
        let mine = session
        heard = Heard()
        cutInto = nil
        transcribedText = ""
        ear.set(request)
        task = recognize(recognizer, request) { [weak self] hearing in
            Task { @MainActor in self?.take(hearing, from: mine) }
        }
    }

    private func endRecognition() {
        session += 1
        [pauseTimer, silenceTimer, restartTimer].forEach { $0?.invalidate() }
        ear.set(nil)
        task?.cancel()
        task = nil
        transcribedText = ""
    }

    private func take(_ hearing: Hearing, from session: Int) {
        guard session == self.session else { return }
        if let text = hearing.text, !text.isEmpty {
            failures = 0
            heard.take(text)
            switch mode {
            case .waiting: listenForWake()
            case .minding: listenForCutIn()
            default: updateRequest()
            }
        }
        guard hearing.isFinal || hearing.failed, session == self.session else { return }
        if mode == .hearing, !transcribedText.isEmpty { submit() } else { retry() }
    }

    private func listenForWake() {
        if let rest = VoiceCommands.afterWake(heard.text) {
            woke = true
            mode = .hearing
            transcribedText = rest
            onWake?()
            giveUp(after: 8)
            updateRequest()
            return
        }
        startCleanSoon()
    }

    /// That sentence wasn't for Claude. Start clean after it, so the text never grows.
    private func startCleanSoon() {
        pauseTimer?.invalidate()
        pauseTimer = after(1.5) { [weak self] in
            guard let self, self.mode == .waiting || self.mode == .minding else { return }
            self.endRecognition()
            self.startRecognition()
            self.player?.volume = Float(self.manner.volume)
        }
    }

    // MARK: - Cutting in

    /// What she said lately. Older sentences don't matter: the microphone is never that late.
    private var recent: String { pieces.prefix(begun).suffix(3).map(\.text).joined(separator: " ") }
    private var microphone: String { AVAudioSession.sharedInstance().currentRoute.inputs.first?.portName ?? "" }

    /// Three words of his are enough to stop her. Only through a headset, whose microphone points at his mouth, and only if it
    /// has shown that it doesn't hear her.
    private var isFree: Bool {
        let port = AVAudioSession.sharedInstance().currentRoute.inputs.first?.portType
        return (port == .bluetoothHFP || port == .bluetoothLE) && echo.isClean(microphone)
    }

    private func listenForCutIn() {
        wordsAt = Date()
        let over = TalkOver(hers: recent), freely = isSpeaking && isFree
        if isSpeaking, over.hearsHer(heard.text) { heardHer = true }
        guard over.cutIn(heard.text, freely: freely) != nil else {
            if freely, over.strange(heard.text) > 0 { player?.volume = Float(manner.volume * 0.35) } // it may be him
            return startCleanSoon()
        }
        onCutIn?()
        stopSpeaking()
        take(over, for: 8)
    }

    /// What is being said is a request now.
    private func take(_ over: TalkOver, for wait: TimeInterval) {
        mode = .hearing
        cutInto = over
        giveUp(after: wait)
        updateRequest()
    }

    private func updateRequest() {
        transcribedText = VoiceCommands.afterWake(heard.text) ?? cutInto?.without(heard.text) ?? heard.text
        pauseTimer?.invalidate()
        guard !transcribedText.isEmpty else { return }
        silenceTimer?.invalidate()
        pauseTimer = after(max(0.45, pauseThreshold * VoiceCommands.patience(transcribedText))) { [weak self] in self?.submit() }
    }

    private func submit() {
        let text = transcribedText.trimmingCharacters(in: .whitespacesAndNewlines)
        guard mode == .hearing, !text.isEmpty else { return }
        pause()
        onRequest?(text)
    }

    private func giveUp(after wait: TimeInterval) {
        silenceTimer?.invalidate()
        silenceTimer = after(wait) { [weak self] in
            guard let self, self.mode == .hearing, self.transcribedText.isEmpty else { return }
            self.pause()
            self.onSilence?()
        }
    }

    /// Recognition ends by itself after a long silence, among other reasons. Start it again, slower if it keeps failing.
    private func retry() {
        guard [.waiting, .hearing, .minding].contains(mode) else { return }
        failures += 1
        restartTimer?.invalidate()
        restartTimer = after(min(0.2 * pow(2, Double(failures - 1)), 10)) { [weak self] in
            guard let self, [.waiting, .hearing, .minding].contains(self.mode) else { return }
            self.startRecognition()
        }
    }

    private func after(_ seconds: TimeInterval, _ work: @escaping @MainActor () -> Void) -> Timer {
        Timer.scheduledTimer(withTimeInterval: seconds, repeats: false) { _ in Task { @MainActor in work() } }
    }

    // MARK: - Speaking

    func play(_ sound: Chime) {
        guard mode != .off else { return }
        chime = try? AVAudioPlayer(data: sound.wav)
        chime?.play()
    }

    func speak(_ text: String) {
        begin()
        add(text)
        end()
    }

    /// An answer that is still being written: `add` each part as it comes, and `end` after the last one.
    func begin() {
        stopSpeaking()
        if engine == nil { AudioSessionManager.shared.configureForPlayback() }
        isSpeaking = true
        isWhole = false
        byApple = voice == Voice.iPhone.id || !PhoneVoice.isIncluded
        mind()
        Task { [saying] in await sayAll(turn: saying) }
    }

    func add(_ text: String) {
        guard isSpeaking, !isWhole, text.contains(where: { $0.isLetter || $0.isNumber }) else { return }
        var new = PhoneVoice.pieces(text)
        if pieces.isEmpty, !byApple { new = PhoneVoice.opening(new[0], pace: PhoneVoice.pace) + new.dropFirst() }
        pieces += new.map { Piece(text: $0) }
        make(upTo: begun + 1)
        wakeSpeaker()
    }

    func end() {
        isWhole = true
        wakeSpeaker()
    }

    /// What he has heard of this answer, including the piece being said now.
    var spoken: String { pieces.prefix(begun).map(\.text).joined(separator: " ") }
    /// He has heard all of it, or is hearing the last piece.
    var isAtEnd: Bool { isWhole && begun == pieces.count }

    private func wakeSpeaker() {
        more?.resume()
        more = nil
    }

    /// Turns pieces into sound ahead of time: the one being said and the one after it.
    private func make(upTo last: Int) {
        guard !byApple else { return }
        for i in pieces.indices where i >= begun - 1 && i <= last && pieces[i].audio == nil {
            let text = pieces[i].text
            pieces[i].audio = Task { [voice, manner] in try await PhoneVoice.shared.wav(text, voice: voice, speed: manner.speed) }
        }
    }

    /// Says the pieces one after another. The next one is made while one plays, so there is no gap.
    private func sayAll(turn: Int) async {
        while turn == saying {
            guard begun < pieces.count else {
                if isWhole { return finishedSpeaking() }
                if begun > 0 { onGap?(true) }
                await withCheckedContinuation { more = $0 }
                continue
            }
            let i = begun, text = pieces[i].text
            make(upTo: i + 1)
            let audio = byApple ? nil : try? await pieces[i].audio?.value
            guard turn == saying else { return }
            if i > 0 { onGap?(false) }
            begun = i + 1
            heardHer = false
            if let audio, await play(audio) { noteEcho(text); continue }
            guard turn == saying else { return }
            byApple = true
            await speakWithApple(text)
        }
    }

    private func noteEcho(_ text: String) {
        guard mode == .minding, text.split(separator: " ").count >= 5 else { return }
        echo.add(microphone, heardHer: heardHer)
    }

    /// False if it couldn't play or was stopped.
    private func play(_ audio: Data) async -> Bool {
        guard let player = try? AVAudioPlayer(data: audio) else { return false }
        player.delegate = self
        player.volume = Float(manner.volume)
        self.player = player
        return await withCheckedContinuation { done in
            playing = done
            if !player.play() { endPiece(false) }
        }
    }

    private func endPiece(_ finished: Bool) {
        playing?.resume(returning: finished)
        playing = nil
    }

    /// Says something with the chosen voice, and passes on what is wrong with it, if anything.
    func tryVoice(_ text: String) async throws {
        if voice != Voice.iPhone.id { _ = try await PhoneVoice.shared.wav("Hello there.", voice: voice) }
        speak(text)
    }

    func stopSpeaking() {
        saying += 1
        player?.stop()
        player = nil
        pieces.forEach { $0.audio?.cancel() }
        pieces = []
        begun = 0
        isWhole = true
        wakeSpeaker()
        endPiece(false)
        appleSynthesizer.stopSpeaking(at: .immediate)
        isSpeaking = false
    }

    private func speakWithApple(_ text: String) async {
        let utterance = AVSpeechUtterance(string: text)
        utterance.volume = Float(manner.volume)
        utterance.rate = min(AVSpeechUtteranceMaximumSpeechRate, AVSpeechUtteranceDefaultSpeechRate * Float(manner.speed))
        let english = AVSpeechSynthesisVoice.speechVoices().filter { $0.language == "en-US" }
        utterance.voice = english.first { $0.quality == .premium } ?? english.first { $0.quality == .enhanced } ?? AVSpeechSynthesisVoice(language: "en-US")
        _ = await withCheckedContinuation { done in
            playing = done
            uttering = utterance
            appleSynthesizer.speak(utterance)
        }
    }

    private func finishedSpeaking() {
        guard isSpeaking else { return }
        isSpeaking = false
        onSpeechFinished?()
    }
}

extension SpeechManager: AVSpeechSynthesizerDelegate, AVAudioPlayerDelegate {
    nonisolated func speechSynthesizer(_ synthesizer: AVSpeechSynthesizer, didFinish utterance: AVSpeechUtterance) {
        let ended = ObjectIdentifier(utterance)
        Task { @MainActor in if let now = self.uttering, ObjectIdentifier(now) == ended { self.endPiece(true) } }
    }

    nonisolated func audioPlayerDidFinishPlaying(_ player: AVAudioPlayer, successfully flag: Bool) {
        let ended = ObjectIdentifier(player)
        Task { @MainActor in if let now = self.player, ObjectIdentifier(now) == ended { self.endPiece(true) } }
    }
}
