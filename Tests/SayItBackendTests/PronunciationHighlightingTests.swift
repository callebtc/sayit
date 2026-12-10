import Foundation
import SayItCore
import SayItProtocol
import Testing
@testable import SayItBackend

@Suite("Pronunciation highlighting and double-processing guards")
struct PronunciationHighlightingTests {
    @Test("Budget-driven subchunking under pronunciation expansion preserves display text offsets")
    func budgetSplittingPreservesDisplayOffsets() throws {
        let displayText = "Configure i18n with kubectl_apply and PostgreSQL using ⌃⌥P."
        let chunker = TextChunker(targetCharacterCount: 200, hardCharacterLimit: 300)
        let initialChunks = chunker.chunks(for: displayText)
        let firstChunk = try #require(initialChunks.first)
        #expect(initialChunks.count == 1)

        let lexicon = PronunciationDictionaryLoader().loadLexicon(
            languages: [],
            includeBundled: true
        ).lexicon
        let rewriter = PronunciationRewriter(lexicon: lexicon, splitIdentifiers: true)
        let fullSpoken = rewriter.rewrite(displayText)
        #expect(fullSpoken.contains("internationalization"))
        #expect(fullSpoken.contains("kube control apply"))
        #expect(fullSpoken.contains("post gress Q L"))
        #expect(fullSpoken.contains("Control Option P"))
        #expect(fullSpoken.count > displayText.count)

        // Choose a tight budget that fits the raw display text (59 chars) but forces
        // splitting once rewritten (~90 chars), proving fitting checks spoken text
        // while emitted SpeechChunk offsets stay anchored to readable displayText.
        let tightBudget = displayText.count + 5
        let fitted = SynthesisActor.fitChunkPreservingOffsets(
            firstChunk,
            chunker: chunker,
            rewriter: rewriter
        ) { spoken in
            spoken.utf8.count <= tightBudget
        }

        #expect(fitted.count >= 2)
        var previousEnd = 0
        for piece in fitted {
            #expect(piece.sourceRange.lowerBound >= previousEnd)
            #expect(piece.sourceRange.upperBound <= displayText.count)
            let displaySlice = String(
                displayText.dropFirst(piece.sourceRange.lowerBound)
                    .prefix(piece.sourceRange.count)
            )
            // Display chunk text stays readable and matches cleanedText 1:1.
            #expect(displaySlice == piece.text)
            #expect(!piece.text.contains("kube control"))
            #expect(!piece.text.contains("post gress"))

            // Spoken payload sent to the TTS engine fits the budget.
            let spokenPiece = SynthesisActor.synthesisText(for: piece, rewriter: rewriter)
            #expect(spokenPiece.utf8.count <= tightBudget)
            previousEnd = piece.sourceRange.upperBound
        }
        #expect(
            fitted.map { SynthesisActor.synthesisText(for: $0, rewriter: rewriter) }
                .joined(separator: " ")
                .contains("kube control apply")
        )
    }

    @Test("Pronunciation rewriter respects opt-in flag, English gating, and code-language packs")
    func rewriterPolicyGating() throws {
        let model = try #require(
            ModelCatalogLoader().bundledCatalog().models.first
        )
        let root = FileManager.default.temporaryDirectory
            .appending(path: "SayItRewriterPolicy-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }

        let userURL = root.appending(path: "pronunciation.json")
        try Data(#"{"SayItCustom":"say it custom"}"#.utf8).write(to: userURL)

        let cleaned = CleanedText(
            text: "Use tsconfig with SayItCustom and kubectl.",
            title: "Use tsconfig",
            detectedLanguage: "en",
            cleanupSummary: CleanupSummary(sourceFormat: "Markdown"),
            requiresLongTextConfirmation: false,
            detectedCodeLanguages: ["typescript"]
        )

        // Default opt-out returns nil.
        let disabledRequest = SpeechRequest(
            cleanedText: cleaned,
            model: model,
            voice: model.defaultVoice,
            language: "en-US",
            pronunciationOptions: PronunciationOptions(
                isEnabled: false,
                splitIdentifiers: true,
                userDictionaryURL: userURL
            ),
            source: .commandLine
        )
        #expect(SynthesisActor.pronunciationRewriter(for: disabledRequest) == nil)

        // English request activates base + typescript pack + user dictionary.
        let englishRequest = SpeechRequest(
            cleanedText: cleaned,
            model: model,
            voice: model.defaultVoice,
            language: "en-US",
            pronunciationOptions: PronunciationOptions(
                isEnabled: true,
                splitIdentifiers: true,
                userDictionaryURL: userURL
            ),
            source: .commandLine
        )
        let englishRewriter = try #require(
            SynthesisActor.pronunciationRewriter(for: englishRequest)
        )
        #expect(
            englishRewriter.rewrite(cleaned.text)
                == "Use T S config with say it custom and kube control."
        )

        // Non-English request skips bundled English packs/splitting while honoring user entries.
        let germanRequest = SpeechRequest(
            cleanedText: cleaned,
            model: model,
            voice: model.defaultVoice,
            language: "de-DE",
            pronunciationOptions: PronunciationOptions(
                isEnabled: true,
                splitIdentifiers: true,
                userDictionaryURL: userURL
            ),
            source: .commandLine
        )
        let germanRewriter = try #require(
            SynthesisActor.pronunciationRewriter(for: germanRequest)
        )
        #expect(
            germanRewriter.rewrite(cleaned.text)
                == "Use tsconfig with say it custom and kubectl."
        )
    }

    @Test("Per-submission preprocessing modes prevent double-processing even when service settings are enabled")
    func resolvedCleaningOptionsByMode() {
        let enabledSettings = BackendSettingsSnapshot(
            textCleaningEnabled: true,
            textCleaningStripMarkdown: true,
            textCleaningStripHTML: true,
            textCleaningStripCodeBlocks: true,
            textCleaningStripSpecialCharacters: true,
            textCleaningNormalizeWhitespace: true,
            textCleaningSummarizeCodeBlocks: true,
            textCleaningSummarizeMarkdownTables: true,
            textCleaningShortenURLs: true,
            pronunciationDictionaryEnabled: true,
            pronunciationSplitIdentifiers: true
        )

        let rawSubmission = SpeechSubmission(
            text: "Already preprocessed by SpeakIt.",
            source: .commandLine,
            textPreprocessingMode: .raw
        )
        #expect(
            !SayItBackendService.resolvedCleaningOptions(
                for: rawSubmission,
                settings: enabledSettings
            ).isEnabled
        )

        let standardSubmission = SpeechSubmission(
            text: "Markdown text.",
            source: .commandLine,
            textPreprocessingMode: .standard
        )
        let standardOptions = SayItBackendService.resolvedCleaningOptions(
            for: standardSubmission,
            settings: enabledSettings
        )
        #expect(standardOptions.isEnabled)
        #expect(!standardOptions.summarizeCodeBlocks)
        #expect(!standardOptions.summarizeMarkdownTables)
        #expect(!standardOptions.shortenURLs)

        let defaultSettings = BackendSettingsSnapshot()
        let developerSubmission = SpeechSubmission(
            text: "Markdown text.",
            source: .commandLine,
            textPreprocessingMode: .developer
        )
        let developerOptions = SayItBackendService.resolvedCleaningOptions(
            for: developerSubmission,
            settings: defaultSettings
        )
        #expect(developerOptions.isEnabled)
        #expect(developerOptions.summarizeCodeBlocks)
        #expect(developerOptions.summarizeMarkdownTables)
        #expect(developerOptions.shortenURLs)
    }
}
