import Foundation
import OSLog

/// Lowers other apps with a Core Audio process tap.
///
/// The original audio is muted only after the tap proves it can hear it. If
/// permission is missing or the tap fails, other apps simply keep playing at
/// their normal volume.
final class SystemAudioDucker: AudioDucking, @unchecked Sendable {
    private static let tickInterval = DispatchTimeInterval.milliseconds(25)
    private static let ticksPerRouteCheck = 10
    private static let accessRequestDuration = DispatchTimeInterval.seconds(1)
    private static let restoreDuration = DispatchTimeInterval.milliseconds(
        Int(OtherAudioRenderer.fullRampDuration * 1_000) + 50
    )

    private let logger = Logger(
        subsystem: "sh.sayit.mac.agent",
        category: "audio-ducking"
    )
    private let queue = DispatchQueue(
        label: "sh.sayit.mac.agent.audio-ducking",
        qos: .userInitiated
    )

    // Everything below is accessed only on `queue`.
    private var tap: OtherAudioTap?
    private var attemptedRoute: OtherAudioTap.Route?
    private var level: Float = 1
    private var isLowering = false
    private var restoreDeadline: DispatchTime?
    private var timer: (any DispatchSourceTimer)?
    private var ticksUntilRouteCheck = 0

    func lowerOtherAudio(to level: Double) {
        queue.async { [self] in
            self.level = Float(level)
            isLowering = true
            restoreDeadline = nil
            if tap == nil { startTap() }
            tap?.renderer.setTargetGain(self.level)
            startTimer()
        }
    }

    func restoreOtherAudio() {
        queue.async { [self] in
            guard isLowering else { return }
            isLowering = false
            if let tap, tap.renderer.isReplayingAudio {
                tap.renderer.setTargetGain(1)
                restoreDeadline = .now() + Self.restoreDuration
            } else {
                stop()
            }
        }
    }

    func requestAccess() {
        queue.async { [self] in
            guard tap == nil else { return }
            startTap()
            queue.asyncAfter(
                deadline: .now() + Self.accessRequestDuration
            ) { [self] in
                guard !isLowering, restoreDeadline == nil else { return }
                stop()
            }
        }
    }

    private func startTap() {
        attemptedRoute = nil
        do {
            let route = try OtherAudioTap.Route.current()
            attemptedRoute = route
            tap = try OtherAudioTap(route: route)
        } catch {
            logger.error("Could not lower other audio: \(String(describing: error), privacy: .public)")
        }
    }

    private func stop() {
        timer?.cancel()
        timer = nil
        restoreDeadline = nil
        tap?.invalidate()
        tap = nil
    }

    private func startTimer() {
        guard timer == nil else { return }
        ticksUntilRouteCheck = Self.ticksPerRouteCheck
        let timer = DispatchSource.makeTimerSource(queue: queue)
        timer.schedule(
            deadline: .now() + Self.tickInterval,
            repeating: Self.tickInterval,
            leeway: .milliseconds(5)
        )
        timer.setEventHandler { [weak self] in self?.tick() }
        self.timer = timer
        timer.resume()
    }

    private func tick() {
        if let restoreDeadline {
            if .now() >= restoreDeadline { stop() }
            return
        }

        ticksUntilRouteCheck -= 1
        if ticksUntilRouteCheck <= 0 {
            ticksUntilRouteCheck = Self.ticksPerRouteCheck
            followRouteChange()
        }

        guard let tap,
              tap.renderer.hasDetectedAudio,
              !tap.renderer.isReplayingAudio else {
            return
        }
        do {
            try tap.replaceOriginalAudio()
        } catch {
            logger.error("Could not lower other audio: \(String(describing: error), privacy: .public)")
            // Dropping the tap leaves the original audio untouched. It is
            // retried for the next utterance or output device.
            tap.invalidate()
            self.tap = nil
        }
    }

    /// Restarts when the output device or its sample rate changes. A failed
    /// attempt is not repeated until the route changes again.
    private func followRouteChange() {
        let route = try? OtherAudioTap.Route.current()
        guard route != attemptedRoute else { return }
        tap?.invalidate()
        tap = nil
        guard route != nil else {
            attemptedRoute = nil
            return
        }
        startTap()
        tap?.renderer.setTargetGain(level)
    }
}
