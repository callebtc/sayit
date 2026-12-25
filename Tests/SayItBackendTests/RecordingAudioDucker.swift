import Synchronization
@testable import SayItBackend

final class RecordingAudioDucker: AudioDucking {
    enum Event: Equatable {
        case lower(Double)
        case restore
        case requestAccess
    }

    private let recorded = Mutex<[Event]>([])

    var events: [Event] {
        recorded.withLock { $0 }
    }

    func lowerOtherAudio(to level: Double) {
        recorded.withLock { $0.append(.lower(level)) }
    }

    func restoreOtherAudio() {
        recorded.withLock { $0.append(.restore) }
    }

    func requestAccess() {
        recorded.withLock { $0.append(.requestAccess) }
    }
}
