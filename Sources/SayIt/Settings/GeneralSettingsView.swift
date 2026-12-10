import AppKit
import SayItCore
import SayItProtocol
import ServiceManagement
import SwiftUI

struct GeneralSettingsView: View {
    @Environment(AppState.self) private var state
    @State private var launchAtLogin = false
    @State private var launchError: String?

    var body: some View {
        @Bindable var settings = state.settings

        Form {
            Section {
                Toggle("Launch Say It at login", isOn: $launchAtLogin)
                    .onChange(of: launchAtLogin) { _, newValue in
                        updateLaunchAtLogin(newValue)
                    }
                if let launchError {
                    Label(launchError, systemImage: "exclamationmark.triangle")
                        .font(.callout)
                        .foregroundStyle(.red)
                }
            }

            Section {
                LabeledContent("Read clipboard") {
                    ShortcutRecorderView(
                        shortcut: settings.globalShortcut,
                        accessibilityLabel: "Read clipboard shortcut",
                        onRecord: state.updateGlobalShortcut
                    )
                }
                LabeledContent("Speak selected text") {
                    ShortcutRecorderView(
                        shortcut: settings.selectionShortcut,
                        accessibilityLabel: "Speak selected text shortcut",
                        onRecord: state.updateSelectionShortcut
                    )
                }
                SelectionAccessSettingsView()
                LabeledContent("Services fallback") {
                    Text("Services → Say It")
                        .foregroundStyle(.secondary)
                }
            } header: {
                Text("Shortcuts")
            } footer: {
                Text(
                    "The selection shortcut reads the frontmost app only when pressed and requires Accessibility access. Clipboard and Services remain available without it."
                )
            }

            Section("Playback") {
                Picker("Rewind interval", selection: $settings.rewindInterval) {
                    ForEach([5.0, 10, 15, 30], id: \.self) {
                        Text("\(Int($0)) seconds").tag($0)
                    }
                }
                .onChange(of: settings.rewindInterval) { _, interval in
                    updateRewindInterval(interval)
                }

                Picker("Forward interval", selection: $settings.forwardInterval) {
                    ForEach([10.0, 15, 30, 60], id: \.self) {
                        Text("\(Int($0)) seconds").tag($0)
                    }
                }
                .onChange(of: settings.forwardInterval) { _, interval in
                    updateForwardInterval(interval)
                }
            }

            Section("Updates") {
                Toggle(
                    "Check for updates daily",
                    isOn: $settings.checkForUpdates
                )
                .onChange(of: settings.checkForUpdates) { _, enabled in
                    state.updates.setAutomaticChecks(enabled)
                }
            }

            Section {
                advancedSlider(
                    title: "Text block size",
                    value: chunkTargetBinding,
                    range: 1...2_000,
                    step: nil,
                    label: "\(settings.chunkCharacterTarget) characters"
                )
                advancedSlider(
                    title: "Delay between blocks",
                    value: $settings.chunkDelaySeconds,
                    range: 0...2,
                    step: 0.1,
                    label: settings.chunkDelaySeconds < 0.05
                        ? "Off"
                        : String(format: "%.1f s", settings.chunkDelaySeconds)
                )
                advancedSlider(
                    title: "Pause between paragraphs",
                    value: $settings.paragraphPauseSeconds,
                    range: 0...1,
                    step: 0.05,
                    label: settings.paragraphPauseSeconds < 0.025
                        ? "Off"
                        : String(format: "%.2f s", settings.paragraphPauseSeconds)
                )

                Picker(
                    "Unload model after inactivity",
                    selection: $settings.modelUnloadDelaySeconds
                ) {
                    Text("Never").tag(0.0)
                    Text("After 1 minute").tag(60.0)
                    Text("After 5 minutes").tag(300.0)
                    Text("After 10 minutes").tag(600.0)
                    Text("After 30 minutes").tag(1_800.0)
                    Text("After 1 hour").tag(3_600.0)
                }

                Toggle(
                    "Show block separators in lyrics (debug)",
                    isOn: $settings.showLyricsBlockSeparators
                )

                Button(
                    "Reset to Defaults",
                    systemImage: "arrow.counterclockwise",
                    action: settings.resetAdvancedSettings
                )
            } header: {
                Text("Advanced")
            } footer: {
                Text(
                    "Applied to newly spoken text. Keeping the model in memory avoids reload delays. Block separators are a visual debugging aid."
                )
            }

            Section {
                Toggle(
                    "Clean up text before speaking",
                    isOn: $settings.textCleaningEnabled
                )
                if settings.textCleaningEnabled {
                    Group {
                        Toggle(
                            "Strip Markdown formatting",
                            isOn: $settings.textCleaningStripMarkdown
                        )
                        Toggle(
                            "Strip HTML tags",
                            isOn: $settings.textCleaningStripHTML
                        )
                        Toggle(
                            "Remove code blocks",
                            isOn: $settings.textCleaningStripCodeBlocks
                        )
                        if settings.textCleaningStripCodeBlocks {
                            Toggle(
                                "Summarize code blocks aloud",
                                isOn: $settings.textCleaningSummarizeCodeBlocks
                            )
                        }
                        if settings.textCleaningStripMarkdown {
                            Toggle(
                                "Summarize Markdown tables",
                                isOn: $settings.textCleaningSummarizeMarkdownTables
                            )
                        }
                        Toggle(
                            "Shorten bare URLs to domain names",
                            isOn: $settings.textCleaningShortenURLs
                        )
                        Toggle(
                            "Strip special characters",
                            isOn: $settings.textCleaningStripSpecialCharacters
                        )
                        Toggle(
                            "Normalize whitespace",
                            isOn: $settings.textCleaningNormalizeWhitespace
                        )
                    }
                    .transition(.opacity.combined(with: .move(edge: .top)))
                }
            } header: {
                Text("Text cleanup")
            } footer: {
                Text(
                    "Rules applied to selected, clipboard, and shared text before it reaches the model."
                )
            }

            Section {
                Toggle(
                    "Developer pronunciation dictionary",
                    isOn: $settings.pronunciationDictionaryEnabled
                )
                if settings.pronunciationDictionaryEnabled {
                    Group {
                        Toggle(
                            "Split camelCase and snake_case identifiers",
                            isOn: $settings.pronunciationSplitIdentifiers
                        )
                        Button("Reveal Custom Dictionary in Finder") {
                            revealCustomPronunciationDictionary()
                        }
                    }
                    .transition(.opacity.combined(with: .move(edge: .top)))
                }
            } header: {
                Text("Pronunciation")
            } footer: {
                Text(
                    "Rewrites developer terms and Mac key symbols only when speaking, leaving displayed text and history readable. Add personal overrides in pronunciation.json."
                )
            }
        }
        .animation(
            DesignTokens.smoothAnimation,
            value: settings.textCleaningEnabled
        )
        .animation(
            DesignTokens.smoothAnimation,
            value: settings.pronunciationDictionaryEnabled
        )
        .task {
            state.launchAtLogin.refresh()
            launchAtLogin = state.launchAtLogin.isEnabled
        }
    }

