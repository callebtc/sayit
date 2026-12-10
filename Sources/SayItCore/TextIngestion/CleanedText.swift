import Foundation

public struct CleanedText: Codable, Equatable, Sendable {
    public let text: String
    public let title: String
    public let characterCount: Int
    public let detectedLanguage: String?
    public let cleanupSummary: CleanupSummary
    public let requiresLongTextConfirmation: Bool

    /// Character offsets of list items after cleanup.
    /// Optional so older stored records remain decodable.
    public let listItemStartOffsets: [Int]?

    /// Character offsets where a heading or blank-line-separated unpunctuated
    /// block begins or resumes after cleanup. Optional so older stored records
    /// remain decodable.
    public let paragraphBreakStartOffsets: [Int]?

    /// Normalized programming-language pack names detected from fenced code
    /// blocks during cleanup (in order of first appearance). Optional so older
    /// stored records remain decodable.
    public let detectedCodeLanguages: [String]?

    public init(
        text: String,
        title: String,
        detectedLanguage: String?,
        cleanupSummary: CleanupSummary,
        requiresLongTextConfirmation: Bool,
        listItemStartOffsets: [Int]? = nil,
        paragraphBreakStartOffsets: [Int]? = nil,
        detectedCodeLanguages: [String]? = nil
    ) {
        self.text = text
        self.title = title
        characterCount = text.count
        self.detectedLanguage = detectedLanguage
        self.cleanupSummary = cleanupSummary
        self.requiresLongTextConfirmation = requiresLongTextConfirmation
        self.listItemStartOffsets = listItemStartOffsets
        self.paragraphBreakStartOffsets = paragraphBreakStartOffsets
        self.detectedCodeLanguages = detectedCodeLanguages
    }
}
