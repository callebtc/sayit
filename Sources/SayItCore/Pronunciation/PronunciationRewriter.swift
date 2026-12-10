import Foundation

/// Single-pass pronunciation and identifier rewriter for synthesis-time text.
///
/// Rewriting runs once left-to-right: replacement text is never scanned again,
/// so entries cannot recursively trigger other entries. Display text (`CleanedText`)
/// is never mutated by this rewriter.
public struct PronunciationRewriter: Equatable, Sendable {
    public let lexicon: PronunciationLexicon
    public let splitIdentifiers: Bool

    private enum CleanupRegex {
        static let horizontalRuns = try! NSRegularExpression(pattern: #"[ \t]{2,}"#)
        static let spaceBeforePunctuation = try! NSRegularExpression(
            pattern: #"[ \t]+([.,;:!?])(?=\s|$)"#
        )
        static let lineEdgeSpaces = try! NSRegularExpression(
            pattern: #"(?m)^[ \t]+|[ \t]+$"#
        )
    }

    public init(
        lexicon: PronunciationLexicon,
        splitIdentifiers: Bool = false
    ) {
        self.lexicon = lexicon
        self.splitIdentifiers = splitIdentifiers
    }

    /// Returns `true` when `language` is English (`en`, `en-US`, `en_GB`, etc.)
    /// or unspecified (`nil` / empty).
    public static func isEnglishLanguage(_ language: String?) -> Bool {
        guard let trimmed = language?.trimmingCharacters(in: .whitespacesAndNewlines),
              !trimmed.isEmpty else {
            return true
        }
        let normalized = trimmed.lowercased()
        let primary = normalized.split(whereSeparator: { $0 == "-" || $0 == "_" }).first
        return primary == "en"
    }

    /// Splits `camelCase`, `snake_case`, and acronym-prefixed identifiers
    /// (`XMLHttpRequest` -> `["XML", "Http", "Request"]`).
    public static func splitIdentifier(_ word: String) -> [String] {
        var parts: [String] = []
        for segment in word.split(separator: "_", omittingEmptySubsequences: true) {
            let chars = Array(segment)
            guard !chars.isEmpty else { continue }
            var start = 0
            for index in 1..<chars.count {
                let prev = chars[index - 1]
                let curr = chars[index]
                let next: Character? = index + 1 < chars.count ? chars[index + 1] : nil
                let lowerOrDigitToUpper =
                    (PronunciationLexicon.isASCIILower(prev) || PronunciationLexicon.isASCIIDigit(prev))
                    && PronunciationLexicon.isASCIIUpper(curr)
                let acronymToWord =
                    PronunciationLexicon.isASCIIUpper(prev)
                    && PronunciationLexicon.isASCIIUpper(curr)
                    && next.map(PronunciationLexicon.isASCIILower) == true
                if lowerOrDigitToUpper || acronymToWord {
                    parts.append(String(chars[start..<index]))
                    start = index
                }
            }
            if start < chars.count {
                parts.append(String(chars[start..<chars.count]))
            }
        }
        return parts
    }

    public func rewrite(_ text: String) -> String {
        guard !text.isEmpty else { return text }
        guard !lexicon.isEmpty || splitIdentifiers else { return text }

        let chars = Array(text)
        var output = ""
        output.reserveCapacity(text.utf8.count)
        var index = 0
        var usedPaddedReplacement = false

        while index < chars.count {
            if let hit = lexicon.longestMatch(in: chars, at: index) {
                if hit.match.isWordish {
                    output.append(hit.match.replacement)
                } else {
                    output.append(" ")
                    output.append(hit.match.replacement)
                    output.append(" ")
                    usedPaddedReplacement = true
                }
                index = hit.end
                continue
            }

            let startsIdentifier = splitIdentifiers
                && PronunciationLexicon.isASCIILetter(chars[index])
                && (index == 0 || !PronunciationLexicon.isASCIIWordCharacter(chars[index - 1]))
            if startsIdentifier {
                var end = index + 1
                while end < chars.count && PronunciationLexicon.isASCIIWordCharacter(chars[end]) {
                    end += 1
                }
                let word = String(chars[index..<end])
                if Self.hasIdentifierSplitPoint(chars, start: index, end: end) {
                    let rewritten = Self.splitIdentifier(word)
                        .map { part in lexicon.lookupWholeWord(part) ?? part }
                        .joined(separator: " ")
                    output.append(rewritten)
                } else {
                    output.append(word)
                }
                index = end
                continue
            }

            output.append(chars[index])
            index += 1
        }

        guard usedPaddedReplacement else {
            return output
        }
        return Self.normalizePaddedSpacing(in: output)
    }

    private static func hasIdentifierSplitPoint(
        _ chars: [Character],
        start: Int,
        end: Int
    ) -> Bool {
        for index in start..<end {
            let ch = chars[index]
            if ch == "_" { return true }
            if index > start {
                let prev = chars[index - 1]
                if (PronunciationLexicon.isASCIILower(prev) || PronunciationLexicon.isASCIIDigit(prev))
                    && PronunciationLexicon.isASCIIUpper(ch) {
                    return true
                }
                if index + 1 < end
                    && PronunciationLexicon.isASCIIUpper(prev)
                    && PronunciationLexicon.isASCIIUpper(ch)
                    && PronunciationLexicon.isASCIILower(chars[index + 1]) {
                    return true
                }
            }
        }
        return false
    }

    private static func normalizePaddedSpacing(in text: String) -> String {
        var working = replacingMatches(
            in: text,
            using: CleanupRegex.horizontalRuns,
            with: " "
        )
        working = replacingMatches(
            in: working,
            using: CleanupRegex.spaceBeforePunctuation,
            with: "$1"
        )
        working = replacingMatches(
            in: working,
            using: CleanupRegex.lineEdgeSpaces,
            with: ""
        )
        return working
    }

    private static func replacingMatches(
        in input: String,
        using expression: NSRegularExpression,
        with template: String
    ) -> String {
        expression.stringByReplacingMatches(
            in: input,
            range: NSRange(input.startIndex..., in: input),
            withTemplate: template
        )
    }
}
