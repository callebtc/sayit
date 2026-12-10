import Accelerate
@preconcurrency import AVFoundation

import Foundation
@preconcurrency import MediaPlayer
import Observation
import PlaybackDSP
import SayItCore
import SayItProtocol

@MainActor
@Observable
final class PlaybackController: BackendPlaybackControlling {
    static let modelSwitchFadeDuration: Duration = .milliseconds(24)
    static let timeStretchEngineName = TimeStretchStream.engineName
    static let schedulingHorizon: TimeInterval = 12
    static let schedulingChunkDuration: TimeInterval = 2
    static let fileReadFrameCount = 65_536
    nonisolated static let displayAmplitudeBucketCount = 192

    static func preferredStartBufferDuration(
        for rate: Double
    ) -> TimeInterval {
        PlaybackBufferPolicy.progressiveBaseLead * max(rate, 1)
    }

    private let engine = AVAudioEngine()
    private let player = AVAudioPlayerNode()
    private var timeStretch: TimeStretchStream?
    private var processingIsComplete = false
    private var pendingSourceFrames: Int64 = 0
    private var scheduledOutputFrames: Int64 = 0
    private var renderRate: Double = 1
    private let timeline = TimelineDriver()
    @ObservationIgnored
    private nonisolated(unsafe) var audioConfigurationTask: Task<Void, Never>?
    @ObservationIgnored
    private nonisolated(unsafe) var audioConfigurationRecoveryTask: Task<Void, Never>?
    @ObservationIgnored
    private nonisolated(unsafe) var completionWatchdogTask: Task<Void, Never>?
    @ObservationIgnored
    private nonisolated(unsafe) var remoteCommandTargets: [(MPRemoteCommand, Any)] = []
    private var pcmStore: PCMStore?
    private var frameScheduler: PCMFrameScheduler?
    private var sampleRate: Double = 24_000
    private var scheduleOffset: TimeInterval = 0
    private var requestID: UUID?
    private var configuredSampleRate: Double?
    private var audioGraphNeedsReconfiguration = false
    private(set) var audioGraphConfigurationCount = 0
    private var cachedMonoFormat: AVAudioFormat?
    private var scheduleGeneration = 0
    private var scheduledBufferCount = 0
    private var shouldFadeInNextScheduledBuffer = false
    private var synthesisIsComplete = false
    private var isReconfiguringAudioGraph = false
    private var isStoppingSmoothly = false
    private var amplitudeWindows: [Float] = []
    private var amplitudePendingEnergy = Double.zero
    private var amplitudePendingSampleCount = 0
    private var amplitudeWindowFrameCount = 1_200
    private var lastNowPlayingTimelineUpdate = Date.distantPast
    private var stopTransitionGeneration = 0
    private var audioConfigurationRecoveryGeneration = 0
    private var lastStablePlaybackTime: TimeInterval = 0
    private var playbackMode = PlaybackMode.progressive
    private var performanceByModelID: [
        String: SynthesisPerformanceEstimator
    ] = [:]

    @ObservationIgnored
    var onFailure: (@MainActor (String) -> Void)?

    @ObservationIgnored
    var onExternalControl: (@MainActor () -> Void)?

    @ObservationIgnored
    var onStopRequested: (@MainActor () -> Void)?

    @ObservationIgnored
    var onStateChange: (@MainActor (PlaybackState) -> Void)?

    private(set) var state: PlaybackState = .idle {
        didSet {
            guard state != oldValue else { return }
            onStateChange?(state)
        }
    }
    private(set) var elapsed: TimeInterval = 0
    private(set) var generatedDuration: TimeInterval = 0
    private(set) var estimatedDuration: TimeInterval = 0
    private(set) var amplitudes: [Float] = []
    /// Audio duration each entry of `amplitudes` covers. Buckets are anchored to
    /// fixed time spans so already-published values stay put as audio streams in.
    private(set) var amplitudeBucketDuration: TimeInterval = 0
    private(set) var currentTitle = ""
    private(set) var currentModelID: String?
    private(set) var spokenText = ""
    private(set) var spokenChunks: [PlaybackTextChunk] = []
    private(set) var failureMessage: String?
    var preferredStartBufferDuration: TimeInterval {
        bufferPolicy.preferredSourceLead
    }
    private var synthesisProgress: SynthesisProgress?
    private var completedSynthesisChunkIndex = -1
    var shouldStartWhenBuffered: Bool {
        guard state == .preparing || state == .buffering,
              !audioGraphNeedsReconfiguration else {
            return false
        }
        if let synthesisProgress,
           bufferPolicy.shouldStartStreaming(synthesisProgress, bufferedDuration: bufferedDuration) {
            return true
        }
        return bufferPolicy.shouldStart(
            synthesisIsComplete: synthesisIsComplete,
            bufferedDuration: bufferedDuration,
            estimatedRemainingDuration: max(
                estimatedDuration - generatedDuration,
                0
            )
        )
    }
    var showTitleInNowPlaying = false {
        didSet { updateNowPlaying() }
    }
    var rate: Double = 1 {
        didSet {
            guard rate != oldValue else { return }
            guard !isStoppingSmoothly else { return }
            let wasPlaying = state == .playing
            let anchor = currentPlaybackTime()
            do {
                if hasStoredAudio, state != .failed, state != .idle {
                    cancelAudioConfigurationRecovery()
                    if audioGraphNeedsReconfiguration {
                        invalidateScheduledAudio()
                        configuredSampleRate = nil
                        let format = try monoFormat(sampleRate: sampleRate)
                        try configureAudioGraph(for: format)
                    }
                    try rescheduleAudio(from: anchor)
                    elapsed = anchor
                    lastStablePlaybackTime = anchor
                    if wasPlaying { try startPlayback() }
                }
            } catch {
                reportFailure(error, shouldResume: wasPlaying)
            }
            scheduleCompletionWatchdog()
            updateNowPlaying()
        }
    }
    var volume: Double = 1 {
        didSet {
            player.volume = Float(volume)
        }
    }
    var backwardSkipInterval: TimeInterval = 15 {
        didSet {
            MPRemoteCommandCenter.shared()
                .skipBackwardCommand.preferredIntervals = [
                    NSNumber(value: backwardSkipInterval)
                ]
        }
    }
    var forwardSkipInterval: TimeInterval = 30 {
        didSet {
            MPRemoteCommandCenter.shared()
                .skipForwardCommand.preferredIntervals = [
                    NSNumber(value: forwardSkipInterval)
                ]
        }
    }

