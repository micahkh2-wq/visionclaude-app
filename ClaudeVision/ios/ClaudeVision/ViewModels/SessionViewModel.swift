import AVFoundation
import Combine
import Network
import UIKit

enum SessionState: String {
    case disconnected = "Not paired"
    case idle = "Ready"
    case waiting = "Say \u{201C}Hey Claude\u{201D}"
    case listening = "Listening"
    case looking = "Taking a picture"
    case thinking = "Thinking"
    case speaking = "Speaking"
}

/// Runs the conversation: hear a request, take a picture if it needs one, ask Claude, say the answer, listen again.
@MainActor
class SessionViewModel: ObservableObject {
    @Published var state: SessionState = .disconnected
    @Published var transcript: [TranscriptMessage] = []
    @Published var currentTranscription = ""
    @Published var errorMessage: String?
    @Published private(set) var isPaired: Bool
    @Published private(set) var hasClaudeKey: Bool?
    @Published private(set) var isProcessing = false
    @Published private(set) var picturesWaiting = 0
    @Published private(set) var ownVoices = VoiceFiles().all()

    @Published var config: ClaudeConfig {
        didSet {
            applyConfig()
            config.save()
            if config.handsFree != oldValue.handsFree, [.idle, .waiting].contains(state) { settle() }
        }
    }

    // Microphone in use. For sound, glasses are an ordinary Bluetooth headset.
    @Published private(set) var isUsingBluetoothMic = false
    @Published private(set) var microphoneName = "iPhone"

    let modeManager = ModeManager()
    let speechManager: SpeechManager
    let glasses: Glasses

    private let cloud: Cloud
    private let outbox: PictureOutbox
    private let bell: Bell
    private let texts: PhoneTexts
    private let place: () async -> String?
    private let updater: UpdateStarter
    private let news: ChangeNews
    private var newsWatch: Task<Void, Never>?
    private var onCall = false
    private var updateStarted = Date.distantPast
    private var replacedAt = Date.distantPast
    private let network = NWPathMonitor()
    private var cancellables = Set<AnyCancellable>()
    private var speechAllowed = false
    private var turns: [Turn] = []
    private var lastTurn = Date.distantPast
    private var lastPicture: (jpeg: Data, at: Date)?

    init(cloud: Cloud = .shared, outbox: PictureOutbox = .shared, glasses: Glasses? = nil, speech: SpeechManager? = nil, bell: Bell = PhoneBell(), updater: UpdateStarter? = nil, news: ChangeNews? = nil, texts: PhoneTexts? = nil,
         place: @escaping () async -> String? = { await Whereabouts.shared.place() }) {
        self.cloud = cloud
        self.outbox = outbox
        self.bell = bell
        self.texts = texts ?? .shared
        self.place = place
        self.updater = updater ?? UpdateStarter()
        self.news = news ?? ChangeNews(cloud: cloud)
        self.glasses = glasses ?? .shared
        self.speechManager = speech ?? SpeechManager()
        config = ClaudeConfig.load()
        isPaired = cloud.isPaired
        state = isPaired ? .idle : .disconnected
        applyConfig()
        bind()
    }

    private func applyConfig() {
        speechManager.setVoice(config.voice)
        speechManager.setPauseThreshold(config.speechPauseThreshold)
    }

    private func bind() {
        speechManager.$transcribedText.assign(to: &$currentTranscription)
        speechManager.onWake = { [weak self] in
            self?.speechManager.play(.listening)
            self?.state = .listening
            self?.cloud.wakeUp()
        }
        speechManager.onRequest = { [weak self] text in Task { await self?.handle(text) } }
        speechManager.onSilence = { [weak self] in self?.settle() }
        speechManager.onSpeechFinished = { [weak self] in
            guard let self, self.state == .speaking else { return }
            if self.isMakingWay { return self.settle() }
            if self.updater.isReady { return self.settleAndUpdate() }
            guard self.speechAllowed else {
                self.state = .idle
                return
            }
            self.listen(for: self.config.handsFree ? 6 : 12) // room for a follow-up or a correction
        }
        speechManager.onProblem = { [weak self] problem in
            self?.errorMessage = problem
            self?.state = .idle
        }
        glasses.onVoiceLaunch = { [weak self] in
            guard let self, self.isPaired, !self.isProcessing else { return }
            self.listen(for: 10)
        }
        // Settings and the mode bar show these objects' values, so pass their changes on.
        glasses.objectWillChange.merge(with: modeManager.objectWillChange)
            .sink { [weak self] in self?.objectWillChange.send() }
            .store(in: &cancellables)

        let center = NotificationCenter.default
        center.publisher(for: AVAudioSession.routeChangeNotification).receive(on: RunLoop.main)
            .sink { [weak self] _ in self?.updateMicrophone() }.store(in: &cancellables)
        center.publisher(for: .audioInterruptionBegan).receive(on: RunLoop.main)
            .sink { [weak self] _ in // a phone call, for example
                guard let self else { return }
                self.onCall = true
                self.speechManager.stop()
                if self.isPaired, !self.isProcessing { self.state = .idle }
            }.store(in: &cancellables)
        center.publisher(for: .audioInterruptionEnded).receive(on: RunLoop.main)
            .sink { [weak self] _ in
                self?.onCall = false
                self?.resume()
            }.store(in: &cancellables)
    }

