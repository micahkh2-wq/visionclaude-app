import Foundation
import MWDATCamera
import MWDATCore

/// Why there is no picture, in words that can be read aloud.
enum GlassesProblem: LocalizedError, Equatable {
    case notSetUp, notNearby, notWorn, noPermission, busy, tooSlow, tooHot, lowBattery, updateNeeded
    case failed(String)

    var errorDescription: String? {
        switch self {
        case .notSetUp: return "The glasses camera isn't connected yet. Open Settings in the app and tap Connect glasses."
        case .notNearby: return "I can't reach your glasses. Put them on and try again."
        case .notWorn: return "Put your glasses on first, then ask again."
        case .noPermission: return "The app isn't allowed to use the glasses camera yet. Allow it in the app's settings."
        case .busy: return "I'm still taking the last picture."
        case .tooSlow: return "The picture didn't come through in time. Try again."
        case .tooHot: return "Your glasses are too hot to take a picture."
        case .lowBattery: return "Your glasses' battery is too low to take a picture."
        case .updateNeeded: return "Your glasses need an update in the Meta AI app before I can use the camera."
        case .failed(let why): return "The glasses couldn't take the picture. \(why)"
        }
    }

    init(_ error: Error) {
        switch error {
        case let e as GlassesProblem: self = e
        case let e as DeviceSessionError:
            switch e {
            case .noEligibleDevice: self = .notNearby
            case .deviceNotWorn: self = .notWorn
            case .notRegistered: self = .notSetUp
            case .thermalCritical, .thermalEmergency: self = .tooHot
            case .batteryCritical, .peakPowerShutdown: self = .lowBattery
            case .datAppOnTheGlassesUpdateRequired: self = .updateNeeded
            default: self = .failed(e.description)
            }
        case let e as PhotoError:
            switch e {
            case .permissionDenied: self = .noPermission
            case .busy: self = .busy
            case .deviceDisconnected: self = .notNearby
            default: self = .failed(e.description)
            }
        case let e as StreamError:
            switch e {
            case .permissionDenied: self = .noPermission
            case .deviceNotFound, .deviceNotConnected: self = .notNearby
            case .hingesClosed: self = .notWorn
            case .timeout: self = .tooSlow
            default: self = .failed(e.description)
            }
        default: self = .failed(error.localizedDescription)
        }
    }
}

/// The Meta glasses: connecting them to this app, and one picture at a time from their camera.
/// Sound doesn't come through here. For that the glasses are an ordinary Bluetooth headset.
@MainActor
final class Glasses: ObservableObject {
    static let shared = Glasses()

    @Published private(set) var isRegistered = false
    @Published private(set) var name: String?
    @Published private(set) var cameraAllowed: Bool?
    @Published private(set) var note: String?

    /// Called when the owner says "Hey Meta, open VisionClaude".
    var onVoiceLaunch: (() -> Void)?

    private var watching: [Task<Void, Never>] = []
    private var takingPicture = false
    private var voiceLaunch: VoiceLaunch?

    /// Starts the Meta toolkit. Call once, when the app opens.
    static func configure() {
        do {
            try Wearables.configure()
            startProblem = nil
        } catch { startProblem = error.description }
    }

    /// Why the Meta toolkit didn't start, if it didn't. Touching `Wearables.shared` then would crash the app, and
    /// talking to Claude works without it.
    private(set) static var startProblem: String? = "Not started."

    func start() {
        guard watching.isEmpty else { return }
        guard Self.startProblem == nil else {
            note = Self.startProblem
            return
        }
        watching.append(Task { [weak self] in
            for await state in Wearables.shared.registrationStateStream() {
                guard let self else { return }
                self.isRegistered = state == .registered
                if self.isRegistered { await self.refreshPermission() }
            }
        })
        watching.append(Task { [weak self] in
            while !Task.isCancelled {
                guard let self else { return }
                let name = Self.devices().first { $0.linkState == .connected }?.nameOrId()
                if name != self.name { self.name = name }
                if self.name != nil, self.isRegistered, self.cameraAllowed == nil { await self.refreshPermission() }
                try? await Task.sleep(for: .seconds(3))
            }
        })
        voiceLaunch = VoiceLaunch { [weak self] in self?.onVoiceLaunch?() }
        voiceLaunch?.start()
    }

    // MARK: - Setting up

    /// Opens the Meta AI app, where the owner approves this app. It comes back through `handle(url:)`.
    func connect() async {
        note = nil
        guard ready else { return }
        do { try await Wearables.shared.startRegistration() } catch {
            switch error {
            case .alreadyRegistered: isRegistered = true
            case .metaAINotInstalled: note = "Install the Meta AI app first."
            case .unauthorized: note = "Meta refused this app. Check that Developer Mode is on in the Meta AI app and that your Meta account is a member of your developer organization."
            default: note = error.description
            }
        }
    }

    func disconnect() async {
        guard ready else { return }
        do { try await Wearables.shared.startUnregistration(); cameraAllowed = nil } catch { note = error.description }
    }

    func allowCamera() async {
        note = nil
        guard ready else { return }
        do {
            cameraAllowed = try await Wearables.shared.requestPermission(.camera) == .granted
            if cameraAllowed == false { note = "The camera wasn't allowed. Tap again and choose Allow in the Meta AI app." }
        } catch { note = error.description }
    }

    /// Returns true when the link was from the Meta AI app.
    func handle(url: URL) async -> Bool {
        guard URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems?.contains(where: { $0.name == "metaWearablesAction" }) == true else { return false }
        guard ready else { return true }
        do { return try await Wearables.shared.handleUrl(url) } catch {
            note = error.description
            return true
        }
    }

    private var ready: Bool {
        if let problem = Self.startProblem { note = "Meta's camera software didn't start. \(problem)" }
        return Self.startProblem == nil
    }

