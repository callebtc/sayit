import Foundation

public struct PlaybackSnapshot: Codable, Sendable {
    public let state: String
    public let elapsed: TimeInterval
    public let generatedDuration: TimeInterval
    public let estimatedDuration: TimeInterval
    public let rate: Double
    public let volume: Double
    public let currentTitle: String
    public let modelID: String?
    public let amplitudes: [Float]
    /// Audio duration each amplitude bucket covers; zero means the buckets
    /// evenly span `generatedDuration` (older backends).
    public let amplitudeBucketDuration: TimeInterval
    public let spokenText: String
    public let spokenChunks: [PlaybackTextChunk]
    public let includesContent: Bool
    public let includesWaveform: Bool
    public let includesTiming: Bool
    /// Replace the timing suffix from this index; zero also handles reset/replay.
    public let timingStartIndex: Int

    public init(
        state: String = "idle",
        elapsed: TimeInterval = 0,
        generatedDuration: TimeInterval = 0,
        estimatedDuration: TimeInterval = 0,
        rate: Double = 1,
        volume: Double = 1,
        currentTitle: String = "",
        modelID: String? = nil,
        amplitudes: [Float] = [],
        amplitudeBucketDuration: TimeInterval = 0,
        spokenText: String = "",
        spokenChunks: [PlaybackTextChunk] = [],
        includesContent: Bool = true,
        includesWaveform: Bool? = nil,
        includesTiming: Bool? = nil,
        timingStartIndex: Int = 0
    ) {
        self.state = state
        self.elapsed = elapsed
        self.generatedDuration = generatedDuration
        self.estimatedDuration = estimatedDuration
        self.rate = rate
        self.volume = volume
        self.currentTitle = currentTitle
        self.modelID = modelID
        self.amplitudes = amplitudes
        self.amplitudeBucketDuration = amplitudeBucketDuration
        self.spokenText = spokenText
        self.spokenChunks = spokenChunks
        self.includesContent = includesContent
        self.includesWaveform = includesWaveform ?? includesContent
        self.includesTiming = includesTiming ?? includesContent
        self.timingStartIndex = timingStartIndex
    }

    private enum CodingKeys: String, CodingKey {
        case state
        case elapsed
        case generatedDuration
        case estimatedDuration
        case rate
        case volume
        case currentTitle
        case modelID
        case amplitudes
        case amplitudeBucketDuration
        case spokenText
        case spokenChunks
        case includesContent
        case includesWaveform
        case includesTiming
        case timingStartIndex
    }

    public init(from decoder: any Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        state = try container.decode(String.self, forKey: .state)
        elapsed = try container.decode(TimeInterval.self, forKey: .elapsed)
        generatedDuration = try container.decode(
            TimeInterval.self,
            forKey: .generatedDuration
        )
        estimatedDuration = try container.decode(
            TimeInterval.self,
            forKey: .estimatedDuration
        )
        rate = try container.decode(Double.self, forKey: .rate)
        volume = try container.decodeIfPresent(Double.self, forKey: .volume)
            ?? 1
        currentTitle = try container.decode(
            String.self,
            forKey: .currentTitle
        )
        modelID = try container.decodeIfPresent(
            String.self,
            forKey: .modelID
        )
        amplitudes = try container.decode(
            [Float].self,
            forKey: .amplitudes
        )
        amplitudeBucketDuration = try container.decodeIfPresent(
            TimeInterval.self,
            forKey: .amplitudeBucketDuration
        ) ?? 0
        spokenText = try container.decode(String.self, forKey: .spokenText)
        spokenChunks = try container.decode(
            [PlaybackTextChunk].self,
            forKey: .spokenChunks
        )
        includesContent = try container.decodeIfPresent(
            Bool.self,
            forKey: .includesContent
        ) ?? true
        includesWaveform = try container.decodeIfPresent(Bool.self, forKey: .includesWaveform)
            ?? includesContent
        includesTiming = try container.decodeIfPresent(Bool.self, forKey: .includesTiming)
            ?? includesContent
        timingStartIndex = try container.decodeIfPresent(Int.self, forKey: .timingStartIndex) ?? 0
    }
}
