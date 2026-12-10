import Foundation

/// Compiled, immutable pronunciation lexicon for single-pass longest-match lookup.
///
/// Matching rules (derived from SpeakIt's MIT-licensed dictionary specification):
/// - Later layers override earlier layers (base < language packs < user dictionary).
/// - A `.suppress` or phonemes-only entry in a later layer removes any lower-layer term.
/// - All-lowercase terms match any case; terms containing uppercase match exact case.
/// - Terms starting or ending with ASCII alphanumerics enforce word boundaries on those ends;
///   symbols (e.g. `⌘`, `⌃`) match anywhere and receive space padding around their replacement.
/// - Longer entries beat shorter prefixes (e.g. phrases beat individual words).
public struct PronunciationLexicon: Equatable, Sendable {
    public static let maximumEntries = 2_000
    public static let maximumKeyCharacters = 128
    public static let maximumReplacementCharacters = 128

    struct EntryMatch: Equatable, Sendable {
        let replacement: String
        let requiresStartBoundary: Bool
        let requiresEndBoundary: Bool
        let isWordish: Bool
    }

    struct TrieNode: Equatable, Sendable {
        var children: [Character: TrieNode] = [:]
        var match: EntryMatch?
    }

    let exactRoot: TrieNode
    let anyCaseRoot: TrieNode
    let exactTerms: [String: String]
    let anyCaseTerms: [String: String]
    public let count: Int

    public static let empty = PronunciationLexicon(
        exactRoot: TrieNode(),
        anyCaseRoot: TrieNode(),
        exactTerms: [:],
        anyCaseTerms: [:],
        count: 0
    )

    public var isEmpty: Bool { count == 0 }

    /// Compiles dictionary layers from lowest precedence (base) to highest (user).
    public static func compile(
        layers: [[String: PronunciationEntry]],
        maximumEntries: Int = PronunciationLexicon.maximumEntries
    ) -> PronunciationLexicon {
        let entryLimit = max(maximumEntries, 0)
        var merged: [String: String] = [:]
        var insertionOrder: [String] = []

        for layer in layers {
            for rawKey in layer.keys.sorted() {
                guard let entry = layer[rawKey] else { continue }
                let term = rawKey.trimmingCharacters(in: .whitespacesAndNewlines)
                guard !term.isEmpty, term.count <= maximumKeyCharacters else {
                    continue
                }
                guard let replacement = entry.spokenReplacement,
                      replacement.count <= maximumReplacementCharacters else {
                    merged.removeValue(forKey: term)
                    continue
                }
                if merged[term] == nil {
                    if merged.count >= entryLimit {
                        continue
                    }
                    insertionOrder.append(term)
                }
                merged[term] = replacement
            }
        }

        guard !merged.isEmpty else { return .empty }

        var exactRoot = TrieNode()
        var anyCaseRoot = TrieNode()
        var exactTerms: [String: String] = [:]
        var anyCaseTerms: [String: String] = [:]

        for term in insertionOrder {
            guard let replacement = merged[term] else { continue }
            let chars = Array(term)
            guard let first = chars.first, let last = chars.last else { continue }
            let startsWord = Self.isASCIIAlphanumeric(first)
            let endsWord = Self.isASCIIAlphanumeric(last)
            let entryMatch = EntryMatch(
                replacement: replacement,
                requiresStartBoundary: startsWord,
                requiresEndBoundary: endsWord,
                isWordish: startsWord && endsWord
            )

            exactTerms[term] = replacement
            if term == term.lowercased() {
                anyCaseTerms[term] = replacement
                Self.insert(
                    characters: chars,
                    match: entryMatch,
                    into: &anyCaseRoot
                )
            } else {
                Self.insert(
                    characters: chars,
                    match: entryMatch,
                    into: &exactRoot
                )
            }
        }

        return PronunciationLexicon(
            exactRoot: exactRoot,
            anyCaseRoot: anyCaseRoot,
            exactTerms: exactTerms,
            anyCaseTerms: anyCaseTerms,
            count: merged.count
        )
    }

    func lookupWholeWord(_ word: String) -> String? {
        exactTerms[word] ?? anyCaseTerms[word.lowercased()]
    }