    private var chunkTargetBinding: Binding<Double> {
        Binding(
            get: { Double(state.settings.chunkCharacterTarget) },
            set: { state.settings.chunkCharacterTarget = Int($0.rounded()) }
        )
    }

    private func advancedSlider(
        title: String,
        value: Binding<Double>,
        range: ClosedRange<Double>,
        step: Double?,
        label: String
    ) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack {
                Text(title)
                Spacer()
                Text(label)
                    .font(.callout.monospacedDigit())
                    .foregroundStyle(.secondary)
            }
            if let step {
                Slider(value: value, in: range, step: step)
                    .accessibilityLabel(title)
            } else {
                Slider(value: value, in: range)
                    .accessibilityLabel(title)
            }
        }
    }

    private func updateRewindInterval(_ interval: Double) {
        state.playback.backwardSkipInterval = interval
    }

    private func updateForwardInterval(_ interval: Double) {
        state.playback.forwardSkipInterval = interval
    }

    private func updateLaunchAtLogin(_ enabled: Bool) {
        do {
            try state.launchAtLogin.setEnabled(enabled)
            launchError = nil
        } catch {
            launchError = error.localizedDescription
            launchAtLogin = state.launchAtLogin.isEnabled
        }
    }

    private func revealCustomPronunciationDictionary() {
        guard let directories = try? AppDirectories.shared(
            appGroupIdentifier: SayItServiceIdentifiers.appGroup
        ) else {
            return
        }
        let url = PronunciationDictionaryLoader.defaultUserDictionaryURL(
            in: directories
        )
        if !FileManager.default.fileExists(atPath: url.path) {
            try? Data("{\n}\n".utf8).write(to: url, options: .atomic)
        }
        NSWorkspace.shared.activateFileViewerSelecting([url])
    }
}
