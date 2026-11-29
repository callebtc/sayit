import Foundation

public struct VoiceTuningParameter: Codable, Equatable, Sendable {
    public let key: String
    public let title: String
    public let range: ClosedRange<Double>
    public let step: Double

    public init(
        key: String,
        title: String,
        range: ClosedRange<Double>,
        step: Double
    ) {
        self.key = key
        self.title = title
        self.range = range
        self.step = step
    }

    public func clamped(_ value: Double) -> Double {
        let stepped = (value / step).rounded() * step
        return min(max(stepped, range.lowerBound), range.upperBound)
    }
}

public enum VoiceTuningSpace {
    public static func parameters(modelType: String) -> [VoiceTuningParameter] {
        switch modelType.lowercased() {
        case "qwen3_tts":
            [
                VoiceTuningParameter(
                    key: "temperature",
                    title: "Temperature",
                    range: 0.2...1.2,
                    step: 0.05
                ),
                VoiceTuningParameter(
                    key: "topP",
                    title: "Top P",
                    range: 0.5...1,
                    step: 0.05
                ),
                VoiceTuningParameter(
                    key: "topK",
                    title: "Top K",
                    range: 0...100,
                    step: 1
                ),
                VoiceTuningParameter(
                    key: "repetitionPenalty",
                    title: "Repetition",
                    range: 0.9...1.5,
                    step: 0.05
                )
            ]
        case "fish_speech":
            [
                VoiceTuningParameter(
                    key: "temperature",
                    title: "Temperature",
                    range: 0.2...1.2,
                    step: 0.05
                ),
                VoiceTuningParameter(
                    key: "topP",
                    title: "Top P",
                    range: 0.5...1,
                    step: 0.05
                ),
                VoiceTuningParameter(
                    key: "topK",
                    title: "Top K",
                    range: 0...100,
                    step: 1
                )
            ]
        case "chatterbox":
            [
                VoiceTuningParameter(
                    key: "temperature",
                    title: "Temperature",
                    range: 0.2...1.2,
                    step: 0.05
                ),
                VoiceTuningParameter(
                    key: "cfg",
                    title: "CFG",
                    range: 0...1,
                    step: 0.05
                ),
                VoiceTuningParameter(
                    key: "exaggeration",
                    title: "Exaggeration",
                    range: 0...1,
                    step: 0.05
                )
            ]
        case "omnivoice":
            [
                VoiceTuningParameter(
                    key: "diffusionSteps",
                    title: "Diffusion Steps",
                    range: 8...64,
                    step: 1
                ),
                VoiceTuningParameter(
                    key: "guidance",
                    title: "Guidance",
                    range: 1...5,
                    step: 0.1
                ),
                VoiceTuningParameter(
                    key: "positionTemperature",
                    title: "Position Temperature",
                    range: 0...10,
                    step: 0.25
                ),
                VoiceTuningParameter(
                    key: "classTemperature",
                    title: "Class Temperature",
                    range: 0...2,
                    step: 0.05
                ),
                VoiceTuningParameter(
                    key: "timeShift",
                    title: "Time Shift",
                    range: 0...1,
                    step: 0.02
                )
            ]
        case "zonos3", "zonos3_mini":
            [
                VoiceTuningParameter(
                    key: "temperature",
                    title: "Temperature",
                    range: 0.3...1.2,
                    step: 0.05
                ),
                VoiceTuningParameter(
                    key: "topP",
                    title: "Top P",
                    range: 0.5...1,
                    step: 0.05
                ),
                VoiceTuningParameter(
                    key: "topK",
                    title: "Top K",
                    range: 20...120,
                    step: 5
                ),
                VoiceTuningParameter(
                    key: "repetitionPenalty",
                    title: "Repetition",
                    range: 1.2...3.0,
                    step: 0.1
                ),
                VoiceTuningParameter(
                    key: "speakerCFG",
                    title: "Speaker Guidance",
                    range: 1.0...3.0,
                    step: 0.1
                )
            ]
        case "voxcpm2", "vox_cpm2":
            [
                VoiceTuningParameter(
                    key: "temperature",
                    title: "Temperature",
                    range: 0.4...1.4,
                    step: 0.05
                )
            ]
        case "ming_dense", "dense":
            [
                VoiceTuningParameter(
                    key: "cfgScale",
                    title: "Guidance",
                    range: 1.0...4.0,
                    step: 0.1
                ),
                VoiceTuningParameter(
                    key: "flowSteps",
                    title: "Flow Steps",
                    range: 6...20,
                    step: 1
                )
            ]
        case "ming_tiny", "lingv3_tts":
            [
                VoiceTuningParameter(
                    key: "cfgScale",
                    title: "Guidance",
                    range: 1.0...4.0,
                    step: 0.1
                ),
                VoiceTuningParameter(
                    key: "diffusionSteps",
                    title: "Diffusion Steps",
                    range: 6...20,
                    step: 1
                )
            ]
        case "vibevoice":
            [
                VoiceTuningParameter(
                    key: "temperature",
                    title: "Temperature",
                    range: 0.3...1.2,
                    step: 0.05
                )
            ]
        case "voxtral_tts":
            [
                VoiceTuningParameter(
                    key: "denoisingSteps",
                    title: "Denoising Steps",
                    range: 4...16,
                    step: 1
                ),
                VoiceTuningParameter(
                    key: "guidanceScale",
                    title: "Guidance",
                    range: 0.5...2.5,
                    step: 0.1
                )
            ]
        case "higgs_audio_v3", "higgs_multimodal_qwen3":
            [
                VoiceTuningParameter(
                    key: "temperature",
                    title: "Temperature",
                    range: 0.3...1.2,
                    step: 0.05
                ),
                VoiceTuningParameter(
                    key: "topP",
                    title: "Top P",
                    range: 0.6...1,
                    step: 0.05
                )
            ]
        default:
            []
        }
    }

