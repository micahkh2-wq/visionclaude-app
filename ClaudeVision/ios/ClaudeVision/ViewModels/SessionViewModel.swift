import AVFoundation
import CallKit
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
    private let hands: Hands
    private let taps = GlassesTaps()
    private let calls = CXCallObserver()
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

    /// A question Claire is working on. He can cut in from the moment it is asked.
    private struct Asking {
        let text: String
        var image: Data?
        var said = "" // the part of her answer that is here already
    }

    private var asking: Asking?
    private var turn = 0                       // requests so far: one he cut short has a number that isn't the newest
    private var isSayingTurn = false           // the last turn is being read out
    private var afterwards: [PhoneAction] = [] // once she has said her answer
    private var musicSince = Date.distantPast
    private static let stopped = "[He stopped me here.]"

    init(cloud: Cloud = .shared, outbox: PictureOutbox = .shared, glasses: Glasses? = nil, speech: SpeechManager? = nil, bell: Bell = PhoneBell(), updater: UpdateStarter? = nil, news: ChangeNews? = nil, texts: PhoneTexts? = nil, hands: Hands? = nil,
         place: @escaping () async -> String? = { await Whereabouts.shared.place() }) {
        self.cloud = cloud
        self.outbox = outbox
        self.bell = bell
        self.texts = texts ?? .shared
        self.hands = hands ?? .shared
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
        speechManager.setVoice(config.voice, speed: config.speed, volume: config.volume)
        speechManager.setPauseThreshold(config.speechPauseThreshold)
    }

    private func bind() {
        speechManager.$transcribedText.assign(to: &$currentTranscription)
        speechManager.onWake = { [weak self] in
            MusicPlayer.shared.hush()
            self?.speechManager.play(.listening)
            self?.state = .listening
            self?.cloud.wakeUp()
        }
        speechManager.onCutIn = { [weak self] in
            self?.cutShort()
            self?.state = .listening
        }
        speechManager.onGap = { [weak self] waits in
            guard let self, self.asking != nil else { return }
            self.state = waits ? .thinking : .speaking
        }
        hands.lastPicture = { [weak self] in self?.lastPicture?.jpeg }
        hands.changeVoice = { [weak self] speed, volume in
            guard let self else { return }
            if let speed { self.config.speed = min(1.6, max(0.6, speed)) }
            if let volume { self.config.volume = min(1, max(0.2, volume)) }
        }
        hands.besideMusic = { [weak self] in self?.listenBesideMusic() }
        speechManager.onRequest = { [weak self] text in Task { await self?.handle(text) } }
        speechManager.onSilence = { [weak self] in self?.settle() }
        speechManager.onSpeechFinished = { [weak self] in
            guard let self, self.state == .speaking else { return }
            self.isSayingTurn = false
            self.taps.show(speaking: false)
            if !self.afterwards.isEmpty { return self.settleAndFinish() }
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
                Task { await self.wasThatMusic() }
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
        if !speechAllowed { errorMessage = "Allow Microphone and Speech Recognition for Sidekick in iPhone Settings." }
        speechManager.warmUp()
        glasses.start()
        taps.start(one: { [weak self] in self?.tapped() ?? false }, quiet: { [weak self] in self?.speechManager.isSpeaking == true && self?.tapped() == true }, two: { [weak self] in self?.sayAgain() ?? false })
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
        // It may end in a question, such as whether to send a text. A yes then counts only if he could hear it: see `cutShort`.
        if config.muted != true {
            remember("[He said nothing. You spoke up by yourself.]", nil, item.text)
            isSayingTurn = true
        }
        await news.show(item, sound: config.muted == true)
        return 5
    }

    /// Says something nobody is waiting for, as soon as nothing else is going on. Not any more after two minutes.
    private func announce(_ text: String) {
        Task { [weak self] in
            for _ in 0..<120 {
                guard let self else { return }
                if [.idle, .waiting].contains(self.state), !self.isProcessing, !self.onCall, !self.speechManager.isSpeaking {
                    self.speechManager.pause()
                    return self.say(text)
                }
                try? await Task.sleep(for: .seconds(1))
            }
        }
    }

    // MARK: - Music

    /// Music and "Hey Claude" at once: see AudioSessionManager.
    private func listenBesideMusic() {
        guard !speechManager.besideMusic else { return }
        musicSince = Date()
        speechManager.besideMusic = true
        settle()
        Task { [weak self] in // back to the glasses' microphone when it is over
            while let self, self.speechManager.besideMusic {
                try? await Task.sleep(for: .seconds(15))
                if self.state == .waiting, self.isMusicOver { self.settle() }
            }
        }
    }

    private var isMusicOver: Bool { musicSince.timeIntervalSinceNow < -10 && !MusicPlayer.shared.isOn && !AVAudioSession.sharedInstance().isOtherAudioPlaying }

    /// Something took the sound away. If it is music and not a call, listen beside it instead of going deaf.
    private func wasThatMusic() async {
        try? await Task.sleep(for: .seconds(1))
        guard onCall, isPaired, !isProcessing, config.handsFree, !calls.calls.contains(where: { !$0.hasEnded }), AVAudioSession.sharedInstance().isOtherAudioPlaying else { return }
        let before = errorMessage
        speechManager.besideMusic = false
        listenBesideMusic()
        if speechManager.mode == .off { errorMessage = before } // iOS said no: as it was before
    }

    // MARK: - Taps on the glasses

    /// One tap: stop her and listen, or listen.
    private func tapped() -> Bool {
        guard isPaired, speechAllowed, !onCall, asking != nil || !isProcessing else { return false }
        if state == .listening { settle() } else { interruptSpeaking() }
        return true
    }

    /// Two taps: the last answer again.
    private func sayAgain() -> Bool {
        guard isPaired, !isProcessing, !onCall, state != .listening, let last = transcript.last(where: { $0.role == .assistant }) else { return false }
        speechManager.stopSpeaking()
        speechManager.pause()
        state = .speaking
        speechManager.speak(last.text)
        return true
    }

    /// Something may have waited for him to open the app: a call, a map.
    func cameBack() {
        Task {
            try? await Task.sleep(for: .milliseconds(500)) // until iOS counts the app as being on screen
            do { try await hands.screen.opened() } catch { announce(error.localizedDescription) }
        }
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
        if state == .listening { settle() } else { interruptSpeaking() }
    }

    func interruptSpeaking() {
        cutShort()
        listen(for: 12)
    }

    /// Muted from the watch while a reply was being read.
    func stopTalking() {
        cutShort()
        settle()
    }

    /// He can ask something else now: nothing is going on that has to be finished first.
    var isFree: Bool { !isProcessing || asking != nil }

    /// He stops her, or asks something new. She says no more of this answer. The cloud still finishes its work, because half
    /// a change would be worse. Later questions go by what he has heard: a yes can't be about something he never heard.
    private func cutShort() {
        afterwards = []
        let heard = [speechManager.spoken, Self.stopped].filter { !$0.isEmpty }.joined(separator: " ")
        if let asking {
            turn += 1
            isProcessing = false
            self.asking = nil
            remember(asking.text, asking.image, heard)
        } else if isSayingTurn, !speechManager.isAtEnd, turns.last?.role == .assistant {
            turns[turns.count - 1] = Turn(role: .assistant, text: heard)
        }
        isSayingTurn = false
        speechManager.stopSpeaking()
    }

    private func remember(_ text: String, _ image: Data?, _ reply: String) {
        turns += [Turn(role: .user, text: text, image: image), Turn(role: .assistant, text: reply)]
        turns = Array(turns.suffix(8))
        lastTurn = Date()
    }

    private func listen(for seconds: TimeInterval) {
        guard isPaired, speechAllowed, !isProcessing else { return }
        MusicPlayer.shared.hush()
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
            if speechManager.besideMusic, isMusicOver { speechManager.besideMusic = false }
            speechManager.waitForWake()
            MusicPlayer.shared.goOn()
            guard speechManager.mode == .waiting else { return }
            state = .waiting
            onCall = false // the microphone works again
            updateMicrophone()
        } else {
            speechManager.stop()
            MusicPlayer.shared.goOn()
            state = .idle
        }
    }

    /// Her answer is out. Now what has to come after it, such as opening Maps.
    private func settleAndFinish() {
        let actions = afterwards
        afterwards = []
        settle()
        Task { do { try await carryOut(actions) } catch { announce(error.localizedDescription) } }
    }

    private func carryOut(_ actions: [PhoneAction]) async throws {
        for case .hand(let name, let input) in actions { try await hands.hands[name]?.run(input) }
    }

    // MARK: - Requests

    func sendText(_ text: String) async {
        cutShort()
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
        turn += 1
        let mine = turn
        // Time to finish if the phone locks halfway.
        let background = UIApplication.shared.beginBackgroundTask()
        defer {
            if mine == turn { isProcessing = false } // otherwise he cut in, and the next one may be at work
            UIApplication.shared.endBackgroundTask(background)
        }

        switch VoiceCommands.parse(text) {
        case .cancel:
            isProcessing = false
            settle()
        case .hold:
            isProcessing = false
            listen(for: 12)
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
            await ask(text, picture: picture, docket: docket, as: mine)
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

    private func ask(_ text: String, picture: Bool, docket: Bool, as mine: Int) async {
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
        speechManager.mind() // he can still stop it
        asking = Asking(text: text, image: image)
        let asked = Date()
        var actions: [PhoneAction] = []
        do {
            let history = Array(turns.suffix(8)), where_ = Whereabouts.matters(text) ? await place() : nil
            var found = await hands.ahead(of: text), done: [String] = [], before = "", answer: Answer
            while true {
                guard mine == turn else { return }
                let shown = found.compactMap(\.picture).last ?? image
                asking?.image = shown
                // One picture at most goes to Claude with what was said before: the newest.
                var past = history
                let newest = shown == nil ? past.lastIndex { $0.image != nil } : nil
                for i in past.indices where i != newest { past[i].image = nil }
                answer = try await cloud.ask(text, image: shown, history: past, style: style, canText: texts.isReady, place: where_,
                                             hands: hands.can, found: found.map(\.json), done: done,
                                             say: config.muted == true ? nil : { [weak self] in self?.hear($0, of: mine) })
                actions += answer.actions
                let looks = answer.actions.compactMap { if case .look(let what) = $0 { return what } else { return nil } }
                guard mine == turn, !looks.isEmpty, done.count < 12, found.count < 6 else { break }
                // She needs something from the phone: the same question again, with that.
                done += answer.did
                before = asking?.said ?? ""
                found += await hands.find(looks)
            }
            guard mine == turn else { return await finishQuietly(actions, asked: asked) }

            // Claude answered before the phone did its part, so if that fails, say so as well.
            var problem: String?
            do {
                try await bell.perform(actions, asked: asked)
                for case .text(let to, let message) in actions { try await texts.send(to: to, message) }
                try await carryOut(actions.filter { !isLate($0) })
            } catch {
                speechManager.play(.problem)
                problem = error.localizedDescription
            }
            for case .update(let build) in actions { await updater.want(build) } // starts when the answer has been said
            if answer.sentChange {
                news.expect()
                watchForNews()
            }
            guard mine == turn else { return } // he cut in meanwhile
            if problem == nil { afterwards = actions.filter(isLate) }
            finish(rest: problem ?? answer.rest, whole: problem ?? [before, answer.reply].filter { !$0.isEmpty }.joined(separator: " "), isProblem: problem != nil)
        } catch {
            guard mine == turn else { return }
            if asking?.said.isEmpty != false {
                asking = nil
                return fail(error)
            }
            speechManager.play(.problem)
            if (error as? CloudError)?.isNotPaired == true { note(error) }
            finish(rest: error.localizedDescription, whole: error.localizedDescription, isProblem: true)
        }
    }

    private func isLate(_ action: PhoneAction) -> Bool {
        if case .hand(let name, _) = action { return hands.hands[name]?.late == true }
        return false
    }

    /// One sentence of an answer that is still being written.
    private func hear(_ words: String, of mine: Int) {
        guard mine == turn, asking != nil else { return }
        let said = asking?.said ?? ""
        asking?.said = said.isEmpty ? words : said + " " + words
        if said.isEmpty {
            speechManager.begin()
            taps.show(speaking: true)
        }
        showAnswer(asking?.said ?? "", first: said.isEmpty)
        state = .speaking
        speechManager.add(words)
    }

    /// It grows while she says it.
    private func showAnswer(_ text: String, first: Bool) {
        if first || transcript.last?.role != .assistant { show(.assistant, text) } else { transcript[transcript.count - 1].text = text }
    }

    /// The end of an answer. `rest` is what he hasn't heard of it. A problem comes after what was said already.
    private func finish(rest: String, whole: String, isProblem: Bool) {
        guard let asking else { return }
        let all = isProblem ? [asking.said, whole].filter { !$0.isEmpty }.joined(separator: " ") : whole
        remember(asking.text, asking.image, all)
        self.asking = nil
        isProcessing = false
        guard !asking.said.isEmpty else {
            say(all)
            isSayingTurn = true
            return
        }
        showAnswer(all, first: false)
        isSayingTurn = true
        state = .speaking
        speechManager.add(rest)
        speechManager.end()
    }

    /// He stopped her before this came. Timers and the like are set all the same, as she may have said so. Nothing goes to
    /// another person any more, and he hears that.
    private func finishQuietly(_ actions: [PhoneAction], asked: Date) async {
        do {
            try await bell.perform(actions, asked: asked)
            try await carryOut(actions.filter { !$0.needsHisEar })
        } catch { announce(error.localizedDescription) }
        for case .text(let to, _) in actions { announce("You stopped me, so I didn't send the text to \(to).") }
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
        isSayingTurn = false
        if config.muted == true { return !afterwards.isEmpty ? settleAndFinish() : updater.isReady ? settleAndUpdate() : settle() }
        state = .speaking
        taps.show(speaking: true)
        speechManager.speak(text)
    }

    private func show(_ role: TranscriptMessage.Role, _ text: String) { transcript.append(TranscriptMessage(role: role, text: text)) }

    func resetConversation() {
        transcript.removeAll()
        turns.removeAll()
        errorMessage = nil
    }
}
