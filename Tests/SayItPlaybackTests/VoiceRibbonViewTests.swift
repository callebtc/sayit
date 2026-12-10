import Foundation
import Testing
@testable import SayIt
@testable import SayItBackend

@Suite("Voice ribbon waveform stability")
struct VoiceRibbonViewTests {
    typealias Backend = SayItBackend.PlaybackController

    @Test("Backend buckets cover fixed time spans and stay within capacity")
    func backendBucketsUseFixedDurations() {
        let capacity = Backend.displayAmplitudeBucketCount
        for windowCount in [1, capacity, capacity + 1, capacity * 2 + 7, 4_095] {
            let display = Backend.displayAmplitudeBuckets(
                from: Array(repeating: Float(0.5), count: windowCount),
                windowDuration: 0.05,
                maximumCount: capacity
            )
            #expect(display.amplitudes.count <= capacity)
            #expect(display.amplitudes.allSatisfy { abs($0 - 0.5) < 0.0001 })
            // Power-of-two grouping: each bucket spans 0.05 s * 2^k.
            let group = (display.bucketDuration / 0.05).rounded()
            #expect(group >= 1 && Int(group).nonzeroBitCount == 1)
            #expect(Double(display.amplitudes.count) * display.bucketDuration
                >= Double(windowCount) * 0.05 - 1e-9)
        }

