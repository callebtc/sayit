import Foundation
@preconcurrency import MLX
import MLXAudioCore
@preconcurrency import MLXAudioTTS
import MLXNN
import SpeechSynthesizer
import SupertonicTTS

/// Bridges the pinned native Supertonic 3 ONNX engine to Say It's serialized synthesis pipeline.
final class SupertonicLibraryModel: Module, SpeechGenerationModel, @unchecked Sendable {
    let sampleRate = 44_100
    var speed: Float = 1.0

    private let engine: SupertonicEngine
    private let defaultVoiceID = "F1"

    private init(engine: SupertonicEngine) {
        self.engine = engine
        super.init()
    }

    static func fromDirectory(_ directory: URL) async throws -> SupertonicLibraryModel {
        let engine = SupertonicEngine(
            modelDirectory: directory,
            steps: SupertonicEngine.defaultSteps
        )
        try await engine.prepare(onProgress: nil)
        try Task.checkCancellation()
        return SupertonicLibraryModel(engine: engine)
    }

    var defaultGenerationParameters: GenerateParameters {
        GenerateParameters(maxTokens: 1024, temperature: 0, topP: 1, topK: 1)
    }

    func generate(
        text: String,
        voice: String?,
        refAudio: MaterializedArray?,
        refText: String?,
        language: String?,
        generationParameters: GenerateParameters
    ) async throws -> MaterializedArray {
        _ = (refAudio, refText, generationParameters)
        try Task.checkCancellation()
        let samples = try await synthesizeSamples(
            text: text,
            voice: voice,
            language: language
        )
        try Task.checkCancellation()
        return MLXArray(samples).materialized()
    }

    func generateStream(
        text: String,
        voice: String?,
        refAudio: MaterializedArray?,
        refText: String?,
        language: String?,
        generationParameters: GenerateParameters
    ) -> AsyncThrowingStream<AudioGeneration, Error> {
        generateStream(
            text: text,
            voice: voice,
            refAudio: refAudio,
            refText: refText,
            language: language,
            generationParameters: generationParameters,
            streamingInterval: 0.8
        )
    }

    func generateStream(
        text: String,
        voice: String?,
        refAudio: MaterializedArray?,
        refText: String?,
        language: String?,
        generationParameters: GenerateParameters,
        streamingInterval: Double
    ) -> AsyncThrowingStream<AudioGeneration, Error> {
        _ = (refAudio, refText, generationParameters, streamingInterval)
        return AsyncThrowingStream { continuation in
            let task = Task {
                do {
                    let samples = try await self.synthesizeSamples(
                        text: text,
                        voice: voice,
                        language: language
                    )
                    try Task.checkCancellation()
                    continuation.yield(.audio(MLXArray(samples)))
                    continuation.finish()
                } catch {
                    continuation.finish(
                        throwing: Task.isCancelled ? CancellationError() : error
                    )
                }
            }
            continuation.onTermination = { @Sendable _ in task.cancel() }
        }
    }

    private func synthesizeSamples(
        text: String,
        voice: String?,
        language: String?
    ) async throws -> [Float] {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else {
            throw SynthesisError.generatedNoAudio
        }
        let voiceID = voice?.trimmingCharacters(in: .whitespacesAndNewlines)
        let resolvedVoiceID = (voiceID?.isEmpty == false ? voiceID : nil) ?? defaultVoiceID
        let ttsVoice = TTSVoice(
            id: resolvedVoiceID,
            name: resolvedVoiceID,
            language: language ?? "multi",
            model: .supertonic
        )
        let options = SynthesisOptions(
            voice: ttsVoice,
            rate: Double(max(speed, 0.25))
        )
        let spoken = try await engine.synthesize(trimmed, options: options)
        guard !spoken.samples.isEmpty, spoken.samples.allSatisfy(\.isFinite) else {
            throw SynthesisError.generatedNoAudio
        }
        return spoken.samples
    }
}
