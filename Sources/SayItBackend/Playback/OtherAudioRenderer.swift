import Accelerate
import CoreAudio
import Synchronization

/// Replays captured audio from other apps at a reduced, smoothly ramped gain.
///
/// `render` runs on the real-time audio thread, so it must not allocate or
/// lock. Other threads communicate with it only through atomics.
final class OtherAudioRenderer: @unchecked Sendable {
    /// Time to ramp across the full range between silence and full volume.
    static let fullRampDuration = 0.3

    private let gainStep: Float
    private let targetGainBits = Atomic<UInt32>(Float(1).bitPattern)
    private let replaysAudio = Atomic<Bool>(false)
    private let detectedAudio = Atomic<Bool>(false)
    // Accessed only by the audio thread. Starts at full volume so replaying
    // continues from the original loudness instead of from silence.
    private var gain: Float = 1

    init(sampleRate: Double) {
        gainStep = Float(1 / (Self.fullRampDuration * max(sampleRate, 1)))
    }

    /// True once a tap has delivered real samples that can also be replayed. A
    /// tap without permission reports success but only ever delivers zeros.
    var hasDetectedAudio: Bool {
        detectedAudio.load(ordering: .relaxed)
    }

    var isReplayingAudio: Bool {
        replaysAudio.load(ordering: .relaxed)
    }

    func setTargetGain(_ gain: Float) {
        targetGainBits.store(
            min(max(gain, 0), 1).bitPattern,
            ordering: .relaxed
        )
    }

    func startReplaying() {
        replaysAudio.store(true, ordering: .relaxed)
    }

    func render(
        input: UnsafePointer<AudioBufferList>,
        output: UnsafeMutablePointer<AudioBufferList>
    ) {
        let inputs = UnsafeMutableAudioBufferListPointer(
            UnsafeMutablePointer(mutating: input)
        )
        let outputs = UnsafeMutableAudioBufferListPointer(output)
        for buffer in outputs {
            guard let data = buffer.mData else { continue }
            memset(data, 0, Int(buffer.mDataByteSize))
        }

        // Tap streams follow any input streams the hardware itself has.
        // Without somewhere to replay it, audio must not count as detected:
        // the original would be muted with nothing to take its place.
        guard let source = inputs.last,
              let sourceData = source.mData,
              source.mNumberChannels > 0,
              let destination = outputs.first,
              let destinationData = destination.mData,
              destination.mNumberChannels > 0 else {
            return
        }
        let sourceSamples = sourceData.assumingMemoryBound(to: Float.self)
        let sourceSampleCount = Int(source.mDataByteSize)
            / MemoryLayout<Float>.size

        if !detectedAudio.load(ordering: .relaxed) {
            var peak: Float = 0
            vDSP_maxmgv(
                sourceSamples,
                1,
                &peak,
                vDSP_Length(sourceSampleCount)
            )
            if peak > 0 { detectedAudio.store(true, ordering: .relaxed) }
        }

        guard replaysAudio.load(ordering: .relaxed) else { return }
        let destinationSamples = destinationData.assumingMemoryBound(
            to: Float.self
        )
        let sourceChannels = Int(source.mNumberChannels)
        let destinationChannels = Int(destination.mNumberChannels)
        let channels = min(sourceChannels, destinationChannels)
        let frames = min(
            sourceSampleCount / sourceChannels,
            Int(destination.mDataByteSize)
                / MemoryLayout<Float>.size / destinationChannels
        )
        let target = Float(
            bitPattern: targetGainBits.load(ordering: .relaxed)
        )
        for frame in 0..<frames {
            if gain < target {
                gain = min(gain + gainStep, target)
            } else if gain > target {
                gain = max(gain - gainStep, target)
            }
            for channel in 0..<channels {
                destinationSamples[frame * destinationChannels + channel] =
                    sourceSamples[frame * sourceChannels + channel] * gain
            }
        }
    }
}