        let short: [Float] = [0.1, 0.4, 0.9]
        let preserved = Backend.displayAmplitudeBuckets(
            from: short, windowDuration: 0.05, maximumCount: 10
        )
        #expect(preserved.amplitudes == short)
        #expect(preserved.bucketDuration == 0.05)
        let empty = Backend.displayAmplitudeBuckets(
            from: [], windowDuration: 0.05, maximumCount: 10
        )
        #expect(empty.amplitudes.isEmpty)
        #expect(empty.bucketDuration == 0)
    }

    @Test("Backend buckets preserve energy and keep a partial trailing bucket")
    func backendBucketsPreserveEnergy() {
        let windows = Array(repeating: Float(0.8), count: 8)
            + Array(repeating: Float(0.2), count: 8)
            + [Float(0.6)]
        let display = Backend.displayAmplitudeBuckets(
            from: windows, windowDuration: 0.05, maximumCount: 5
        )
        #expect(display.bucketDuration == 0.2)
        #expect(display.amplitudes.count == 5)
        #expect(abs(display.amplitudes[0] - 0.8) < 0.0001)
        #expect(abs(display.amplitudes[1] - 0.8) < 0.0001)
        #expect(abs(display.amplitudes[2] - 0.2) < 0.0001)
        #expect(abs(display.amplitudes[3] - 0.2) < 0.0001)
        #expect(abs(display.amplitudes[4] - 0.6) < 0.0001)
    }

    @Test("Appending audio only changes the trailing backend bucket")
    func backendBucketsAreStableWhileStreaming() {
        let windows = Self.speechWindows(seconds: 120)
        var previous: Backend.DisplayAmplitudes?
        for count in stride(from: 10, through: windows.count, by: 3) {
            let display = Backend.displayAmplitudeBuckets(
                from: Array(windows.prefix(count)),
                windowDuration: 0.05,
                maximumCount: Backend.displayAmplitudeBucketCount
            )
            if let previous, previous.bucketDuration == display.bucketDuration {
                // Every complete bucket is bit-identical to the previous update.
                #expect(Array(display.amplitudes.prefix(previous.amplitudes.count - 1))
                    == Array(previous.amplitudes.prefix(previous.amplitudes.count - 1)))
            }
            previous = display
        }
    }

    @Test("Backend window compaction does not change display buckets")
    func backendCompactionIsInvisible() {
        let windows = Array(Self.speechWindows(seconds: 205).prefix(4_096))
        var compacted: [Float] = []
        for index in stride(from: 0, to: windows.count, by: 2) {
            let first = windows[index], second = windows[index + 1]
            compacted.append(sqrt((first * first + second * second) / 2))
        }
        let before = Backend.displayAmplitudeBuckets(
            from: windows, windowDuration: 0.05,
            maximumCount: Backend.displayAmplitudeBucketCount
        )
        let after = Backend.displayAmplitudeBuckets(
            from: compacted, windowDuration: 0.1,
            maximumCount: Backend.displayAmplitudeBucketCount
        )
        #expect(abs(before.bucketDuration - after.bucketDuration) < 1e-9)
        #expect(before.amplitudes.count == after.amplitudes.count)
        for (lhs, rhs) in zip(before.amplitudes, after.amplitudes) {
            #expect(abs(lhs - rhs) < 0.0001)
        }
    }

    @Test("Bar x-positions stay on a fixed grid independent of generated chunks")
    func fixedHorizontalGrid() {
        let width = 328.0
        let count = VoiceRibbonView.barCount(forWidth: width)
        #expect(count == VoiceRibbonView.slotCount)

        let positions = (0..<count).map {
            VoiceRibbonView.barXPosition(slot: $0, count: count, width: width)
        }
        #expect(abs(positions[0] - VoiceRibbonView.barLineWidth / 2) < 0.0001)
        #expect(abs(positions[count - 1] - (width - VoiceRibbonView.barLineWidth / 2)) < 0.0001)

        // Uniform spacing across the entire ribbon.
        let expectedStep = (width - VoiceRibbonView.barLineWidth) / Double(count - 1)
        for index in 1..<count {
            #expect(abs((positions[index] - positions[index - 1]) - expectedStep) < 0.0001)
        }
    }

    @Test("Existing waveform slots stay temporally anchored as new chunks arrive")
    func existingSlotsStayAnchoredAsChunksLoad() {
        // 30s total audio with a distinct pulse at 3.0s..4.0s and silence elsewhere.
        let totalDuration = 30.0
        let windowsPerSecond = 20
        let fullWindows: [Float] = (0..<(Int(totalDuration) * windowsPerSecond)).map { index in
            let time = Double(index) / Double(windowsPerSecond)
            return (time >= 3.0 && time < 4.0) ? 0.9 : 0.1
        }

        let slotCount = VoiceRibbonView.slotCount
        // Slot 10 covers [3.125s, 3.4375s), squarely inside the 3.0s..4.0s pulse.
        // Slot 2 covers [0.625s, 0.9375s), squarely inside the 0.1 quiet region.
        let pulseSlot = 10
        let quietSlot = 2

        for generatedDuration in [5.0, 10.0, 18.0, 24.0, 30.0] {
            let prefixCount = Int(generatedDuration * Double(windowsPerSecond))
            let display = Backend.displayAmplitudeBuckets(
                from: Array(fullWindows.prefix(prefixCount)),
                windowDuration: 1.0 / Double(windowsPerSecond),
                maximumCount: Backend.displayAmplitudeBucketCount
            )
            let amplitudes = display.amplitudes
            let pulseValue = VoiceRibbonView.slotAmplitude(
                slot: pulseSlot,
                slotCount: slotCount,
                amplitudes: amplitudes,
                bucketDuration: display.bucketDuration,
                actualGeneratedDuration: generatedDuration,
                displayTotalDuration: totalDuration
            )
            let quietValue = VoiceRibbonView.slotAmplitude(
                slot: quietSlot,
                slotCount: slotCount,
                amplitudes: amplitudes,
                bucketDuration: display.bucketDuration,
                actualGeneratedDuration: generatedDuration,
                displayTotalDuration: totalDuration
            )
            #expect(pulseValue != nil)
            #expect(quietValue != nil)
            #expect(abs((pulseValue ?? 0) - 0.9) < 0.02)
            #expect(abs((quietValue ?? 0) - 0.1) < 0.02)

            // Slots beyond actualGeneratedDuration return nil so pending bars stay pending.
            if generatedDuration < totalDuration {
                let pendingSlot = Int((generatedDuration / totalDuration) * Double(slotCount)) + 1
                if pendingSlot < slotCount {
                    #expect(
                        VoiceRibbonView.slotAmplitude(
                            slot: pendingSlot,
                            slotCount: slotCount,
                            amplitudes: amplitudes,
                            bucketDuration: display.bucketDuration,
                            actualGeneratedDuration: generatedDuration,
                            displayTotalDuration: totalDuration
                        ) == nil
                    )
                }
            }
        }
    }

    @Test("Reveal factor transitions smoothly from zero to one without endpoint jumps")
    func revealFactorIsMonotonicAndContinuous() {
        let count = VoiceRibbonView.slotCount
        for slot in 0..<count {
            #expect(
                VoiceRibbonView.revealFactor(
                    forSlot: slot,
                    slotCount: count,
                    revealFraction: 0
                ) == 0
            )
            #expect(
                VoiceRibbonView.revealFactor(
                    forSlot: slot,
                    slotCount: count,
                    revealFraction: 1
                ) == 1
            )
        }

        // For a given slot, reveal increases monotonically as revealFraction advances.
        var previous = 0.0
        for step in 0...100 {
            let fraction = Double(step) / 100.0
            let value = VoiceRibbonView.revealFactor(
                forSlot: 48,
                slotCount: count,
                revealFraction: fraction
            )
            #expect(value >= previous - 1e-12)
            previous = value
        }
        #expect(previous == 1.0)
    }

    @Test("Seek maps bar positions to exact timestamps and clamps to generated duration")
    func seekMatchesFixedGrid() {
        let width = 328.0
        let count = VoiceRibbonView.barCount(forWidth: width)

        // Clicking the bar at 25% of a 30s timeline (7.5s) while 15s is generated seeks to 7.5s.
        let quarterX = VoiceRibbonView.barXPosition(slot: count / 4, count: count, width: width)
        let quarterSeek = VoiceRibbonView.seekTime(
            forLocationX: quarterX,
            width: width,
            generatedDuration: 15,
            totalDuration: 30
        )
        let expectedQuarter = (Double(count / 4) / Double(count - 1)) * 30
        #expect(abs(quarterSeek - expectedQuarter) < 0.001)

        // Clicking in the ungenerated region clamps to generatedDuration.
        let farRightX = VoiceRibbonView.barXPosition(slot: count - 1, count: count, width: width)
        let clampedSeek = VoiceRibbonView.seekTime(
            forLocationX: farRightX,
            width: width,
            generatedDuration: 15,
            totalDuration: 30
        )
        #expect(clampedSeek == 15)
    }

    @Test("Revealed bars hold their value while speech streams in small chunks")
    func revealedBarsHoldStillWhileStreaming() {
        // Mirrors the reported case: 4:20 estimate, ~1 minute generated, audio
        // arriving in 80-480 ms frames. Bars for audio that already existed used
        // to wobble on most updates because buckets and scale were recomputed
        // over the whole growing waveform.
        let total = 260.0
        let slots = VoiceRibbonView.slotCount
        let windows = Self.speechWindows(seconds: total)
        var random = SeededRandom(state: 9)
        var generated = 50.0
        var previousSamples: [Float?] = []
        var previousGenerated = 0.0
        var previousPeak = 0.0
        var changedSettledBars = 0
        var peakDecreases = 0
        while generated < 60 {
            generated += 0.08 + random.next() * 0.4
            let display = Backend.displayAmplitudeBuckets(
                from: Array(windows.prefix(Int(generated * 20))),
                windowDuration: 0.05,
                maximumCount: Backend.displayAmplitudeBucketCount
            )
            let samples: [Float?] = (0..<slots).map { slot in
                VoiceRibbonView.slotAmplitude(
                    slot: slot,
                    slotCount: slots,
                    amplitudes: display.amplitudes,
                    bucketDuration: display.bucketDuration,
                    actualGeneratedDuration: generated,
                    displayTotalDuration: total
                )
            }
            let peak = VoiceRibbonView.displayPeak(
                slotCount: slots,
                amplitudes: display.amplitudes,
                bucketDuration: display.bucketDuration,
                actualGeneratedDuration: generated,
                displayTotalDuration: total
            )
            if !previousSamples.isEmpty {
                let settledSlots = Int(previousGenerated / total * Double(slots)) - 1
                for slot in 0..<max(settledSlots, 0)
                where previousSamples[slot] != samples[slot] {
                    changedSettledBars += 1
                }
                if peak < previousPeak { peakDecreases += 1 }
            }
            previousSamples = samples
            previousGenerated = generated
            previousPeak = peak
        }
        #expect(changedSettledBars == 0)
        // The scale only rises when a newly completed bar is louder.
        #expect(peakDecreases == 0)
    }

    @Test("Display peak ignores the still-generating frontier bar")
    func displayPeakSkipsFrontier() {
        // 10 s total, 96 slots: a loud burst only in the still-filling frontier.
        let windows = Array(repeating: Float(0.1), count: 40) + [Float(0.9)]
        let peak = VoiceRibbonView.displayPeak(
            slotCount: 96,
            amplitudes: windows,
            bucketDuration: 0.05,
            actualGeneratedDuration: 2.05,
            displayTotalDuration: 10
        )
        #expect(abs(peak - 0.1) < 0.0001)
    }

    struct SeededRandom {
        var state: UInt64
        mutating func next() -> Double {
            state = state &* 6364136223846793005 &+ 1442695040888963407
            return Double(state >> 11) / Double(UInt64(1) << 53)
        }
    }

    /// Deterministic speech-like 50 ms RMS windows: syllables plus pauses.
    static func speechWindows(seconds: Double) -> [Float] {
        var random = SeededRandom(state: 42)
        var windows: [Float] = []
        var pause = 0
        for index in 0..<Int(seconds * 20) {
            if pause > 0 {
                pause -= 1
                windows.append(Float(0.005 + 0.01 * random.next()))
                continue
            }
            if random.next() < 0.01 { pause = 4 + Int(random.next() * 10) }
            let syllable = 0.5 + 0.5 * sin(Double(index) / 20 * 2 * .pi * 4.3 + random.next())
            windows.append(Float(0.05 + 0.25 * syllable * (0.5 + random.next())))
        }
        return windows
    }
}
