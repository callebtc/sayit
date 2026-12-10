import Foundation

/// Synthesis-time pronunciation dictionary configuration passed on a `SpeechRequest`.
/// All features default off so existing synthesis behavior is unchanged unless opted in.
public struct PronunciationOptions: Equatable, Sendable {
    public var isEnabled: Bool
    public var splitIdentifiers: Bool
    public var userDictionaryURL: URL?

    public init(
        isEnabled: Bool = false,
        splitIdentifiers: Bool = false,
        userDictionaryURL: URL? = nil
    ) {
        self.isEnabled = isEnabled
        self.splitIdentifiers = splitIdentifiers
        self.userDictionaryURL = userDictionaryURL
    }
}
