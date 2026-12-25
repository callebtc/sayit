import Foundation

/// Lowers audio from other apps. Calls take effect in order and never block.
protocol AudioDucking: Sendable {
    /// Lowers other apps to `level`, a fraction of their original loudness.
    /// Calling again while audio is already lowered moves it to the new level.
    func lowerOtherAudio(to level: Double)
    func restoreOtherAudio()
    /// Triggers the system permission prompt without changing any audio.
    func requestAccess()
}