    init() {
        engine.attach(player)
        configureRemoteCommands()
        monitorAudioConfiguration()
    }

    deinit {
        audioConfigurationTask?.cancel()
        audioConfigurationRecoveryTask?.cancel()
        completionWatchdogTask?.cancel()
        for (command, target) in remoteCommandTargets {
            command.removeTarget(target)
        }
    }

    func prepare(
        requestID: UUID,
        title: String,
        estimatedDuration: TimeInterval,
        modelID: String?
    ) {
        stop()
        synthesisProgress = nil
        completedSynthesisChunkIndex = -1
        self.requestID = requestID
        currentTitle = title
        currentModelID = modelID
        self.estimatedDuration = estimatedDuration
        state = .preparing
        updateNowPlaying()
    }

    func enqueue(_ chunk: AudioChunk) throws {
        guard chunk.requestID == requestID else { return }
        guard !chunk.samples.isEmpty else {
            throw PlaybackError.emptyAudio
        }
        if let pcmStore,
           !sampleRatesMatch(pcmStore.sampleRate, chunk.sampleRate) {
            throw PlaybackError.inconsistentSampleRate
        }
        if pcmStore == nil {
            sampleRate = chunk.sampleRate
            pcmStore = try PCMStore(sampleRate: chunk.sampleRate)
            frameScheduler = makeFrameScheduler(sampleRate: chunk.sampleRate)
            resetAmplitudeAnalysis(sampleRate: chunk.sampleRate)
        }

        guard let pcmStore else {
            throw PlaybackError.emptyAudio
        }
        try pcmStore.append(chunk.samples)
        synthesisProgress = nil
        generatedDuration = Double(pcmStore.frameCount) / sampleRate
        appendAmplitudeSamples(chunk.samples)
        if !audioGraphNeedsReconfiguration {
            try prepareAudioGraph(for: monoFormat(sampleRate: sampleRate))
            try scheduleAvailableAudio()
        }
        let stateChanged = state == .preparing
        if state == .preparing || state == .buffering {
            state = .buffering
        }
        updateNowPlaying(throttleTimeline: !stateChanged)
    }

    func setSpokenText(_ text: String) {
        spokenText = text
        spokenChunks = []
    }

    func appendSpokenChunk(_ chunk: PlaybackTextChunk) {
        if let last = spokenChunks.last, last.textStart == chunk.textStart {
            spokenChunks[spokenChunks.count - 1] = chunk
        } else {
            spokenChunks.append(chunk)
        }
    }

    func setPlaybackMode(_ mode: PlaybackMode) {
        playbackMode = mode
    }

    func observeSynthesisProgress(_ progress: SynthesisProgress) {
        guard requestID != nil, progress.chunkIndex == completedSynthesisChunkIndex + 1,
              progress.generationDuration >= (synthesisProgress?.generationDuration ?? 0),
              progress.generatedAudioDuration >= (synthesisProgress?.generatedAudioDuration ?? 0) else { return }
        synthesisProgress = progress
    }

    func observeSynthesisMetrics(_ metrics: SynthesisMetrics) {
        synthesisProgress = nil
        completedSynthesisChunkIndex = metrics.chunkIndex
        guard let currentModelID else { return }
        var estimator = performanceByModelID[currentModelID]
            ?? SynthesisPerformanceEstimator()
        estimator.record(metrics)
        performanceByModelID[currentModelID] = estimator
    }

    func play() {
        guard !isStoppingSmoothly else { return }
        cancelAudioConfigurationRecovery()
        do {
            if audioGraphNeedsReconfiguration, hasStoredAudio {
                try recoverAudioConfiguration(
                    from: elapsed,
                    previousState: .playing
                )
            } else {
                try startPlayback()
            }
        } catch {
            reportFailure(error)
        }
    }

    func pause() {
        guard !isStoppingSmoothly, state == .playing else { return }
        elapsed = AudioRouteRecoveryPolicy.stableAnchor(
            lastRendered: lastStablePlaybackTime,
            fallback: currentPlaybackTime(),
            duration: generatedDuration
        )
        lastStablePlaybackTime = elapsed
        cancelAudioConfigurationRecovery()
        player.pause()
        stopTimeline()
        state = .paused
        updateNowPlaying()
    }

    func stop() {
        stopTransitionGeneration &+= 1
        finishStopping()
    }

    func stopSmoothly() async {
        await performSmoothStop(duration: .milliseconds(12))
    }

    func stopForModelSwitch() async {
        await performSmoothStop(duration: Self.modelSwitchFadeDuration)
    }

    private func performSmoothStop(duration: Duration) async {
        cancelAudioConfigurationRecovery()
        stopTransitionGeneration &+= 1
        let generation = stopTransitionGeneration
        requestID = nil

        guard player.isPlaying, hasStoredAudio, !audioGraphNeedsReconfiguration else {
            finishStopping()
            return
        }

        isStoppingSmoothly = true
        do {
            let actualDuration = try scheduleFadeOut(
                from: currentPlaybackTime(),
                requestedDuration: duration
            )
            stopTimeline()
            state = .paused
            try await Task.sleep(for: actualDuration)
        } catch {
            guard generation == stopTransitionGeneration else { return }
            finishStopping()
            return
        }
        guard generation == stopTransitionGeneration else { return }
        finishStopping()
    }