    // MARK: - Starting

    func start() async {
        speechAllowed = await speechManager.requestAuthorization()
        if !speechAllowed { errorMessage = "Allow Microphone and Speech Recognition for VisionClaude in iPhone Settings." }
        speechManager.warmUp()
        glasses.start()
        WatchLink.shared.model = self
        UpdateSignals.shared.start { [weak self] in self?.heardFromSideStore($0) }
        network.pathUpdateHandler = { [weak self] path in
            guard path.status == .satisfied else { return }
            Task { @MainActor in await self?.sendPictures() }
        }
        network.start(queue: .global(qos: .utility))
        await checkCloud()
        resume()
        await startWaitingUpdate()
        await bell.prepare()
        Whereabouts.shared.prepare()
        watchForNews()
    }

    // MARK: - News about changes he asked for

    /// Looks now, and from then on every minute while a change is being worked on, otherwise every ten.
    func watchForNews() {
        newsWatch?.cancel()
        newsWatch = Task { [weak self] in
            while !Task.isCancelled {
                guard let wait = await self?.tellNews() else { return }
                try? await Task.sleep(for: .seconds(wait))
            }
        }
    }

    /// Reads out one piece of news, if there is any and nothing else is going on. Returns the seconds until the next look.
    func tellNews() async -> Double {
        guard isPaired else { return 600 }
        if news.unheard.isEmpty { try? await news.check() }
        guard !news.unheard.isEmpty else { return news.isWaiting ? 60 : 600 }
        guard !isMakingWay, [.idle, .waiting].contains(state), !isProcessing, !onCall, !speechManager.isSpeaking, let item = news.next() else { return 5 }
        speechManager.pause() // or it would hear itself
        speechManager.play(.done)
        say(item.text)
        await news.show(item, sound: config.muted == true)
        return 5
    }

    /// Coming back to the app, or after a call: listen for "Hey Claude" again unless something is going on.
    func resume() {
        guard isPaired, !isProcessing, speechManager.mode == .off, !speechManager.isSpeaking else { return }
        settle()
    }

    /// He opened the app, perhaps from the notification about an update he asked for. If an answer is being read, the
    /// update starts after that instead.
    func startWaitingUpdate() async {
        try? await Task.sleep(for: .milliseconds(500)) // until iOS counts the app as being on screen
        guard updater.isReady, !isProcessing, !speechManager.isSpeaking else { return }
        settleAndUpdate()
    }

    private func settleAndUpdate() {
        settle()
        Task { do { try await updater.startIfWaiting() } catch { note(error) } }
    }

    /// iOS waits to replace an app for as long as that app is in use, and a microphone that is on counts as use. So while
    /// an update is being installed, the app listens only when it is on screen.
    private var isMakingWay: Bool { isBeingReplaced || updateStarted.timeIntervalSinceNow > -600 && !updater.isOnScreen() }

    /// SideStore said that it is about to replace the app, so on screen too it doesn't listen any more.
    private var isBeingReplaced: Bool { replacedAt.timeIntervalSinceNow > -300 }

    /// SideStore installs new versions by itself. Answers what it asks before that: see `UpdateSignals`.
    func heardFromSideStore(_ word: String) -> String? {
        switch word {
        case "ping": return "here"
        case "prepare":
            guard ![.listening, .looking, .thinking, .speaking].contains(state), !isProcessing, !onCall, !speechManager.isSpeaking else { return "busy" }
            replacedAt = Date()
            speechManager.stop()
            if isPaired { state = .idle }
            Task { [weak self] in // in case it is never replaced
                try? await Task.sleep(for: .seconds(301))
                self?.resume()
            }
            return "ready"
        case "cancel":
            guard isBeingReplaced else { return nil }
            replacedAt = .distantPast
            resume()
            return nil
        default: return nil
        }
    }