    private func refreshPermission() async {
        if let status = try? await Wearables.shared.checkPermissionStatus(.camera) { cameraAllowed = status == .granted }
    }

    private static func devices() -> [Device] {
        Wearables.shared.devices.compactMap { Wearables.shared.deviceForIdentifier($0) }
    }

    /// The best pair to use: worn, then connected, then any (opening a session may wake it).
    static func preferred() -> DeviceIdentifier? {
        let all = devices(), near = all.filter { $0.linkState == .connected }
        return (near.first { $0.donState == .donned } ?? near.first ?? all.first)?.identifier
    }

    // MARK: - Taking a picture

    private enum Step: Sendable {
        case session(DeviceSessionState), sessionError(DeviceSessionError)
        case camera(CameraState)
        case stream(StreamState), streamError(StreamError)
        case photo(PhotoState), photoError(PhotoError)
        case shoot, picture(Data), timeUp
    }

    /// Takes one picture and returns it as the glasses sent it. The camera is on only for this.
    func takePicture(limit: Duration = .seconds(45)) async throws -> Data {
        guard !takingPicture else { throw GlassesProblem.busy }
        takingPicture = true
        defer { takingPicture = false }
        do { return try await capture(limit: limit) } catch { throw GlassesProblem(error) }
    }

    private func capture(limit: Duration) async throws -> Data {
        guard Self.startProblem == nil, Wearables.shared.registrationState == .registered else { throw GlassesProblem.notSetUp }
        guard let device = await nearby(within: .seconds(6)) else { throw GlassesProblem.notNearby }
        if let status = try? await Wearables.shared.checkPermissionStatus(.camera), status == .denied {
            cameraAllowed = false
            throw GlassesProblem.noPermission
        }

        let session = try await openSession(on: device)
        let (steps, next) = AsyncStream<Step>.makeStream()
        let tokens = ListenerTokenBag()
        var camera: Camera?
        let clock = Task {
            try? await Task.sleep(for: limit)
            if !Task.isCancelled { next.yield(.timeUp) }
        }
        defer {
            clock.cancel()
            next.finish()
            camera?.photo.stop()
            camera?.stop()
            session.stop()
            Task { await tokens.cancelAll() }
        }

        session.statePublisher.listen { next.yield(.session($0)) }.store(in: tokens)
        session.errorPublisher.listen { next.yield(.sessionError($0)) }.store(in: tokens)
        try session.start()
        if session.state == .started { next.yield(.session(.started)) }

        var opened = false, cameraRan = false, photoAsked = false, photoReady = false, shot = false, triedAgain = false
        for await step in steps {
            switch step {
            case .session(.started) where camera == nil:
                opened = true
                // The low, slow stream only wakes the camera. The picture itself comes from `photo`.
                let config = StreamConfiguration(videoCodec: .hvc1, resolution: .low, frameRate: 7)
                guard let made = try session.addCamera(config: config) else { throw GlassesProblem.failed("The camera didn't open.") }
                camera = made
                made.statePublisher.listen { next.yield(.camera($0)) }.store(in: tokens)
                made.stream.statePublisher.listen { next.yield(.stream($0)) }.store(in: tokens)
                made.stream.errorPublisher.listen { next.yield(.streamError($0)) }.store(in: tokens)
                made.photo.statePublisher.listen { next.yield(.photo($0)) }.store(in: tokens)
                made.photo.errorPublisher.listen { next.yield(.photoError($0)) }.store(in: tokens)
                made.photo.photoDataPublisher.listen { next.yield(.picture($0.imageData)) }.store(in: tokens)
                made.stream.start()
            case .session(.stopped) where opened: throw GlassesProblem.notNearby
            case .sessionError(let error): throw error
            case .camera(.started): cameraRan = true
            case .camera(.stopped) where cameraRan: throw GlassesProblem.failed("The camera switched off.")
            case .stream(.streaming) where !photoAsked:
                photoAsked = true
                camera?.photo.start()
            case .photo(.started) where !photoReady:
                photoReady = true
                // Free the camera from the stream, then take the picture.
                camera?.stream.stop()
                Task {
                    try? await Task.sleep(for: .milliseconds(1500))
                    next.yield(.shoot)
                }
            case .stream(.stopped) where photoReady && !shot: next.yield(.shoot)
            case .shoot where !shot:
                shot = true
                camera?.photo.capturePhoto(resolution: .large, quality: .medium)
            case .streamError(let error) where !photoAsked: throw error
            case .photoError(let error):
                // "Not ready" and "busy" pass on their own. One more try is enough.
                switch error {
                case .notReady, .busy:
                    guard !triedAgain else { throw error }
                    triedAgain = true
                    shot = false
                    Task {
                        try? await Task.sleep(for: .seconds(1))
                        next.yield(.shoot)
                    }
                default: throw error
                }
            case .picture(let data): return data
            case .timeUp: throw GlassesProblem.tooSlow
            default: break
            }
        }
        throw GlassesProblem.tooSlow
    }

    private func openSession(on device: DeviceIdentifier) async throws -> DeviceSession {
        for _ in 0..<4 {
            do { return try Wearables.shared.createSession(deviceSelector: SpecificDeviceSelector(device: device)) } catch DeviceSessionError.sessionAlreadyExists {
                try? await Task.sleep(for: .seconds(1)) // the last picture's session is still closing
            }
        }
        throw GlassesProblem.busy
    }

    private func nearby(within wait: Duration) async -> DeviceIdentifier? {
        let end = ContinuousClock.now + wait
        while ContinuousClock.now < end {
            if Self.devices().contains(where: { $0.linkState == .connected }) { break }
            try? await Task.sleep(for: .milliseconds(300))
        }
        return Self.preferred()
    }
}