    private func scheduleFadeOut(
        from seconds: TimeInterval,
        requestedDuration: Duration
    ) throws -> Duration {
        let target = min(max(seconds, 0), generatedDuration)
        guard let pcmStore else {
            return .zero
        }
        let startFrame = min(
            Int64(target * sampleRate),
            pcmStore.frameCount
        )
        guard startFrame < pcmStore.frameCount else {
            return .zero
        }
        let requestedSeconds = Self.timeInterval(for: requestedDuration)
        let requestedFrames = max(Int(requestedSeconds * sampleRate), 1)
        let samples = try pcmStore.readFrames(
            startingAt: startFrame,
            count: requestedFrames
        )
        let buffer = try makeBuffer(
            samples: PCMTransitionRamp.fadeOut(samples),
            sampleRate: sampleRate
        )

        invalidateScheduledAudio()
        scheduleOffset = target
        if configuredSampleRate == nil {
            try prepareAudioGraph(for: buffer.format)
        } else {
            try ensureEngineRunning()
        }
        try validatePlayerFormat(for: buffer)
        player.scheduleBuffer(buffer)
        player.volume = Float(volume)
        player.play()
        return .seconds(Double(samples.count) / sampleRate)
    }

    private static func timeInterval(for duration: Duration) -> TimeInterval {
        let components = duration.components
        return Double(components.seconds)
            + Double(components.attoseconds) / 1e18
    }

    private func finishStopping() {
        isStoppingSmoothly = false
        cancelAudioConfigurationRecovery()
        if audioGraphNeedsReconfiguration {
            configuredSampleRate = nil
            audioGraphNeedsReconfiguration = false
        }
        completionWatchdogTask?.cancel()
        completionWatchdogTask = nil
        invalidateScheduledAudio()
        engine.pause()
        player.volume = Float(volume)
        pcmStore = nil
        frameScheduler = nil
        resetAmplitudeAnalysis(sampleRate: sampleRate)
        requestID = nil
        currentTitle = ""
        currentModelID = nil
        spokenText = ""
        spokenChunks = []
        failureMessage = nil
        elapsed = 0
        lastStablePlaybackTime = 0
        generatedDuration = 0
        estimatedDuration = 0
        scheduleOffset = 0
        synthesisIsComplete = false
        state = .idle
        MPNowPlayingInfoCenter.default().nowPlayingInfo = nil
    }

    func finishBuffering() {
        synthesisIsComplete = true
        estimatedDuration = generatedDuration
        guard !audioGraphNeedsReconfiguration else {
            updateNowPlaying()
            return
        }
        if state == .buffering {
            play()
            return
        }
        do {
            try scheduleAvailableAudio()
        } catch {
            reportFailure(error)
            return
        }
        finishPlaybackIfReady()
        scheduleCompletionWatchdog()
        updateNowPlaying()
    }

    func seek(to seconds: TimeInterval) {
        guard !isStoppingSmoothly, hasStoredAudio else { return }
        cancelAudioConfigurationRecovery()
        let target = min(max(seconds, 0), generatedDuration)
        let wasPlaying = state == .playing

        do {
            if audioGraphNeedsReconfiguration {
                invalidateScheduledAudio()
                configuredSampleRate = nil
                let format = try monoFormat(sampleRate: sampleRate)
                try configureAudioGraph(for: format)
            }
            try rescheduleAudio(from: target)
            elapsed = target
            lastStablePlaybackTime = target
            if wasPlaying {
                try startPlayback()
            } else if target >= generatedDuration, synthesisIsComplete {
                completePlayback()
            } else {
                state = .paused
                updateNowPlaying()
            }
        } catch {
            reportFailure(error, shouldResume: wasPlaying)
        }
    }

    func skip(by seconds: TimeInterval) {
        let current = AudioRouteRecoveryPolicy.stableAnchor(
            lastRendered: lastStablePlaybackTime,
            fallback: currentPlaybackTime(),
            duration: generatedDuration
        )
        seek(to: current + seconds)
    }

    func archive(using archive: AudioArchive) async throws -> AudioArchiveResult {
        guard let requestID, let pcmStore, pcmStore.frameCount > 0 else {
            throw SynthesisError.generatedNoAudio
        }
        let snapshot = try pcmStore.snapshot()
        return try await archive.writeM4A(
            source: snapshot,
            requestID: requestID
        )
    }

    func playFile(at url: URL, title: String, modelID: String?) throws {
        let file = try AVAudioFile(
            forReading: url,
            commonFormat: .pcmFormatFloat32,
            interleaved: false
        )
        guard file.length > 0 else {
            throw PlaybackError.unsupportedAudioFile
        }

        stop()
        requestID = UUID()
        currentTitle = title
        currentModelID = modelID
        sampleRate = file.processingFormat.sampleRate
        pcmStore = try PCMStore(sampleRate: sampleRate)
        frameScheduler = makeFrameScheduler(sampleRate: sampleRate)
        resetAmplitudeAnalysis(sampleRate: sampleRate)

        do {
            try importAudioFile(file)
            guard hasStoredAudio else {
                throw PlaybackError.unsupportedAudioFile
            }
            generatedDuration = Double(pcmStore?.frameCount ?? 0) / sampleRate
            estimatedDuration = generatedDuration
            synthesisIsComplete = true
            try prepareAudioGraph(for: monoFormat(sampleRate: sampleRate))
            try scheduleAvailableAudio()
            try startPlayback()
        } catch {
            stop()
            throw error
        }
    }

    func exportWAV(to destination: URL, using archive: AudioArchive) async throws {
        guard let pcmStore, pcmStore.frameCount > 0 else {
            throw SynthesisError.generatedNoAudio
        }
        try await archive.writeWAV(
            source: pcmStore.snapshot(),
            destination: destination
        )
    }