    /// The shortcut has the link to a new version and is about to have it installed.
    func makeWayForUpdate() {
        updateStarted = Date()
        wentAway()
    }

    /// Off the screen. Normally it keeps listening there.
    func wentAway() {
        guard isMakingWay else { return }
        speechManager.stop()
        if isPaired, !isProcessing { state = .idle }
    }

    func checkCloud() async {
        isPaired = cloud.isPaired
        guard isPaired else {
            state = .disconnected
            return
        }
        do { hasClaudeKey = try await cloud.hasClaudeKey() } catch { note(error) }
    }

    func pair(code: String) async throws {
        try await cloud.pair(code: code)
        isPaired = true
        state = .idle
        await checkCloud()
        resume()
    }

    func unpair() {
        cloud.unpair()
        isPaired = false
        hasClaudeKey = nil
        speechManager.stop()
        state = .disconnected
    }

    func saveClaudeKey(_ key: String) async throws {
        try await cloud.saveClaudeKey(key)
        hasClaudeKey = true
    }

    private func note(_ error: Error) {
        errorMessage = error.localizedDescription
        if (error as? CloudError)?.isNotPaired == true { unpair() }
    }

    private func updateMicrophone() {
        let input = AVAudioSession.sharedInstance().currentRoute.inputs.first
        isUsingBluetoothMic = input?.portType == .bluetoothHFP || input?.portType == .bluetoothLE
        microphoneName = isUsingBluetoothMic ? (input?.portName ?? "Bluetooth") : "iPhone"
    }

    // MARK: - Listening

    func toggleListening() {
        if state == .listening { settle() } else { listen(for: 12) }
    }

    func interruptSpeaking() { listen(for: 12) }

    /// Muted from the watch while a reply was being read.
    func stopTalking() { settle() }

    private func listen(for seconds: TimeInterval) {
        guard isPaired, speechAllowed, !isProcessing else { return }
        speechManager.hear(for: seconds)
        guard speechManager.mode == .hearing else { return }
        errorMessage = nil
        state = .listening
        speechManager.play(.listening)
        cloud.wakeUp()
        updateMicrophone()
    }

    /// Nothing going on: wait for "Hey Claude", or turn the microphone off.
    private func settle() {
        guard isPaired else {
            state = .disconnected
            return
        }
        if config.handsFree, speechAllowed, speechManager.canWaitForWake, !isMakingWay {
            speechManager.stopSpeaking()
            speechManager.waitForWake()
            guard speechManager.mode == .waiting else { return }
            state = .waiting
            onCall = false // the microphone works again
            updateMicrophone()
        } else {
            speechManager.stop()
            state = .idle
        }
    }

    // MARK: - Requests

    func sendText(_ text: String) async {
        speechManager.stopSpeaking()
        speechManager.pause()
        await handle(text)
    }

    func handle(_ said: String) async {
        let text = said.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty, !isProcessing else { return }
        guard isPaired else {
            errorMessage = "Pair this phone with Docket first, in Settings."
            return
        }
        isProcessing = true
        errorMessage = nil
        // Time to finish if the phone locks halfway.
        let background = UIApplication.shared.beginBackgroundTask()
        defer {
            isProcessing = false
            UIApplication.shared.endBackgroundTask(background)
        }

        switch VoiceCommands.parse(text) {
        case .cancel:
            isProcessing = false
            settle()
        case .pictureToDocket:
            show(.user, text)
            do { await pictureToDocket(try await takePicture()) } catch { fail(error) }
        case .lastPictureToDocket:
            show(.user, text)
            if let last = lastPicture, last.at.timeIntervalSinceNow > -600 { await pictureToDocket(last.jpeg) } else {
                do { await pictureToDocket(try await takePicture()) } catch { fail(error) }
            }
        case .ask(let picture, let docket):
            show(.user, text)
            await ask(text, picture: picture, docket: docket)
        }
    }

    /// The picture button, and "Send a test picture" in Settings.
    func pictureButton() async { await sendText("Take a picture") }

