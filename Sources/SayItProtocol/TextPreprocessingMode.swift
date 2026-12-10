import Foundation

/// Per-submission text preprocessing override so external clients (such as
/// SpeakIt) and internal re-submissions (such as history regeneration) can
/// opt in or bypass preprocessing deterministically without double-processing.
public enum TextPreprocessingMode: String, Codable, Equatable, Sendable, CaseIterable {
    /// Bypass both structural text cleanup and pronunciation rewriting (unless
    /// `pronunciationDictionaryEnabled` is explicitly set to `true`).
    case raw
    /// Run Say It's standard text cleanup without developer summaries or
    /// pronunciation dictionary rewriting.
    case standard
    /// Run opt-in developer Markdown summaries (code blocks, tables, URLs) and
    /// developer pronunciation rewriting with identifier splitting.
    case developer
}