    private func startPlayback() throws {
        guard hasStoredAudio else { return }

        if state == .finished {
            try rescheduleAudio(from: 0)
            elapsed = 0
        } else if state == .failed || scheduledBufferCount == 0 {
            try rescheduleAudio(from: min(elapsed, generatedDuration))
        }

        try ensureEngineRunning()
        guard scheduledBufferCount > 0 else {
            finishPlaybackIfReady()
            return
        }
        if !player.isPlaying {
            player.play()
        }
        failureMessage = nil
        state = .playing
        lastStablePlaybackTime = elapsed
        startTimeline()
        scheduleCompletionWatchdog()
        updateNowPlaying()
    }

    private func prepareAudioGraph(for format: AVAudioFormat) throws {
        guard format.channelCount == 1 else {
            throw PlaybackError.inconsistentSampleRate
        }
        if let configuredSampleRate,
           sampleRatesMatch(configuredSampleRate, format.sampleRate) {
            try ensureEngineRunning()
            return
        }
        try configureAudioGraph(for: format)
    }

    private func configureAudioGraph(for format: AVAudioFormat) throws {
        let outputFormat = engine.outputNode.inputFormat(forBus: 0)
        guard outputFormat.channelCount > 0, outputFormat.sampleRate > 0 else {
            throw PlaybackError.noOutputDevice
        }

        isReconfiguringAudioGraph = true
        defer { isReconfiguringAudioGraph = false }
        engine.stop()
        player.stop()
        engine.disconnectNodeOutput(player)
        engine.connect(player, to: engine.mainMixerNode, format: format)
        engine.prepare()
        configuredSampleRate = format.sampleRate
        audioGraphNeedsReconfiguration = false
        audioGraphConfigurationCount += 1
        try ensureEngineRunning()
    }

    private func ensureEngineRunning() throws {
        guard !engine.isRunning else { return }
        let outputFormat = engine.outputNode.inputFormat(forBus: 0)
        guard outputFormat.channelCount > 0, outputFormat.sampleRate > 0 else {
            throw PlaybackError.noOutputDevice
        }
        do {
            try engine.start()
        } catch {
            throw PlaybackError.couldNotStartEngine
        }
    }

    private func validatePlayerFormat(for buffer: AVAudioPCMBuffer) throws {
        let outputFormat = player.outputFormat(forBus: 0)
        guard outputFormat.channelCount == buffer.format.channelCount,
              sampleRatesMatch(
                outputFormat.sampleRate,
                buffer.format.sampleRate
              ) else {
            throw PlaybackError.audioFormatMismatch
        }
    }

    private func makeBuffer(
        samples: [Float],
        sampleRate: Double
    ) throws -> AVAudioPCMBuffer {
        guard !samples.isEmpty else {
            throw PlaybackError.emptyAudio
        }
        guard sampleRate.isFinite, sampleRate > 0 else {
            throw PlaybackError.invalidSampleRate
        }
        guard samples.count <= Int(UInt32.max) else {
            throw PlaybackError.audioTooLarge
        }
        let allFinite = samples.withUnsafeBufferPointer { buffer in
            for sample in buffer where !sample.isFinite {
                return false
            }
            return true
        }
        guard allFinite else {
            throw PlaybackError.invalidSamples
        }
        let format = try monoFormat(sampleRate: sampleRate)
        guard let buffer = AVAudioPCMBuffer(
            pcmFormat: format,
            frameCapacity: AVAudioFrameCount(samples.count)
        ),
        let channel = buffer.floatChannelData?[0] else {
            throw PlaybackError.audioFormatMismatch
        }
        buffer.frameLength = AVAudioFrameCount(samples.count)
        samples.withUnsafeBufferPointer { source in
            guard let address = source.baseAddress else { return }
            channel.update(from: address, count: samples.count)
        }
        return buffer
    }

    private func monoSamples(from buffer: AVAudioPCMBuffer) throws -> [Float] {
        guard let channels = buffer.floatChannelData,
              buffer.format.channelCount > 0,
              buffer.frameLength > 0 else {
            throw PlaybackError.unsupportedAudioFile
        }
        let channelCount = Int(buffer.format.channelCount)
        let frameCount = Int(buffer.frameLength)
        if channelCount == 1 {
            return Array(
                UnsafeBufferPointer(
                    start: channels[0],
                    count: frameCount
                )
            )
        }

        var samples = [Float](repeating: 0, count: frameCount)
        var scale = 1.0 / Float(channelCount)
        samples.withUnsafeMutableBufferPointer { dst in
            guard let dstBase = dst.baseAddress else { return }
            vDSP_vsmul(channels[0], 1, &scale, dstBase, 1, vDSP_Length(frameCount))
            for channelIndex in 1..<channelCount {
                vDSP_vsma(
                    channels[channelIndex],
                    1,
                    &scale,
                    dstBase,
                    1,
                    dstBase,
                    1,
                    vDSP_Length(frameCount)
                )
            }
        }
        return samples
    }

    private func schedule(
        _ buffer: AVAudioPCMBuffer,
        sourceFrameCount: Int64
    ) {
        let generation = scheduleGeneration
        scheduledBufferCount += 1
        scheduledOutputFrames += Int64(buffer.frameLength)
        player.scheduleBuffer(
            buffer,
            completionCallbackType: .dataPlayedBack
        ) { [weak self] _ in
            Task { @MainActor [weak self] in
                self?.scheduledBufferFinished(
                    generation: generation,
                    frameCount: sourceFrameCount
                )
            }
        }
    }

    private func scheduledBufferFinished(
        generation: Int,
        frameCount: Int64
    ) {
        guard generation == scheduleGeneration else { return }
        scheduledBufferCount = max(scheduledBufferCount - 1, 0)
        frameScheduler?.didComplete(frameCount: frameCount)
        guard !audioGraphNeedsReconfiguration else { return }
        do {
            try scheduleAvailableAudio()
        } catch {
            reportFailure(error)
            return
        }
        finishPlaybackIfReady()
    }

    private func invalidateScheduledAudio() {
        stopTimeline()
        completionWatchdogTask?.cancel()
        completionWatchdogTask = nil
        scheduleGeneration &+= 1
        scheduledBufferCount = 0
        scheduledOutputFrames = 0
        pendingSourceFrames = 0
        timeStretch = nil
        processingIsComplete = false
        renderRate = rate
        if var frameScheduler {
            frameScheduler.reset(startingAt: frameScheduler.nextFrame)
            self.frameScheduler = frameScheduler
        }
        player.stop()
    }