    private func takePicture() async throws -> Data {
        state = .looking
        let raw = try await glasses.takePicture()
        guard let jpeg = Pictures.jpeg(from: raw, side: 2000) else { throw GlassesProblem.failed("The picture was damaged on the way.") }
        speechManager.play(.picture)
        lastPicture = (jpeg, Date())
        return jpeg
    }

    private func pictureToDocket(_ jpeg: Data) async {
        do { try await outbox.add(jpeg) } catch { return fail(error) }
        state = .thinking
        let report = await sendPictures()
        if let problem = report.problem {
            say(report.waiting > 0 ? "I have the picture, but it isn't in Docket yet. \(problem) I'll keep trying." : problem)
        } else {
            say("It's in Docket.")
        }
    }

    @discardableResult
    private func sendPictures() async -> PictureOutbox.Report {
        guard isPaired else { return .init() }
        let report = await outbox.send()
        picturesWaiting = report.waiting
        return report
    }

    private func ask(_ text: String, picture: Bool, docket: Bool) async {
        var image: Data?
        var style = modeManager.activeMode.id == VisionMode.general.id ? "" : modeManager.activeMode.systemPrompt + " "
        if picture, glasses.isRegistered || docket {
            do {
                let jpeg = try await takePicture()
                image = Pictures.jpeg(from: jpeg, side: 1568, quality: 0.75)
                if docket {
                    try await outbox.add(jpeg)
                    Task { await sendPictures() }
                }
            } catch { return fail(error) }
        } else if picture {
            style += "The glasses camera isn't connected to the app yet, so there is no picture. "
        } else {
            style += "No picture came with this. If he is asking about something in front of him, tell him to say \u{201C}look at this\u{201D} and ask again. "
        }

        if lastTurn.timeIntervalSinceNow < -1800 { turns.removeAll() } // a new conversation
        state = .thinking
        let asked = Date()
        do {
            var history = Array(turns.suffix(8))
            // One picture at most goes back to Claude: the newest.
            let newest = image == nil ? history.lastIndex { $0.image != nil } : nil
            for i in history.indices where i != newest { history[i].image = nil }
            let answer = try await cloud.ask(text, image: image, history: history, style: style, canText: texts.isReady,
                                             place: Whereabouts.matters(text) ? await place() : nil)
            var reply = answer.reply
            // Claude answered before the phone did its part, so if that fails, say so instead.
            do {
                try await bell.perform(answer.actions, asked: asked)
                for case .text(let to, let message) in answer.actions { try await texts.send(to: to, message) }
            } catch {
                speechManager.play(.problem)
                reply = error.localizedDescription
            }
            for case .update(let build) in answer.actions { await updater.want(build) } // starts when the answer has been said
            turns += [Turn(role: .user, text: text, image: image), Turn(role: .assistant, text: reply)]
            turns = Array(turns.suffix(8))
            lastTurn = Date()
            say(reply)
            if answer.sentChange {
                news.expect()
                watchForNews()
            }
        } catch { fail(error) }
    }

    /// Puts in a voice file and starts using it.
    func addVoice(_ file: URL) async throws {
        let voice = try VoiceFiles().add(file)
        await PhoneVoice.shared.forget()
        ownVoices = VoiceFiles().all()
        config.voice = voice.id
    }

    func removeVoice(_ voice: Voice) {
        VoiceFiles().remove(voice)
        ownVoices = VoiceFiles().all()
        if config.voice == voice.id { config.voice = Voice.included[0].id }
    }

    /// "Play a test" in Settings.
    func testVoice() async throws {
        guard !isProcessing else { return }
        speechManager.pause()
        state = .speaking
        do { try await speechManager.tryVoice("Hey, it's me. This is how I'll sound from now on.") } catch {
            settle()
            throw error
        }
    }

    private func fail(_ error: Error) {
        speechManager.play(.problem)
        if (error as? CloudError)?.isNotPaired == true { return note(error) }
        say(error.localizedDescription)
    }

    private func say(_ text: String) {
        show(.assistant, text)
        if config.muted == true { return updater.isReady ? settleAndUpdate() : settle() }
        state = .speaking
        speechManager.speak(text)
    }

    private func show(_ role: TranscriptMessage.Role, _ text: String) { transcript.append(TranscriptMessage(role: role, text: text)) }

    func resetConversation() {
        transcript.removeAll()
        turns.removeAll()
        errorMessage = nil
    }
}
