import SayItCore
import Synchronization
import Testing
@testable import SayItBackend

@Suite("Audio ducking coordinator")
@MainActor
struct AudioDuckingCoordinatorTests {
    private let ducker = RecordingAudioDucker()
    private let clock = ManualSleep()

    private func makeCoordinator(
        isEnabled: Bool = true
    ) -> AudioDuckingCoordinator {
        let coordinator = AudioDuckingCoordinator(
            ducker: ducker,
            sleep: clock.sleep
        )
        coordinator.configure(isEnabled: isEnabled, level: 0.2)
        return coordinator
    }

    @Test("Other audio is untouched while disabled")
    func disabledDoesNothing() {
        let coordinator = makeCoordinator(isEnabled: false)
        coordinator.playbackStateDidChange(.playing)
        coordinator.playbackStateDidChange(.finished)
        #expect(ducker.events.isEmpty)
    }

    @Test("Preparing and buffering do not lower other audio early")
    func waitingStatesDoNotLower() {
        let coordinator = makeCoordinator()
        coordinator.playbackStateDidChange(.preparing)
        coordinator.playbackStateDidChange(.buffering)
        #expect(ducker.events.isEmpty)
    }

    @Test(
        "Other audio is restored shortly after speech stops",
        arguments: [
            PlaybackState.paused, .finished, .failed, .idle
        ]
    )
    func stoppingRestores(state: PlaybackState) async {
        let coordinator = makeCoordinator()
        coordinator.playbackStateDidChange(.playing)
        coordinator.playbackStateDidChange(state)
        #expect(ducker.events == [.lower(0.2)])

        await clock.finishSleep(.milliseconds(400))
        await waitUntil { ducker.events.count == 2 }
        #expect(ducker.events == [.lower(0.2), .restore])
    }

    @Test("Speech resuming before the delay keeps other audio lowered")
    func resumingCancelsRestore() async {
        let coordinator = makeCoordinator()
        coordinator.playbackStateDidChange(.playing)
        coordinator.playbackStateDidChange(.paused)
        await clock.waitForSleep(.milliseconds(400))
        coordinator.playbackStateDidChange(.playing)

        await clock.finishSleep(.milliseconds(400))
        let restored = await waitUntil(timeout: .milliseconds(50)) {
            ducker.events.contains(.restore)
        }
        #expect(!restored)
    }

    @Test("Waiting for more speech restores after a longer delay")
    func bufferingUsesLongerDelay() async {
        let coordinator = makeCoordinator()
        coordinator.playbackStateDidChange(.playing)
        coordinator.playbackStateDidChange(.finished)
        coordinator.playbackStateDidChange(.preparing)

        await clock.finishSleep(.seconds(2))
        await waitUntil { ducker.events.count == 2 }
        #expect(ducker.events == [.lower(0.2), .restore])
    }

    @Test("Setting changes apply to speech that is already playing")
    func settingChangesApplyImmediately() {
        let coordinator = makeCoordinator(isEnabled: false)
        coordinator.playbackStateDidChange(.playing)
        coordinator.configure(isEnabled: true, level: 0.2)
        coordinator.configure(isEnabled: true, level: 0.6)
        coordinator.configure(isEnabled: true, level: 0.6)
        coordinator.configure(isEnabled: false, level: 0.6)
        #expect(ducker.events == [.lower(0.2), .lower(0.6), .restore])
    }

}

/// Returns false if the condition is still unmet after a generous deadline.
@MainActor
@discardableResult
private func waitUntil(
    timeout: Duration = .seconds(30),
    _ condition: () -> Bool
) async -> Bool {
    let deadline = ContinuousClock.now + timeout
    while !condition() {
        guard ContinuousClock.now < deadline else { return false }
        try? await Task.sleep(for: .milliseconds(1))
    }
    return true
}

/// Lets tests decide when a requested delay has passed.
private final class ManualSleep: Sendable {
    private struct Waiter {
        let duration: Duration
        let continuation: CheckedContinuation<Void, Never>
    }

    private let waiters = Mutex<[Waiter]>([])

    var sleep: AudioDuckingCoordinator.Sleep {
        { [self] duration in
            await withCheckedContinuation { continuation in
                waiters.withLock {
                    $0.append(
                        Waiter(duration: duration, continuation: continuation)
                    )
                }
            }
        }
    }

    @MainActor
    func waitForSleep(_ duration: Duration) async {
        let requested = await waitUntil {
            waiters.withLock { $0.contains { $0.duration == duration } }
        }
        #expect(requested, "No sleep of \(duration) was requested")
    }

    @MainActor
    func finishSleep(_ duration: Duration) async {
        await waitForSleep(duration)
        let finished = waiters.withLock { waiters in
            let matching = waiters.filter { $0.duration == duration }
            waiters.removeAll { $0.duration == duration }
            return matching
        }
        for waiter in finished { waiter.continuation.resume() }
    }
}
