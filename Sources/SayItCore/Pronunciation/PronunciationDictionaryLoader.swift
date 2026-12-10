import Foundation

/// Loads bundled MIT-licensed pronunciation layers and optional user overrides
/// with strict size and entry limits. Malformed or unreadable user files never
/// fail synthesis and are never overwritten.
public struct PronunciationDictionaryLoader: Sendable {
    public static let maximumUserFileBytes = 256 * 1_024
    public static let userDictionaryFilename = "pronunciation.json"

    public struct LoadResult: Equatable, Sendable {
        public let lexicon: PronunciationLexicon
        public let userWarning: String?

        public init(lexicon: PronunciationLexicon, userWarning: String? = nil) {
            self.lexicon = lexicon
            self.userWarning = userWarning
        }
    }

    public init() {}

    /// Default location for the user's custom pronunciation dictionary.
    public static func defaultUserDictionaryURL(
        in directories: AppDirectories
    ) -> URL {
        directories.applicationSupport.appending(path: userDictionaryFilename)
    }

    /// Loads the bundled base dictionary, any bundled language packs matching `languages`,
    /// and the optional user dictionary file.
    public func loadLexicon(
        languages: [String] = [],
        includeBundled: Bool = true,
        userDictionaryURL: URL? = nil
    ) -> LoadResult {
        var layers: [[String: PronunciationEntry]] = []

        if includeBundled {
            if let base = loadBundledLayer(named: "pronunciation-base") {
                layers.append(base)
            }
            var seenPacks: Set<String> = []
            for language in languages {
                let normalized = language.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
                guard !normalized.isEmpty,
                      seenPacks.insert(normalized).inserted,
                      normalized.allSatisfy({ $0.isASCII && ($0.isLetter || $0.isNumber || $0 == "-") }) else {
                    continue
                }
                if let pack = loadBundledLayer(named: "pronunciation-pack-\(normalized)") {
                    layers.append(pack)
                }
            }
        }

        var warning: String?
        if let userDictionaryURL {
            let userResult = loadUserLayer(from: userDictionaryURL)
            if let entries = userResult.entries {
                layers.append(entries)
            }
            warning = userResult.warning
        }

        let lexicon = PronunciationLexicon.compile(layers: layers)
        return LoadResult(lexicon: lexicon, userWarning: warning)
    }

    public func loadBundledLayer(named resourceName: String) -> [String: PronunciationEntry]? {
        let bundle = Self.resourceBundle
        let url = bundle.url(
            forResource: resourceName,
            withExtension: "json",
            subdirectory: "Pronunciation"
        ) ?? bundle.url(forResource: resourceName, withExtension: "json")
        guard let url, let data = try? Data(contentsOf: url) else {
            return nil
        }
        return try? JSONDecoder().decode([String: PronunciationEntry].self, from: data)
    }

    public func loadUserLayer(
        from url: URL
    ) -> (entries: [String: PronunciationEntry]?, warning: String?) {
        let standardized = url.standardizedFileURL
        guard FileManager.default.fileExists(atPath: standardized.path) else {
            return (nil, nil)
        }
        do {
            let values = try standardized.resourceValues(forKeys: [.fileSizeKey, .isRegularFileKey])
            if values.isRegularFile == false {
                return (nil, "Custom pronunciation dictionary is not a regular file.")
            }
            if let fileSize = values.fileSize, fileSize > Self.maximumUserFileBytes {
                return (
                    nil,
                    "Custom pronunciation dictionary exceeds the \(Self.maximumUserFileBytes / 1_024) KB limit."
                )
            }
            let data = try Data(contentsOf: standardized)
            if data.count > Self.maximumUserFileBytes {
                return (
                    nil,
                    "Custom pronunciation dictionary exceeds the \(Self.maximumUserFileBytes / 1_024) KB limit."
                )
            }
            let trimmed = String(decoding: data, as: UTF8.self)
                .trimmingCharacters(in: .whitespacesAndNewlines)
            if trimmed.isEmpty {
                return ([:], nil)
            }
            let entries = try JSONDecoder().decode(
                [String: PronunciationEntry].self,
                from: data
            )
            return (entries, nil)
        } catch {
            return (nil, "Custom pronunciation dictionary could not be parsed as JSON.")
        }
    }

    private static var resourceBundle: Bundle {
        #if SWIFT_PACKAGE
        Bundle.module
        #else
        Bundle(for: PronunciationBundleToken.self)
        #endif
    }
}

private final class PronunciationBundleToken {}