    private func rescheduleAudio(from seconds: TimeInterval) throws {
        let target = min(max(seconds, 0), generatedDuration)
        invalidateScheduledAudio()
        let availableFrameCount = pcmStore?.frameCount ?? 0
        let startFrame = min(
            Int64((target * sampleRate).rounded(.down)),
            availableFrameCount
        )
        scheduleOffset = Double(startFrame) / sampleRate
        frameScheduler?.reset(startingAt: startFrame)
        shouldFadeInNextScheduledBuffer = startFrame < availableFrameCount
        try scheduleAvailableAudio()
    }

    private func scheduleAvailableAudio() throws {
        guard let pcmStore, var frameScheduler, !processingIsComplete else { return }
        defer { self.frameScheduler = frameScheduler }
        if timeStretch == nil {
            renderRate = rate
            timeStretch = try TimeStretchStream(sampleRate: sampleRate, rate: renderRate)
        }
        guard let timeStretch else { return }
        while let range = frameScheduler.nextRange(availableFrameCount: pcmStore.frameCount) {
            let samples = try pcmStore.readFrames(
                startingAt: range.lowerBound,
                count: Int(range.count)
            )
            guard samples.count == range.count else {
                throw CocoaError(.fileReadCorruptFile)
            }
            let output = try timeStretch.process(samples)
            pendingSourceFrames += Int64(range.count)
            frameScheduler.didSchedule(range)
            try scheduleProcessedAudio(output)
        }
        if synthesisIsComplete, frameScheduler.nextFrame == pcmStore.frameCount {
            let tail = try timeStretch.process([], final: true)
            try scheduleProcessedAudio(tail)
            // A unity-rate stream has no delayed output to attach this accounting to.
            if pendingSourceFrames > 0 {
                frameScheduler.didComplete(frameCount: pendingSourceFrames)
                pendingSourceFrames = 0
            }
            processingIsComplete = true
        }
    }

    private func scheduleProcessedAudio(_ output: [Float]) throws {
        guard !output.isEmpty else { return }
        var samples = output
        if shouldFadeInNextScheduledBuffer {
            samples = PCMTransitionRamp.fadeInHead(samples, frameCount: transitionFrameCount)
            shouldFadeInNextScheduledBuffer = false
        }
        let buffer = try makeBuffer(samples: samples, sampleRate: sampleRate)
        if configuredSampleRate == nil {
            try prepareAudioGraph(for: buffer.format)
        } else {
            try ensureEngineRunning()
        }
        try validatePlayerFormat(for: buffer)
        schedule(buffer, sourceFrameCount: pendingSourceFrames)
        pendingSourceFrames = 0
    }

    private func currentPlaybackTime() -> TimeInterval {
        guard player.isPlaying,
              let nodeTime = player.lastRenderTime,
              let playerTime = player.playerTime(forNodeTime: nodeTime),
              playerTime.sampleRate > 0 else {
            return max(elapsed, 0)
        }
        let renderedFrames = max(min(playerTime.sampleTime, scheduledOutputFrames), 0)
        return min(
            max(
                scheduleOffset
                    + Double(renderedFrames) / playerTime.sampleRate * renderRate,
                0
            ),
            generatedDuration
        )
    }

    private func completePlayback() {
        guard state != .finished else { return }
        cancelAudioConfigurationRecovery()
        if audioGraphNeedsReconfiguration {
            configuredSampleRate = nil
            audioGraphNeedsReconfiguration = false
        }
        completionWatchdogTask?.cancel()
        completionWatchdogTask = nil
        invalidateScheduledAudio()
        engine.pause()
        elapsed = generatedDuration
        lastStablePlaybackTime = elapsed
        state = .finished
        updateNowPlaying()
    }

    private func finishPlaybackIfReady() {
        guard hasStoredAudio,
              scheduledBufferCount == 0 else {
            return
        }
        if synthesisIsComplete, processingIsComplete {
            completePlayback()
        } else if state == .playing {
            enterBufferingState()
        }
    }

    private var bufferedDuration: TimeInterval {
        let playbackPosition = state == .playing
            ? currentPlaybackTime()
            : elapsed
        return max(generatedDuration - playbackPosition, 0)
    }

    private var bufferPolicy: PlaybackBufferPolicy {
        PlaybackBufferPolicy(
            mode: playbackMode,
            rate: rate,
            estimator: currentModelID.flatMap {
                performanceByModelID[$0]
            } ?? SynthesisPerformanceEstimator()
        )
    }

    private var transitionFrameCount: Int {
        max(
            Int((sampleRate * PCMStreamConditioner.boundaryDuration).rounded()),
            1
        )
    }

    private func scheduleCompletionWatchdog() {
        completionWatchdogTask?.cancel()
        completionWatchdogTask = nil
        guard synthesisIsComplete,
              state == .playing,
              generatedDuration > 0 else {
            return
        }
        let remaining = max(
            generatedDuration - currentPlaybackTime(),
            0
        )
        let delay = remaining / max(rate, 0.1) + 0.75
        let generation = scheduleGeneration
        completionWatchdogTask = Task { @MainActor [weak self] in
            do {
                try await Task.sleep(for: .seconds(delay))
            } catch {
                return
            }
            guard let self,
                  generation == self.scheduleGeneration,
                  self.state == .playing else {
                return
            }
            self.elapsed = self.currentPlaybackTime()
            let frameTolerance = 1 / max(self.sampleRate, 1)
            if self.elapsed >= self.generatedDuration - frameTolerance
                || (self.processingIsComplete && self.hasRenderedAllScheduledOutput()) {
                self.completePlayback()
            } else {
                self.scheduleCompletionWatchdog()
            }
        }
    }

