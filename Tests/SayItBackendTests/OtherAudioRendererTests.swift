import CoreAudio
import Testing
@testable import SayItBackend

@Suite("Other audio renderer")
struct OtherAudioRendererTests {
    private let sampleRate = 1_000.0

    @Test("Silence never counts as detected audio")
    func silenceIsNotDetected() {
        let renderer = OtherAudioRenderer(sampleRate: sampleRate)
        _ = render(renderer, [stereo(0, frames: 64)])
        #expect(!renderer.hasDetectedAudio)
    }

    @Test("Audio is detected but not replayed until asked")
    func listensWithoutReplaying() {
        let renderer = OtherAudioRenderer(sampleRate: sampleRate)
        renderer.setTargetGain(1)
        let output = render(renderer, [stereo(0.5, frames: 64)])
        #expect(renderer.hasDetectedAudio)
        #expect(output.allSatisfy { $0 == 0 })
    }

    @Test("Audio that cannot be replayed is not detected")
    func requiresSomewhereToReplay() {
        let renderer = OtherAudioRenderer(sampleRate: sampleRate)
        _ = render(renderer, [stereo(0.5, frames: 64)], hasOutput: false)
        #expect(!renderer.hasDetectedAudio)
    }

    @Test(
        "Gain ramps down from full volume and back without dropping out",
        arguments: [Float(0), 0.2, 0.9]
    )
    func gainRampsToTarget(level: Float) throws {
        let renderer = OtherAudioRenderer(sampleRate: sampleRate)
        renderer.setTargetGain(level)
        // Listening before the takeover must not move the gain.
        _ = render(renderer, [stereo(1, frames: 500)])
        renderer.startReplaying()

        let lowered = render(renderer, [stereo(1, frames: 310)])
        #expect(try #require(lowered.first) > 0.99)
        #expect(try #require(lowered.min()) >= level - 0.0001)
        for index in 2..<lowered.count {
            #expect(abs(lowered[index] - lowered[index - 2]) < 0.0034)
        }
        #expect(abs(try #require(lowered.last) - level) < 0.0001)

        renderer.setTargetGain(1)
        let restored = render(renderer, [stereo(1, frames: 310)])
        #expect(abs(try #require(restored.last) - 1) < 0.0001)
    }

    @Test("Levels outside the valid range are clamped")
    func clampsGain() throws {
        let renderer = OtherAudioRenderer(sampleRate: sampleRate)
        renderer.setTargetGain(4)
        renderer.startReplaying()
        let output = render(renderer, [stereo(0.5, frames: 400)])
        #expect(try #require(output.max()) <= 0.5)
    }

    @Test("Hardware inputs before the tap are ignored")
    func ignoresMicrophoneStream() {
        let renderer = OtherAudioRenderer(sampleRate: sampleRate)
        renderer.setTargetGain(1)
        renderer.startReplaying()
        let output = render(
            renderer,
            [
                Stream(channels: 1, samples: Array(repeating: 0.9, count: 64)),
                stereo(0, frames: 64)
            ]
        )
        #expect(!renderer.hasDetectedAudio)
        #expect(output.allSatisfy { $0 == 0 })
    }

    @Test("Differing channel counts keep frames aligned")
    func mapsChannels() {
        let renderer = OtherAudioRenderer(sampleRate: sampleRate)
        renderer.startReplaying()
        let output = render(
            renderer,
            [Stream(channels: 2, samples: [0.1, 0.2, 0.3, 0.4])],
            outputChannels: 4
        )
        #expect(output == [0.1, 0.2, 0, 0, 0.3, 0.4, 0, 0])
    }

    private struct Stream {
        let channels: Int
        let samples: [Float]
    }

    private func stereo(_ value: Float, frames: Int) -> Stream {
        Stream(channels: 2, samples: Array(repeating: value, count: frames * 2))
    }

    private func render(
        _ renderer: OtherAudioRenderer,
        _ inputs: [Stream],
        outputChannels: Int = 2,
        hasOutput: Bool = true
    ) -> [Float] {
        let input = AudioBufferList.allocate(maximumBuffers: inputs.count)
        defer { input.unsafeMutablePointer.deallocate() }
        for (index, stream) in inputs.enumerated() {
            let data = UnsafeMutableBufferPointer<Float>.allocate(
                capacity: stream.samples.count
            )
            _ = data.initialize(from: stream.samples)
            input[index] = AudioBuffer(data, numberOfChannels: stream.channels)
        }
        defer { input.forEach { $0.mData?.deallocate() } }

        let last = inputs[inputs.count - 1]
        let frames = last.samples.count / last.channels
        let samples = UnsafeMutableBufferPointer<Float>.allocate(
            capacity: frames * outputChannels
        )
        samples.initialize(repeating: 7)
        defer { samples.deallocate() }
        let output = AudioBufferList.allocate(maximumBuffers: 1)
        defer { output.unsafeMutablePointer.deallocate() }
        output[0] = AudioBuffer(samples, numberOfChannels: outputChannels)
        output.count = hasOutput ? 1 : 0

        renderer.render(
            input: input.unsafePointer,
            output: output.unsafeMutablePointer
        )
        return Array(samples)
    }
}
