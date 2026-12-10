import Foundation
import NaturalLanguage

public actor TextCleaner: TextIngesting {
    public static let confirmationThreshold = 50_000
    public static let maximumCharacterCount = 200_000
    private var parser: TextParser
    private let titleGenerator = SpeechTitleGenerator()

    public init(options: TextCleaningOptions = .init()) {
        parser = TextParser(options: options)
    }

    public func update(options: TextCleaningOptions) {
        parser = TextParser(options: options)
    }

    public func ingest(_ payload: TextSourcePayload) async throws -> CleanedText {
        try await ingest(payload, options: nil)
    }

    public func ingest(
        _ payload: TextSourcePayload,
        options overrideOptions: TextCleaningOptions?
    ) async throws -> CleanedText {
        let activeParser = overrideOptions.map { TextParser(options: $0) } ?? parser
        let parsed = try activeParser.parse(payload)
        guard !parsed.text.isEmpty else {
            throw TextIngestionError.noReadableText
        }
        guard parsed.text.count <= Self.maximumCharacterCount else {
            throw TextIngestionError.textTooLong(limit: Self.maximumCharacterCount)
        }

        return CleanedText(
            text: parsed.text,
            title: titleGenerator.title(from: parsed.text),
            detectedLanguage: detectLanguage(in: parsed.text),
            cleanupSummary: CleanupSummary(
                sourceFormat: parsed.sourceFormat,
                removedCodeBlocks: parsed.removedCodeBlocks,
                normalizedWhitespace: parsed.normalizedWhitespace
            ),
            requiresLongTextConfirmation: parsed.text.count
                > Self.confirmationThreshold,
            listItemStartOffsets: parsed.listItemStartOffsets.isEmpty
                ? nil
                : parsed.listItemStartOffsets,
            paragraphBreakStartOffsets: parsed.paragraphBreakStartOffsets.isEmpty
                ? nil
                : parsed.paragraphBreakStartOffsets,
            detectedCodeLanguages: parsed.detectedCodeLanguages.isEmpty
                ? nil
                : parsed.detectedCodeLanguages
        )
    }

    private func detectLanguage(in text: String) -> String? {
        let sample = String(text.prefix(2_000))
        let recognizer = NLLanguageRecognizer()
        recognizer.processString(sample)
        return recognizer.dominantLanguage?.rawValue
    }
}
