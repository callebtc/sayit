import Foundation
import Testing
@testable import SayItCore

@Suite("Pronunciation dictionary and rewriter")
struct PronunciationRewriterTests {
    @Test("Entries decode sound-alike strings, say/phonemes objects, and suppressions")
    func entryCodableFormats() throws {
        let json = Data("""
        {
          "kubectl": "kube control",
          "GitHub": { "say": "git hub" },
          "Kokoro": { "phonemes": "kˈOkəɹO" },
          "SQLite": { "say": "sequel lite", "phonemes": "siːkwəl laɪt" },
          "empty": "",
          "nulled": null,
          "blankObject": {}
        }
        """.utf8)
        let decoded = try JSONDecoder().decode([String: PronunciationEntry].self, from: json)
        #expect(decoded["kubectl"] == .say("kube control"))
        #expect(decoded["GitHub"] == .say("git hub"))
        #expect(decoded["Kokoro"] == .phonemes("kˈOkəɹO"))
        #expect(decoded["Kokoro"]?.spokenReplacement == nil)
        #expect(decoded["SQLite"] == .sayWithPhonemes(say: "sequel lite", phonemes: "siːkwəl laɪt"))
        #expect(decoded["SQLite"]?.spokenReplacement == "sequel lite")
        #expect(decoded["empty"] == .suppress)
        #expect(decoded["nulled"] == .suppress)
        #expect(decoded["blankObject"] == .suppress)
    }

    @Test("Matching honors case rules, whole-word bounds, phrases, symbols, leading dots, and single-pass safety")
    func matchingSemantics() {
        let lexicon = PronunciationLexicon.compile(layers: [
            [
                "nginx": .say("N gin X"),
                "JSON": .say("jay son"),
                "kubectl": .say("kube control"),
                "control": .say("NOPE"),
                "lives": .say("lyves"),
                "lives next to": .say("livz next to"),
                "⌃": .say("Control"),
                "⌥": .say("Option"),
                "⌘": .say("Command"),
                ".gitignore": .say("dot git ignore"),
                ".wav": .say("dot wave"),
                "Kokoro": .phonemes("kˈOkəɹO")
            ]
        ])
        let rewriter = PronunciationRewriter(lexicon: lexicon, splitIdentifiers: true)

        #expect(rewriter.rewrite("Restart Nginx and NGINX, not nginxes.") == "Restart N gin X and N gin X, not nginxes.")
        #expect(rewriter.rewrite("JSON and json.") == "jay son and json.")
        #expect(rewriter.rewrite("She lives next to us. Nine lives.") == "She livz next to us. Nine lyves.")
        #expect(rewriter.rewrite("Press ⌃⌥P or ⌘.") == "Press Control Option P or Command.")
        #expect(rewriter.rewrite("Run kubectl_apply on parseJSON.") == "Run kube control apply on parse jay son.")
        #expect(rewriter.rewrite("Add it to .gitignore, then export sample.wav.") == "Add it to dot git ignore, then export sample dot wave.")
        #expect(rewriter.rewrite("Keep sample.wavfile and Kokoro untouched.") == "Keep sample.wavfile and Kokoro untouched.")

        // Rewriting twice is idempotent with a standard dictionary.
        let standard = PronunciationRewriter(
            lexicon: PronunciationLexicon.compile(layers: [[
                "nginx": .say("N gin X"),
                "⌘": .say("Command")
            ]]),
            splitIdentifiers: true
        )
        let once = standard.rewrite("Use nginxConfig with ⌘K.")
        #expect(once == "Use N gin X Config with Command K.")
        #expect(standard.rewrite(once) == once)
    }

    @Test("Identifier splitting breaks camelCase, snake_case, and acronyms while keeping plain words intact")
    func identifierSplitting() {
        let rewriter = PronunciationRewriter(lexicon: .empty, splitIdentifiers: true)
        #expect(
            rewriter.rewrite("Call readAloud with last_reply and XMLHttpRequest.")
                == "Call read Aloud with last reply and XML Http Request."
        )
        #expect(
            rewriter.rewrite("A plain Word, an ID, and v2 stay as they are.")
                == "A plain Word, an ID, and v2 stay as they are."
        )
    }

    @Test("Later dictionary layers override and suppress lower layers")
    func layerPrecedenceAndSuppression() {
        let lexicon = PronunciationLexicon.compile(layers: [
            ["npm": .say("N P M"), "repo": .say("reepo"), "src": .say("source")],
            ["npm": .say("node package manager")],
            ["repo": .say("reh po"), "src": .suppress]
        ])
        let rewriter = PronunciationRewriter(lexicon: lexicon, splitIdentifiers: false)
        #expect(rewriter.rewrite("npm repo src") == "node package manager reh po src")
    }

    @Test("Bundled base and TypeScript pack load cleanly and omit engine-specific Kokoro quirks")
    func bundledDictionariesLoad() throws {
        let loader = PronunciationDictionaryLoader()
        let base = try #require(loader.loadBundledLayer(named: "pronunciation-base"))
        #expect(base["kubectl"] == .say("kube control"))
        #expect(base["⌘"] == .say("Command"))
        #expect(base["copied"] == nil)
        #expect(base["Nice"] == nil)

        let loaded = loader.loadLexicon(languages: ["typescript"], includeBundled: true)
        #expect(loaded.userWarning == nil)
        let rewriter = PronunciationRewriter(lexicon: loaded.lexicon, splitIdentifiers: true)
        #expect(rewriter.rewrite("Configure tsconfig for Vite and useEffect with kubectl.") == "Configure T S config for veet and use effect with kube control.")
    }

    @Test("Malformed or oversized user dictionary falls back cleanly without overwriting")
    func malformedAndOversizedUserDictionary() throws {
        let root = FileManager.default.temporaryDirectory
            .appending(path: "SayItPronunciationTests-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }

        let brokenURL = root.appending(path: "broken.json")
        let brokenContent = Data("{ not valid json".utf8)
        try brokenContent.write(to: brokenURL)

        let loader = PronunciationDictionaryLoader()
        let brokenResult = loader.loadLexicon(
            languages: [],
            includeBundled: true,
            userDictionaryURL: brokenURL
        )
        #expect(brokenResult.userWarning != nil)
        #expect(!brokenResult.lexicon.isEmpty)
        #expect(try Data(contentsOf: brokenURL) == brokenContent)

        let oversizedURL = root.appending(path: "oversized.json")
        let oversized = Data(repeating: UInt8(ascii: " "), count: PronunciationDictionaryLoader.maximumUserFileBytes + 1)
        try oversized.write(to: oversizedURL)
        let oversizedResult = loader.loadLexicon(
            languages: [],
            includeBundled: true,
            userDictionaryURL: oversizedURL
        )
        #expect(oversizedResult.userWarning != nil)
        #expect(!oversizedResult.lexicon.isEmpty)
    }

    @Test("English language gating skips non-English languages")
    func englishLanguageGating() {
        #expect(PronunciationRewriter.isEnglishLanguage(nil))
        #expect(PronunciationRewriter.isEnglishLanguage(""))
        #expect(PronunciationRewriter.isEnglishLanguage("en"))
        #expect(PronunciationRewriter.isEnglishLanguage("en-US"))
        #expect(PronunciationRewriter.isEnglishLanguage("en_GB"))
        #expect(!PronunciationRewriter.isEnglishLanguage("de-DE"))
        #expect(!PronunciationRewriter.isEnglishLanguage("ja"))
        #expect(!PronunciationRewriter.isEnglishLanguage("zh-Hans"))
    }
}
