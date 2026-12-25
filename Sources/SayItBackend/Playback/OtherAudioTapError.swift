import CoreAudio

enum OtherAudioTapError: Error, Equatable {
    case noOutputDevice
    case ownProcessNotFound
    case unsupportedFormat
    /// The output device cannot replay audio, such as a Multi-Output Device.
    case unsupportedOutputDevice
    case coreAudio(String, OSStatus)
}
