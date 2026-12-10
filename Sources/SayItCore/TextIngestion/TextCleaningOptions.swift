import Foundation

public struct TextCleaningOptions: Equatable, Sendable {
    public var isEnabled: Bool
    public var stripMarkdown: Bool
    public var stripHTML: Bool
    public var stripCodeBlocks: Bool
    public var stripSpecialCharacters: Bool
    public var normalizeWhitespace: Bool
    public var summarizeCodeBlocks: Bool
    public var summarizeMarkdownTables: Bool
    public var shortenURLs: Bool

    public init(
        isEnabled: Bool = true,
        stripMarkdown: Bool = true,
        stripHTML: Bool = true,
        stripCodeBlocks: Bool = true,
        stripSpecialCharacters: Bool = true,
        normalizeWhitespace: Bool = true,
        summarizeCodeBlocks: Bool = false,
        summarizeMarkdownTables: Bool = false,
        shortenURLs: Bool = false
    ) {
        self.isEnabled = isEnabled
        self.stripMarkdown = stripMarkdown
        self.stripHTML = stripHTML
        self.stripCodeBlocks = stripCodeBlocks
        self.stripSpecialCharacters = stripSpecialCharacters
        self.normalizeWhitespace = normalizeWhitespace
        self.summarizeCodeBlocks = summarizeCodeBlocks
        self.summarizeMarkdownTables = summarizeMarkdownTables
        self.shortenURLs = shortenURLs
    }
}
