import Foundation
import Testing
@testable import SayItCore

@Suite("Opt-in developer text cleanup")
struct DeveloperTextCleanupTests {
    @Test("Default options keep existing Say It behavior while recording code fence languages")
    func defaultsUnchangedAndCaptureLanguages() async throws {
        let input = """
        See https://github.com/callebtc/sayit/issues/73.

        ```tsx
        const x = 1
        ```

        ```py
        print(1)
        ```
        """
        let result = try await TextCleaner().ingest(
            TextSourcePayload(source: .clipboard, plainText: input)
        )

        #expect(result.text == "See https://github.com/callebtc/sayit/issues/73.")
        #expect(result.cleanupSummary.removedCodeBlocks == 2)
        #expect(result.detectedCodeLanguages == ["typescript", "python"])
    }

    @Test("Opt-in code block summaries report line counts and languages accurately")
    func summarizesCodeBlocks() async throws {
        let cleaner = TextCleaner(
            options: TextCleaningOptions(summarizeCodeBlocks: true)
        )

        let twoLines = try await cleaner.ingest(
            .init(source: .clipboard, plainText: "Here:\n\n```ts\nconst a = 1\nconst b = 2\n```\n\nDone.")
        )
        #expect(twoLines.text == "Here:\ntwo lines of Typescript.\nDone.")
        #expect(twoLines.cleanupSummary.removedCodeBlocks == 1)
        #expect(twoLines.detectedCodeLanguages == ["typescript"])

        let oneUntagged = try await cleaner.ingest(
            .init(source: .clipboard, plainText: "```\nonly\n```")
        )
        #expect(oneUntagged.text == "one line of code.")

        let unclosed = try await cleaner.ingest(
            .init(source: .clipboard, plainText: "```python\nprint(1)\n")
        )
        #expect(unclosed.text == "one line of Python.")
        #expect(unclosed.detectedCodeLanguages == ["python"])

        let twenty = "```js\n" + String(repeating: "x\n", count: 20) + "```"
        let twentyResult = try await cleaner.ingest(.init(source: .clipboard, plainText: twenty))
        #expect(twentyResult.text == "twenty lines of Javascript.")

        let twentyOne = "```js\n" + String(repeating: "x\n", count: 21) + "```"
        let twentyOneResult = try await cleaner.ingest(.init(source: .clipboard, plainText: twentyOne))
        #expect(twentyOneResult.text == "21 lines of Javascript.")
    }

    @Test("Opt-in Markdown table summaries name row counts and headers without touching prose pipes")
    func summarizesMarkdownTables() async throws {
        let cleaner = TextCleaner(
            options: TextCleaningOptions(summarizeMarkdownTables: true)
        )

        let oneRow = try await cleaner.ingest(
            .init(source: .clipboard, plainText: "| Name | Size |\n| --- | ---: |\n| a | 1 |")
        )
        #expect(oneRow.text == "A table, one row: Name, Size.")

        let rows = (1...20).map { "| \($0) | `t\($0)` | sound | ✓ |" }
        let numbered = (["| # | **Term** | Sounds like | |", "|---|---|---|---|"] + rows)
            .joined(separator: "\n")
        let numberedResult = try await cleaner.ingest(
            .init(source: .clipboard, plainText: "Pick from these:\n\n\(numbered)\n\nDone.")
        )
        #expect(
            numberedResult.text
                == "Pick from these:\nA table, twenty rows: Term, Sounds like.\nDone."
        )

        let unpiped = try await cleaner.ingest(
            .init(source: .clipboard, plainText: "a | b\n--|--\n1 | 2\n3 | 4")
        )
        #expect(unpiped.text == "A table, two rows: a, b.")

        let headerOnly = try await cleaner.ingest(
            .init(source: .clipboard, plainText: "| a | b |\n|---|---|")
        )
        #expect(headerOnly.text == "A table: a, b.")

        let prosePipe = try await cleaner.ingest(
            .init(source: .clipboard, plainText: "Use a | b to pipe.")
        )
        #expect(prosePipe.text == "Use a | b to pipe.")
    }

    @Test("Opt-in URL shortening reduces bare and angle URLs to hosts while leaving links and code intact")
    func shortensBareURLs() async throws {
        let cleaner = TextCleaner(
            options: TextCleaningOptions(shortenURLs: true)
        )
        let input = """
        See [Foo](https://en.wikipedia.org/wiki/Foo_(bar)) and https://www.github.com/cesarnml/repo/pull/3, then <https://docs.python.org/3/>.
        Keep `https://literal.example/path` intact.
        """
        let result = try await cleaner.ingest(.init(source: .clipboard, plainText: input))
        #expect(
            result.text
                == "See Foo and github.com, then docs.python.org.\nKeep https://literal.example/path intact."
        )
    }

    @Test("Task checkboxes and balanced-parenthesis Markdown links clean cleanly")
    func taskCheckboxesAndBalancedLinks() async throws {
        let input = """
        - [x] done
        - [ ] open
        See [Foo](https://en.wikipedia.org/wiki/Foo_(bar)) now.
        """
        let result = try await TextCleaner().ingest(.init(source: .clipboard, plainText: input))
        #expect(result.text == "done\nopen\nSee Foo now.")
    }

    @Test("Developer cleanup is idempotent and per-call options override without mutating actor state")
    func idempotentAndPerCallOverride() async throws {
        let developer = TextCleaningOptions(
            summarizeCodeBlocks: true,
            summarizeMarkdownTables: true,
            shortenURLs: true
        )
        let input = """
        Visit https://www.github.com/callebtc/sayit/issues/73.

        ```swift
        let x = 1
        ```

        | Name | Value |
        | --- | --- |
        | a | 1 |
        """
        let cleaner = TextCleaner()
        let once = try await cleaner.ingest(.init(source: .clipboard, plainText: input), options: developer)
        #expect(once.text.contains("Visit github.com."))
        #expect(once.text.contains("one line of Swift."))
        #expect(once.text.contains("A table, one row: Name, Value."))

        let twice = try await cleaner.ingest(.init(source: .clipboard, plainText: once.text), options: developer)
        #expect(twice.text == once.text)

        // Default cleaner options were not mutated by the override call.
        let defaultResult = try await cleaner.ingest(.init(source: .clipboard, plainText: input))
        #expect(defaultResult.text.contains("https://www.github.com/callebtc/sayit/issues/73"))
        #expect(!defaultResult.text.contains("one line of Swift."))
    }

    @Test("CleanedText decodes legacy payloads missing detectedCodeLanguages")
    func legacyCleanedTextDecodes() throws {
        let legacyJSON = Data("""
        {
          "text": "Hello world.",
          "title": "Hello world.",
          "characterCount": 12,
          "cleanupSummary": {
            "sourceFormat": "Plain text",
            "removedCodeBlocks": 0,
            "normalizedWhitespace": false
          },
          "requiresLongTextConfirmation": false
        }
        """.utf8)
        let decoded = try JSONDecoder().decode(CleanedText.self, from: legacyJSON)
        #expect(decoded.text == "Hello world.")
        #expect(decoded.detectedCodeLanguages == nil)
    }
}