    private func hasRenderedAllScheduledOutput() -> Bool {
        guard scheduledOutputFrames > 0 else {
            return scheduledBufferCount == 0
        }
        guard let nodeTime = player.lastRenderTime,
              let playerTime = player.playerTime(forNodeTime: nodeTime),
              playerTime.sampleRate > 0 else {
            return scheduledBufferCount == 0
        }
        return playerTime.sampleTime >= scheduledOutputFrames
    }

    private func enterBufferingState() {
        // Restart from the audible source position, including the processor's
        // held-back lookahead, when progressive synthesis catches up.
        elapsed = currentPlaybackTime()
        lastStablePlaybackTime = elapsed
        invalidateScheduledAudio()
        let frame = max(Int64((elapsed * sampleRate).rounded(.down)), 0)
        frameScheduler?.reset(startingAt: frame)
        scheduleOffset = Double(frame) / sampleRate
        shouldFadeInNextScheduledBuffer = true
        state = .buffering
        updateNowPlaying()
    }

    private func startTimeline() {
        timeline.start { [weak self] in
            guard let self, self.state == .playing else { return }
            self.elapsed = self.currentPlaybackTime()
            self.lastStablePlaybackTime = self.elapsed
            self.updateNowPlaying(throttleTimeline: true)
        }
    }

    private func stopTimeline() {
        timeline.stop()
    }

    private func monitorAudioConfiguration() {
        audioConfigurationTask = Task { @MainActor [weak self] in
            guard let engine = self?.engine else { return }
            for await _ in NotificationCenter.default.notifications(
                named: .AVAudioEngineConfigurationChange,
                object: engine
            ) {
                guard !Task.isCancelled, let self else { return }
                self.scheduleAudioConfigurationRecovery()
            }
        }
    }

    var isEngineRunningForTesting: Bool {
        engine.isRunning
    }

    func stopEngineForTesting() {
        engine.stop()
    }

    func handleAudioConfigurationChangeForTesting() {
        scheduleAudioConfigurationRecovery()
    }

    func handleRemoteStopCommand() {
        if let onStopRequested {
            onStopRequested()
        } else {
            stop()
        }
        onExternalControl?()
    }

    private func scheduleAudioConfigurationRecovery() {
        guard !isReconfiguringAudioGraph else {
            return
        }
        // When idle or finished, drop the cached graph sample rate immediately
        // so the next utterance reconfigures AVAudioEngine for the new device.
        // When audio is currently buffered or playing, defer reconfiguration to
        // `recoverAudioConfiguration` (or `finishStopping` / `play` if recovery
        // is canceled early) so progressive `enqueue()` calls during the
        // debounce window never call `player.stop()` and drop scheduled frames.
        guard configuredSampleRate != nil,
              hasStoredAudio,
              state != .idle,
              state != .finished else {
            configuredSampleRate = nil
            audioGraphNeedsReconfiguration = false
            return
        }
        audioGraphNeedsReconfiguration = true
        let previousState = state
        let resumeTime = AudioRouteRecoveryPolicy.stableAnchor(
            lastRendered: lastStablePlaybackTime,
            fallback: elapsed,
            duration: generatedDuration
        )
        audioConfigurationRecoveryGeneration &+= 1
        let generation = audioConfigurationRecoveryGeneration
        audioConfigurationRecoveryTask?.cancel()
        audioConfigurationRecoveryTask = Task { @MainActor [weak self] in
            do {
                try await Task.sleep(
                    for: AudioRouteRecoveryPolicy.debounceDelay
                )
                var lastError: Error?
                for delay in AudioRouteRecoveryPolicy.retryDelays {
                    if delay > .zero {
                        try await Task.sleep(for: delay)
                    }
                    guard let self,
                          generation
                            == self.audioConfigurationRecoveryGeneration,
                          self.hasStoredAudio,
                          self.state != .idle,
                          self.state != .finished else {
                        return
                    }
                    do {
                        try self.recoverAudioConfiguration(
                            from: resumeTime,
                            previousState: previousState
                        )
                        self.audioConfigurationRecoveryTask = nil
                        return
                    } catch {
                        lastError = error
                        guard AudioRouteRecoveryPolicy.canRetry(error) else {
                            break
                        }
                    }
                }
                guard let self,
                      generation
                        == self.audioConfigurationRecoveryGeneration,
                      let lastError else {
                    return
                }
                self.audioConfigurationRecoveryTask = nil
                self.reportFailure(lastError)
            } catch is CancellationError {
                return
            } catch {
                guard let self,
                      generation
                        == self.audioConfigurationRecoveryGeneration else {
                    return
                }
                self.audioConfigurationRecoveryTask = nil
                self.reportFailure(error)
            }
        }
    }

    private func recoverAudioConfiguration(
        from resumeTime: TimeInterval,
        previousState: PlaybackState
    ) throws {
        invalidateScheduledAudio()
        configuredSampleRate = nil
        let format = try monoFormat(sampleRate: sampleRate)
        try configureAudioGraph(for: format)
        try rescheduleAudio(from: resumeTime)
        elapsed = resumeTime
        lastStablePlaybackTime = resumeTime
        if previousState == .playing {
            try startPlayback()
        } else if previousState == .buffering || previousState == .preparing {
            state = hasStoredAudio ? .buffering : previousState
            if synthesisIsComplete || shouldStartWhenBuffered {
                try startPlayback()
            } else {
                updateNowPlaying()
            }
        } else {
            state = previousState == .failed ? .paused : previousState
            updateNowPlaying()
        }
    }

    private func cancelAudioConfigurationRecovery() {
        audioConfigurationRecoveryGeneration &+= 1
        audioConfigurationRecoveryTask?.cancel()
        audioConfigurationRecoveryTask = nil
    }

    private func monoFormat(sampleRate: Double) throws -> AVAudioFormat {
        if let cachedMonoFormat, cachedMonoFormat.sampleRate == sampleRate {
            return cachedMonoFormat
        }
        guard let format = AVAudioFormat(
            commonFormat: .pcmFormatFloat32,
            sampleRate: sampleRate,
            channels: 1,
            interleaved: false
        ) else {
            throw PlaybackError.audioFormatMismatch
        }
        cachedMonoFormat = format
        return format
    }

