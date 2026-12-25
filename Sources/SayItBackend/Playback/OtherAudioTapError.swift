import CoreAudio

enum OtherAudioTapError: Error, Equatable {
    case noOutputDevice
    case ownProcessNotFound
    case unsupportedFormat
    case coreAudio(String, OSStatus)
}