    public static func ranges(
        modelType: String
    ) -> [String: ClosedRange<Double>] {
        Dictionary(
            uniqueKeysWithValues: parameters(modelType: modelType).map {
                ($0.key, $0.range)
            }
        )
    }

    public static func defaults(
        modelType: String,
        preset: VoiceTuningPreset
    ) -> [String: Double] {
        switch (modelType.lowercased(), preset) {
        case ("qwen3_tts", .faithful):
            [
                "temperature": 0.45,
                "topP": 0.75,
                "topK": 20,
                "repetitionPenalty": 1.3
            ]
        case ("qwen3_tts", .natural):
            [
                "temperature": 0.65,
                "topP": 0.9,
                "topK": 40,
                "repetitionPenalty": 1.2
            ]
        case ("qwen3_tts", .expressive):
            [
                "temperature": 0.85,
                "topP": 0.95,
                "topK": 50,
                "repetitionPenalty": 1.2
            ]
        case ("fish_speech", .faithful):
            ["temperature": 0.55, "topP": 0.65, "topK": 20]
        case ("fish_speech", .natural):
            ["temperature": 0.7, "topP": 0.8, "topK": 35]
        case ("fish_speech", .expressive):
            ["temperature": 0.9, "topP": 0.9, "topK": 50]
        case ("chatterbox", .faithful):
            ["temperature": 0.55, "cfg": 0.65, "exaggeration": 0.25]
        case ("chatterbox", .natural):
            ["temperature": 0.8, "cfg": 0.5, "exaggeration": 0.5]
        case ("chatterbox", .expressive):
            ["temperature": 1, "cfg": 0.35, "exaggeration": 0.8]
        case ("omnivoice", .faithful):
            [
                "diffusionSteps": 48,
                "guidance": 2.8,
                "positionTemperature": 3.5,
                "classTemperature": 0,
                "timeShift": 0.08
            ]
        case ("omnivoice", .natural):
            [
                "diffusionSteps": 32,
                "guidance": 2,
                "positionTemperature": 5,
                "classTemperature": 0,
                "timeShift": 0.1
            ]
        case ("omnivoice", .expressive):
            [
                "diffusionSteps": 28,
                "guidance": 1.6,
                "positionTemperature": 7,
                "classTemperature": 0.35,
                "timeShift": 0.18
            ]
        case ("zonos3", .faithful), ("zonos3_mini", .faithful):
            [
                "temperature": 0.55,
                "topP": 0.6,
                "topK": 40,
                "repetitionPenalty": 2.6,
                "speakerCFG": 1.8
            ]
        case ("zonos3", .natural), ("zonos3_mini", .natural):
            [
                "temperature": 0.75,
                "topP": 0.7,
                "topK": 80,
                "repetitionPenalty": 2.4,
                "speakerCFG": 1.2
            ]
        case ("zonos3", .expressive), ("zonos3_mini", .expressive):
            [
                "temperature": 0.95,
                "topP": 0.85,
                "topK": 100,
                "repetitionPenalty": 2.0,
                "speakerCFG": 1.0
            ]
        case ("voxcpm2", .faithful), ("vox_cpm2", .faithful):
            ["temperature": 0.75]
        case ("voxcpm2", .natural), ("vox_cpm2", .natural):
            ["temperature": 1.0]
        case ("voxcpm2", .expressive), ("vox_cpm2", .expressive):
            ["temperature": 1.2]
        case ("ming_dense", .faithful), ("dense", .faithful):
            ["cfgScale": 2.6, "flowSteps": 14]
        case ("ming_dense", .natural), ("dense", .natural):
            ["cfgScale": 2.0, "flowSteps": 10]
        case ("ming_dense", .expressive), ("dense", .expressive):
            ["cfgScale": 1.5, "flowSteps": 8]
        case ("ming_tiny", .faithful), ("lingv3_tts", .faithful):
            ["cfgScale": 2.6, "diffusionSteps": 14]
        case ("ming_tiny", .natural), ("lingv3_tts", .natural):
            ["cfgScale": 2.0, "diffusionSteps": 10]
        case ("ming_tiny", .expressive), ("lingv3_tts", .expressive):
            ["cfgScale": 1.5, "diffusionSteps": 8]
        case ("vibevoice", .faithful):
            ["temperature": 0.5]
        case ("vibevoice", .natural):
            ["temperature": 0.7]
        case ("vibevoice", .expressive):
            ["temperature": 0.95]
        case ("voxtral_tts", .faithful):
            ["denoisingSteps": 12, "guidanceScale": 1.6]
        case ("voxtral_tts", .natural):
            ["denoisingSteps": 8, "guidanceScale": 1.2]
        case ("voxtral_tts", .expressive):
            ["denoisingSteps": 6, "guidanceScale": 0.9]
        case ("higgs_audio_v3", .faithful), ("higgs_multimodal_qwen3", .faithful):
            ["temperature": 0.5, "topP": 0.8]
        case ("higgs_audio_v3", .natural), ("higgs_multimodal_qwen3", .natural):
            ["temperature": 0.7, "topP": 0.95]
        case ("higgs_audio_v3", .expressive), ("higgs_multimodal_qwen3", .expressive):
            ["temperature": 0.95, "topP": 0.95]
        default:
            [:]
        }
    }

