import Foundation
import MWDATCore

/// Listens for "Hey Meta, open VisionClaude". The channel drops when the glasses go away, so it reopens itself.
@MainActor
final class VoiceLaunch {
    private let onLaunch: @MainActor () -> Void
    private var task: Task<Void, Never>?

    init(onLaunch: @escaping @MainActor () -> Void) { self.onLaunch = onLaunch }

    func start() {
        guard task == nil else { return }
        task = Task { [weak self] in
            var wait = 0.5
            while !Task.isCancelled {
                guard let self else { return }
                if await self.listen() { wait = 0.5 }
                try? await Task.sleep(for: .seconds(wait))
                wait = min(wait * 2, 30)
            }
        }
    }

    /// Runs until the channel drops or a different pair is in use. Returns true if it had been working.
    private func listen() async -> Bool {
        guard Wearables.shared.registrationState == .registered, let device = Glasses.preferred(),
              Wearables.shared.deviceForIdentifier(device)?.linkState == .connected,
              let stream = try? VoiceInvocationsStream(wearables: Wearables.shared) else { return false }
        let tokens = ListenerTokenBag()
        let (drops, drop) = AsyncStream<Void>.makeStream()
        stream.invocationsPublisher.listen { [weak self] invocation in
            guard let launch = invocation as? LaunchApp else { return }
            Task { @MainActor in
                _ = await launch.responseHandle.sendSuccess(actionOutput: nil) // exactly once, or Meta AI reports a failure
                self?.onLaunch()
            }
        }.store(in: tokens)
        stream.errorPublisher.listen { _ in drop.yield() }.store(in: tokens)
        do { try stream.start(deviceIdentifier: device) } catch {
            await tokens.cancelAll()
            return false
        }
        let began = ContinuousClock.now
        for await _ in drops { break }
        stream.stop()
        await tokens.cancelAll()
        return ContinuousClock.now - began > .seconds(20)
    }
}