    private var hasStoredAudio: Bool {
        (pcmStore?.frameCount ?? 0) > 0
    }

    private func makeFrameScheduler(
        sampleRate: Double,
        startingAt startFrame: Int64 = 0
    ) -> PCMFrameScheduler {
        PCMFrameScheduler(
            sampleRate: sampleRate,
            horizonDuration: Self.schedulingHorizon,
            chunkDuration: Self.schedulingChunkDuration,
            startingAt: startFrame
        )
    }

    private func importAudioFile(_ file: AVAudioFile) throws {
        guard let buffer = AVAudioPCMBuffer(
            pcmFormat: file.processingFormat,
            frameCapacity: AVAudioFrameCount(Self.fileReadFrameCount)
        ) else {
            throw PlaybackError.unsupportedAudioFile
        }

        while file.framePosition < file.length {
            let remaining = file.length - file.framePosition
            let frameCount = AVAudioFrameCount(
                min(
                    remaining,
                    AVAudioFramePosition(Self.fileReadFrameCount)
                )
            )
            try file.read(into: buffer, frameCount: frameCount)
            guard buffer.frameLength > 0 else { break }
            let samples = try monoSamples(from: buffer)
            try pcmStore?.append(samples)
            appendAmplitudeSamples(samples)
        }
    }

    private func sampleRatesMatch(_ lhs: Double, _ rhs: Double) -> Bool {
        abs(lhs - rhs) < 0.5
    }

    private func reportFailure(_ error: Error, shouldResume: Bool = false) {
        cancelAudioConfigurationRecovery()
        stopTimeline()
        if shouldResume {
            elapsed = currentPlaybackTime()
        }
        player.pause()
        let message = (error as? LocalizedError)?.errorDescription
            ?? "Audio playback failed."
        failureMessage = message
        state = .failed
        updateNowPlaying()
        onFailure?(message)
    }

    private func resetAmplitudeAnalysis(sampleRate: Double) {
        amplitudeWindows.removeAll(keepingCapacity: false)
        amplitudePendingEnergy = 0
        amplitudePendingSampleCount = 0
        amplitudeWindowFrameCount = max(Int(sampleRate / 20), 1)
        amplitudes.removeAll(keepingCapacity: false)
        amplitudeBucketDuration = 0
    }

    private func appendAmplitudeSamples(_ samples: [Float]) {
        guard !samples.isEmpty else { return }
        var windowsAdded = 0
        samples.withUnsafeBufferPointer { buffer in
            guard let base = buffer.baseAddress else { return }
            var offset = 0
            let total = buffer.count
            while offset < total {
                let needed = amplitudeWindowFrameCount - amplitudePendingSampleCount
                let take = min(needed, total - offset)
                var sumOfSquares: Float = 0
                vDSP_svesq(base.advanced(by: offset), 1, &sumOfSquares, vDSP_Length(take))
                amplitudePendingEnergy += Double(sumOfSquares)
                amplitudePendingSampleCount += take
                offset += take
                if amplitudePendingSampleCount >= amplitudeWindowFrameCount {
                    amplitudeWindows.append(
                        Float(
                            sqrt(
                                amplitudePendingEnergy
                                    / Double(amplitudePendingSampleCount)
                            )
                        )
                    )
                    amplitudePendingEnergy = 0
                    amplitudePendingSampleCount = 0
                    windowsAdded += 1
                    compactAmplitudeWindowsIfNeeded()
                }
            }
        }
        if windowsAdded > 0 {
            let display = Self.displayAmplitudeBuckets(
                from: amplitudeWindows,
                windowDuration: Double(amplitudeWindowFrameCount) / sampleRate,
                maximumCount: Self.displayAmplitudeBucketCount
            )
            amplitudes = display.amplitudes
            amplitudeBucketDuration = display.bucketDuration
        }
    }

    private func compactAmplitudeWindowsIfNeeded() {
        // Compact at an even count so every pair is complete and the pending
        // partial window starts exactly on a doubled-window boundary.
        guard amplitudeWindows.count >= 4_096 else { return }
        var compacted: [Float] = []
        compacted.reserveCapacity((amplitudeWindows.count + 1) / 2)
        var index = 0
        while index < amplitudeWindows.count {
            let first = amplitudeWindows[index]
            if index + 1 < amplitudeWindows.count {
                let second = amplitudeWindows[index + 1]
                compacted.append(
                    sqrt((first * first + second * second) / 2)
                )
            } else {
                compacted.append(first)
            }
            index += 2
        }
        amplitudeWindows = compacted
        amplitudeWindowFrameCount *= 2
    }

    struct DisplayAmplitudes: Equatable, Sendable {
        var amplitudes: [Float]
        var bucketDuration: TimeInterval
    }

    /// Groups RMS windows into buckets of a fixed power-of-two number of
    /// windows, so each bucket covers a fixed span of audio. Appending audio only
    /// changes the trailing (partial) bucket; the grouping doubles, merging
    /// neighbours exactly, only when the bucket count would exceed `maximumCount`.
    nonisolated static func displayAmplitudeBuckets(
        from windows: [Float],
        windowDuration: TimeInterval,
        maximumCount: Int
    ) -> DisplayAmplitudes {
        guard !windows.isEmpty, maximumCount > 0, windowDuration > 0 else {
            return DisplayAmplitudes(amplitudes: [], bucketDuration: 0)
        }
        let total = windows.count
        var group = 1
        while (total + group - 1) / group > maximumCount {
            group *= 2
        }
        guard group > 1 else {
            return DisplayAmplitudes(amplitudes: windows, bucketDuration: windowDuration)
        }

        let count = (total + group - 1) / group
        var result = [Float](repeating: 0, count: count)
        windows.withUnsafeBufferPointer { buffer in
            guard let base = buffer.baseAddress else { return }
            for bucketIndex in 0..<count {
                let first = bucketIndex * group
                let last = min(first + group, total)
                var energy = 0.0
                for windowIndex in first..<last {
                    let sample = Double(base[windowIndex])
                    energy += sample * sample
                }
                result[bucketIndex] = Float(sqrt(energy / Double(last - first)))
            }
        }
        return DisplayAmplitudes(
            amplitudes: result,
            bucketDuration: windowDuration * Double(group)
        )
    }