    func longestMatch(
        in chars: [Character],
        at start: Int
    ) -> (end: Int, match: EntryMatch)? {
        let exact = walkTrie(exactRoot, in: chars, at: start, caseInsensitive: false)
        let anyCase = walkTrie(anyCaseRoot, in: chars, at: start, caseInsensitive: true)

        switch (exact, anyCase) {
        case (nil, nil):
            return nil
        case (let lhs?, nil):
            return lhs
        case (nil, let rhs?):
            return rhs
        case (let lhs?, let rhs?):
            return lhs.end >= rhs.end ? lhs : rhs
        }
    }

    private func walkTrie(
        _ root: TrieNode,
        in chars: [Character],
        at start: Int,
        caseInsensitive: Bool
    ) -> (end: Int, match: EntryMatch)? {
        guard !root.children.isEmpty else { return nil }
        var node = root
        var cursor = start
        var best: (end: Int, match: EntryMatch)?
        let hasWordBefore = start > 0 && Self.isASCIIWordCharacter(chars[start - 1])

        while cursor < chars.count {
            let key: Character
            if caseInsensitive {
                let ch = chars[cursor]
                key = Self.lowercasedCharacter(ch)
            } else {
                key = chars[cursor]
            }
            guard let next = node.children[key] else { break }
            node = next
            cursor += 1

            if let match = node.match {
                let startOK = !match.requiresStartBoundary || !hasWordBefore
                let endOK = !match.requiresEndBoundary
                    || cursor == chars.count
                    || !Self.isASCIIWordCharacter(chars[cursor])
                if startOK && endOK {
                    best = (end: cursor, match: match)
                }
            }
        }
        return best
    }

    private static func insert(
        characters: [Character],
        match: EntryMatch,
        into root: inout TrieNode
    ) {
        func insertRecursive(
            _ node: inout TrieNode,
            at index: Int
        ) {
            if index == characters.count {
                node.match = match
                return
            }
            let key = characters[index]
            var child = node.children[key] ?? TrieNode()
            insertRecursive(&child, at: index + 1)
            node.children[key] = child
        }
        insertRecursive(&root, at: 0)
    }

    static func isASCIIAlphanumeric(_ character: Character) -> Bool {
        guard character.unicodeScalars.count == 1,
              let scalar = character.unicodeScalars.first else {
            return false
        }
        let value = scalar.value
        return (value >= 0x30 && value <= 0x39)
            || (value >= 0x41 && value <= 0x5A)
            || (value >= 0x61 && value <= 0x7A)
    }

    static func isASCIIWordCharacter(_ character: Character) -> Bool {
        if isASCIIAlphanumeric(character) { return true }
        return character == "_"
    }

    static func isASCIILetter(_ character: Character) -> Bool {
        guard character.unicodeScalars.count == 1,
              let scalar = character.unicodeScalars.first else {
            return false
        }
        let value = scalar.value
        return (value >= 0x41 && value <= 0x5A)
            || (value >= 0x61 && value <= 0x7A)
    }

    static func isASCIIUpper(_ character: Character) -> Bool {
        guard character.unicodeScalars.count == 1,
              let scalar = character.unicodeScalars.first else {
            return false
        }
        return scalar.value >= 0x41 && scalar.value <= 0x5A
    }

    static func isASCIILower(_ character: Character) -> Bool {
        guard character.unicodeScalars.count == 1,
              let scalar = character.unicodeScalars.first else {
            return false
        }
        return scalar.value >= 0x61 && scalar.value <= 0x7A
    }

    static func isASCIIDigit(_ character: Character) -> Bool {
        guard character.unicodeScalars.count == 1,
              let scalar = character.unicodeScalars.first else {
            return false
        }
        return scalar.value >= 0x30 && scalar.value <= 0x39
    }

    private static func lowercasedCharacter(_ character: Character) -> Character {
        if character.unicodeScalars.count == 1,
           let scalar = character.unicodeScalars.first,
           scalar.value >= 0x41 && scalar.value <= 0x5A,
           let lower = UnicodeScalar(scalar.value + 32) {
            return Character(lower)
        }
        let lower = String(character).lowercased()
        return lower.first ?? character
    }
}
