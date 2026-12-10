import Foundation

/// A single pronunciation dictionary entry compatible with SpeakIt's JSON schema:
/// - `"kube control"` (sound-alike string)
/// - `{ "say": "git hub" }` or `{ "say": "git hub", "phonemes": "..." }`
/// - `{ "phonemes": "..." }` (reserved for future phoneme injection; no sound-alike today)
/// - `""`, `null`, or `{}` (suppresses a lower-layer entry)
public enum PronunciationEntry: Equatable, Sendable, Codable {
    case say(String)
    case phonemes(String)
    case sayWithPhonemes(say: String, phonemes: String)
    case suppress

    /// The trimmed sound-alike spelling to speak, or `nil` when this entry
    /// suppresses a lower layer or provides phonemes only.
    public var spokenReplacement: String? {
        switch self {
        case .say(let value), .sayWithPhonemes(let value, _):
            let trimmed = value.trimmingCharacters(in: .whitespacesAndNewlines)
            return trimmed.isEmpty ? nil : trimmed
        case .phonemes, .suppress:
            return nil
        }
    }

    private enum ObjectKeys: String, CodingKey {
        case say
        case phonemes
    }

    public init(from decoder: any Decoder) throws {
        if let single = try? decoder.singleValueContainer() {
            if single.decodeNil() {
                self = .suppress
                return
            }
            if let string = try? single.decode(String.self) {
                let trimmed = string.trimmingCharacters(in: .whitespacesAndNewlines)
                self = trimmed.isEmpty ? .suppress : .say(trimmed)
                return
            }
        }
        let container = try decoder.container(keyedBy: ObjectKeys.self)
        let rawSay = try container.decodeIfPresent(String.self, forKey: .say)?
            .trimmingCharacters(in: .whitespacesAndNewlines)
        let rawPhonemes = try container.decodeIfPresent(String.self, forKey: .phonemes)?
            .trimmingCharacters(in: .whitespacesAndNewlines)
        let say = rawSay?.isEmpty == false ? rawSay : nil
        let phonemes = rawPhonemes?.isEmpty == false ? rawPhonemes : nil

        switch (say, phonemes) {
        case (let say?, let phonemes?):
            self = .sayWithPhonemes(say: say, phonemes: phonemes)
        case (let say?, nil):
            self = .say(say)
        case (nil, let phonemes?):
            self = .phonemes(phonemes)
        case (nil, nil):
            self = .suppress
        }
    }

    public func encode(to encoder: any Encoder) throws {
        switch self {
        case .say(let value):
            var container = encoder.singleValueContainer()
            try container.encode(value)
        case .phonemes(let value):
            var container = encoder.container(keyedBy: ObjectKeys.self)
            try container.encode(value, forKey: .phonemes)
        case .sayWithPhonemes(let say, let phonemes):
            var container = encoder.container(keyedBy: ObjectKeys.self)
            try container.encode(say, forKey: .say)
            try container.encode(phonemes, forKey: .phonemes)
        case .suppress:
            var container = encoder.singleValueContainer()
            try container.encode("")
        }
    }
}