    private func configureRemoteCommands() {
        let commands = MPRemoteCommandCenter.shared()
        func register(
            _ command: MPRemoteCommand,
            handler: @escaping (MPRemoteCommandEvent) -> MPRemoteCommandHandlerStatus
        ) {
            let target = command.addTarget(handler: handler)
            remoteCommandTargets.append((command, target))
        }
        register(commands.playCommand) { [weak self] _ in
            Task { @MainActor in
                guard let self else { return }
                self.play()
                self.onExternalControl?()
            }
            return .success
        }
        register(commands.pauseCommand) { [weak self] _ in
            Task { @MainActor in
                guard let self else { return }
                self.pause()
                self.onExternalControl?()
            }
            return .success
        }
        register(commands.togglePlayPauseCommand) { [weak self] _ in
            Task { @MainActor in
                guard let self else { return }
                if self.state == .playing {
                    self.pause()
                } else {
                    self.play()
                }
                self.onExternalControl?()
            }
            return .success
        }
        register(commands.stopCommand) { [weak self] _ in
            Task { @MainActor in
                guard let self else { return }
                self.handleRemoteStopCommand()
            }
            return .success
        }
        register(commands.nextTrackCommand) { [weak self] _ in
            Task { @MainActor in
                guard let self else { return }
                self.skip(by: self.forwardSkipInterval)
                self.onExternalControl?()
            }
            return .success
        }
        register(commands.previousTrackCommand) { [weak self] _ in
            Task { @MainActor in
                guard let self else { return }
                self.skip(by: -self.backwardSkipInterval)
                self.onExternalControl?()
            }
            return .success
        }
        commands.skipBackwardCommand.preferredIntervals = [
            NSNumber(value: backwardSkipInterval)
        ]
        register(commands.skipBackwardCommand) { [weak self] _ in
            Task { @MainActor in
                guard let self else { return }
                self.skip(by: -self.backwardSkipInterval)
                self.onExternalControl?()
            }
            return .success
        }
        commands.skipForwardCommand.preferredIntervals = [
            NSNumber(value: forwardSkipInterval)
        ]
        register(commands.skipForwardCommand) { [weak self] _ in
            Task { @MainActor in
                guard let self else { return }
                self.skip(by: self.forwardSkipInterval)
                self.onExternalControl?()
            }
            return .success
        }
        register(commands.changePlaybackPositionCommand) { [weak self] event in
            guard let position = event as? MPChangePlaybackPositionCommandEvent else {
                return .commandFailed
            }
            Task { @MainActor in
                guard let self else { return }
                self.seek(to: position.positionTime)
                self.onExternalControl?()
            }
            return .success
        }
        commands.changePlaybackRateCommand.supportedPlaybackRates =
            PlaybackRate.presets.map { NSNumber(value: $0) }
        register(commands.changePlaybackRateCommand) { [weak self] event in
            guard let rateEvent = event as? MPChangePlaybackRateCommandEvent,
                  PlaybackRate.isSupported(
                    Double(rateEvent.playbackRate)
                  ) else {
                return .commandFailed
            }
            Task { @MainActor in
                guard let self else { return }
                self.rate = PlaybackRate.normalized(
                    Double(rateEvent.playbackRate)
                )
                self.onExternalControl?()
            }
            return .success
        }
    }

    private func updateNowPlaying(throttleTimeline: Bool = false) {
        guard state != .idle else { return }
        if throttleTimeline,
           Date.now.timeIntervalSince(lastNowPlayingTimelineUpdate) < 0.5 {
            return
        }
        lastNowPlayingTimelineUpdate = .now
        MPNowPlayingInfoCenter.default().nowPlayingInfo = [
            MPMediaItemPropertyTitle: showTitleInNowPlaying && !currentTitle.isEmpty
                ? currentTitle
                : "Say It",
            MPMediaItemPropertyPlaybackDuration: generatedDuration,
            MPNowPlayingInfoPropertyElapsedPlaybackTime: elapsed,
            MPNowPlayingInfoPropertyPlaybackRate: state == .playing ? rate : 0
        ]
    }
}

extension PlaybackController {
    @MainActor
    final class TimelineDriver {
        typealias Sleep = @Sendable (Duration) async throws -> Void

        static let interval = Duration.milliseconds(250)

        private let sleep: Sleep
        private var task: Task<Void, Never>?
        private var generation: UInt64 = 0

        var isActive: Bool {
            task != nil
        }

        init(
            sleep: @escaping Sleep = { duration in
                try await Task.sleep(for: duration)
            }
        ) {
            self.sleep = sleep
        }

        deinit {
            task?.cancel()
        }

        func start(
            onTick: @escaping @MainActor @Sendable () -> Void
        ) {
            guard task == nil else { return }
            generation &+= 1
            let activeGeneration = generation
            let sleep = self.sleep
            task = Task { @MainActor [weak self] in
                do {
                    while !Task.isCancelled {
                        try await sleep(Self.interval)
                        try Task.checkCancellation()
                        guard self?.generation == activeGeneration else {
                            return
                        }
                        onTick()
                    }
                } catch {
                    // Cancellation and clock failures both end this cadence.
                }
                self?.clearIfCurrent(activeGeneration)
            }
        }

        func stop() {
            generation &+= 1
            task?.cancel()
            task = nil
        }

        private func clearIfCurrent(_ completedGeneration: UInt64) {
            guard generation == completedGeneration else { return }
            task = nil
        }
    }
}