    public static func interpolated(
        modelType: String,
        position: Double
    ) -> VoiceTuning {
        let clamped = min(max(position, 0), 1)
        let from = defaults(
            modelType: modelType,
            preset: clamped <= 0.5 ? .faithful : .natural
        )
        let to = defaults(
            modelType: modelType,
            preset: clamped <= 0.5 ? .natural : .expressive
        )
        let fraction = clamped <= 0.5
            ? clamped * 2
            : (clamped - 0.5) * 2
        var values: [String: Double] = [:]
        for parameter in parameters(modelType: modelType) {
            let lower = from[parameter.key] ?? parameter.range.lowerBound
            let upper = to[parameter.key] ?? parameter.range.upperBound
            values[parameter.key] = parameter.clamped(
                lower + (upper - lower) * fraction
            )
        }
        return VoiceTuning(
            preset: nearestPreset(position: clamped),
            parameters: values
        )
    }

    public static func randomized(
        modelType: String
    ) -> VoiceTuning {
        var values: [String: Double] = [:]
        for parameter in parameters(modelType: modelType) {
            values[parameter.key] = parameter.clamped(
                Double.random(in: parameter.range)
            )
        }
        return VoiceTuning(preset: .natural, parameters: values)
    }

    public static func nearestPreset(
        position: Double
    ) -> VoiceTuningPreset {
        switch position {
        case ..<0.25: .faithful
        case ..<0.75: .natural
        default: .expressive
        }
    }
}
