import Foundation
import SayItCore

/// Decides when other apps are lowered, based on settings and playback state.
@MainActor
final class AudioDuckingCoordinator {
    typealias Sleep = @Sendable (Duration) async throws -> Void

    /// Short enough to feel immediate, long enough to absorb a seek.
    static let restoreDelay = Duration.milliseconds(400)
    /// Bridges rebuffering and the gap between queued items without letting a
    /// stalled synthesis keep other apps quiet.
    static let waitingRestoreDelay = Duration.seconds(2)

    private let ducker: any AudioDucking
    private let sleep: Sleep
    private var isEnabled = false
    private var level = 1.0
    private var playbackState = PlaybackState.idle
    private var isLowered = false
    private var restoreTask: Task<Void, Never>?

    init(
        ducker: any AudioDucking,
        sleep: @escaping Sleep = { try await Task.sleep(for: $0) }
    ) {
        self.ducker = ducker
        self.sleep = sleep
    }

    deinit {
        restoreTask?.cancel()
    }

    func configure(isEnabled: Bool, level: Double) {
        guard isEnabled != self.isEnabled || level != self.level else { return }
        self.isEnabled = isEnabled
        self.level = level
        if !isEnabled {
            restore()
        } else if playbackState == .playing || isLowered {
            lower()
        }
    }

    func requestAccess() {
        ducker.requestAccess()
    }

    func playbackStateDidChange(_ state: PlaybackState) {
        playbackState = state
        switch state {
        case .playing:
            cancelPendingRestore()
            if isEnabled { lower() }
        case .preparing, .buffering:
            scheduleRestore(after: Self.waitingRestoreDelay)
        case .idle, .paused, .finished, .failed:
            scheduleRestore(after: Self.restoreDelay)
        }
    }

    private func lower() {
        isLowered = true
        ducker.lowerOtherAudio(to: level)
    }

    private func restore() {
        cancelPendingRestore()
        guard isLowered else { return }
        isLowered = false
        ducker.restoreOtherAudio()
    }

    private func scheduleRestore(after delay: Duration) {
        cancelPendingRestore()
        guard isLowered else { return }
        restoreTask = Task { [weak self, sleep] in
            do {
                try await sleep(delay)
                try Task.checkCancellation()
            } catch {
                return
            }
            self?.restore()
        }
    }

    private func cancelPendingRestore() {
        restoreTask?.cancel()
        restoreTask = nil
    }
}
