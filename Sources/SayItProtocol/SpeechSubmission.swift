import Foundation

public struct SpeechSubmission: Codable, Sendable {
    public let text: String
    public let inputFormat: InputFormat
    public let representationData: Data?
    public let source: SpeechJobSource
    public let modelID: String?
    public let voice: String?
    public let voiceSelection: VoiceSelection?
    public let language: String?
    public let voiceDescription: String?
    public let speakingPace: Double?
    public let playbackRate: Double?
    /// Nil preserves playback for submissions from older clients and journals.
    public let playbackEnabled: Bool?
    public let queuePolicy: QueuePolicy
    public let permitsLongText: Bool
    /// Nil uses the service's configured text cleanup and pronunciation settings.
    public let textPreprocessingMode: TextPreprocessingMode?
    /// Nil follows `textPreprocessingMode` or the service's configured setting.
    public let pronunciationDictionaryEnabled: Bool?

    public init(
        text: String,
        inputFormat: InputFormat = .plainText,
        representationData: Data? = nil,
        source: SpeechJobSource,
        modelID: String? = nil,
        voice: String? = nil,
        voiceSelection: VoiceSelection? = nil,
        language: String? = nil,
        voiceDescription: String? = nil,
        speakingPace: Double? = nil,
        playbackRate: Double? = nil,
        playbackEnabled: Bool? = nil,
        queuePolicy: QueuePolicy = .enqueue,
        permitsLongText: Bool = false,
        textPreprocessingMode: TextPreprocessingMode? = nil,
        pronunciationDictionaryEnabled: Bool? = nil
    ) {
        self.text = text
        self.inputFormat = inputFormat
        self.representationData = representationData
        self.source = source
        self.modelID = modelID
        self.voice = voice
        self.voiceSelection = voiceSelection
        self.language = language
        self.voiceDescription = voiceDescription
        self.speakingPace = speakingPace
        self.playbackRate = playbackRate
        self.playbackEnabled = playbackEnabled
        self.queuePolicy = queuePolicy
        self.permitsLongText = permitsLongText
        self.textPreprocessingMode = textPreprocessingMode
        self.pronunciationDictionaryEnabled = pronunciationDictionaryEnabled
    }
}
