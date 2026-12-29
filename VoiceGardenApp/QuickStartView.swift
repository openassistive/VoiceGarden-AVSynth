import SwiftUI
import VoiceGardenBridge

/// Sets up a voice: the language, the voice, and installing it.
///
/// Shown on the first run, and again from the Voice Store.
struct QuickStartView: View {
    @EnvironmentObject private var store: VoiceEngineStore
    @Environment(\.dismiss) private var dismiss

    private enum Page {
        case language, voice, installing, done
    }

    @State private var page: Page = .language
    @State private var languages: [QuickStartLanguage] = []
    @State private var suggestions: [QuickStartVoice] = []
    @State private var selectedLanguage: QuickStartLanguage?
    @State private var selectedVoice: QuickStartVoice?
    @State private var search = ""
    @State private var offlineOnly = false
    @State private var showEverything = false
    @State private var problem = ""
    @State private var installed: QuickStartVoice?
    @State private var shareUsage = false
    @State private var loading = true
    @FocusState private var searchFocused: Bool

    private var visibleLanguages: [QuickStartLanguage] {
        let query = search.folding(options: [.caseInsensitive, .diacriticInsensitive], locale: .current)
            .split(whereSeparator: { !$0.isLetter && !$0.isNumber }).map(String.init)
        return languages.filter { language in
            guard !offlineOnly || language.offlineVoices > 0 else { return false }
            guard !query.isEmpty else { return true }
            let words = [language.nativeName, language.englishName, language.id]
                .flatMap { $0.folding(options: [.caseInsensitive, .diacriticInsensitive], locale: .current)
                    .split(whereSeparator: { !$0.isLetter && !$0.isNumber }).map(String.init) }
            return query.allSatisfy { prefix in words.contains { $0.hasPrefix(prefix) } }
        }
    }

    var body: some View {
        VStack(spacing: 0) {
            header
            if !problem.isEmpty {
                Text(problem)
                    .font(.callout)
                    .foregroundStyle(.red)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.horizontal, 24)
                    .padding(.top, 12)
            }
            Group {
                switch page {
                case .language: languagePage
                case .voice: voicePage
                case .installing: installingPage
                case .done: donePage
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            footer
        }
        #if os(macOS)
        .frame(width: 620, height: 560)
        #else
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        #endif
        .doneAboveKeyboard($searchFocused)
        .task { await load() }
    }

    // MARK: Header and footer

    private var header: some View {
        HStack(alignment: .firstTextBaseline) {
            VStack(alignment: .leading, spacing: 2) {
                Text("VoiceGarden").font(.title2).bold()
                Text(title).font(.subheadline).foregroundStyle(.secondary)
            }
            Spacer()
            Text(stepCount).font(.caption).foregroundStyle(.secondary)
        }
        .padding(.horizontal, 24)
        .padding(.vertical, 16)
        .background(Color.accentColor.opacity(0.12))
    }

    private var title: String {
        switch page {
        case .language: return "Choose a language"
        case .voice: return selectedLanguage.map { "Choose a voice for \($0.nativeName)" } ?? "Choose a voice"
        case .installing: return "Installing"
        case .done: return "Ready to speak"
        }
    }

    private var stepCount: String {
        switch page {
        case .language: return "Step 1 of 3"
        case .voice: return "Step 2 of 3"
        case .installing: return "Step 3 of 3"
        case .done: return "Done"
        }
    }

    private var footer: some View {
        HStack {
            if page == .voice {
                Button("Back") { page = .language }
            }
            Spacer()
            switch page {
            case .language:
                Button("Skip for now") { close() }
                Button("Next") { chooseLanguage() }
                    .buttonStyle(.borderedProminent)
                    .disabled(selectedLanguage == nil)
            case .voice:
                Button("Install") { install() }
                    .buttonStyle(.borderedProminent)
                    .disabled(selectedVoice == nil || selectedVoice?.isInstalled == true)
            case .installing:
                Button("Cancel") { close() }
            case .done:
                Button("Close") { close() }
                    .buttonStyle(.borderedProminent)
            }
        }
        .padding(.horizontal, 24)
        .padding(.vertical, 14)
        .background(.quaternary.opacity(0.4))
    }

    // MARK: The pages

    private var languagePage: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("VoiceGarden speaks with voices you download onto this device. Pick the language you want to hear.")
                .fixedSize(horizontal: false, vertical: true)
            TextField("Search languages", text: $search)
                .textFieldStyle(.roundedBorder)
                .focused($searchFocused)
            Toggle("Offline voices only", isOn: $offlineOnly)
            if loading { ProgressView().controlSize(.small) }
            languageList
                .frame(minHeight: 200)
        }
        .padding(24)
    }

    /// The languages. The Mac picks them in a list with a selection, and iOS in a
    /// list of buttons, because a plain list on iOS has no selection.
    @ViewBuilder
    private var languageList: some View {
        #if os(macOS)
        List(visibleLanguages, selection: $selectedLanguage) { language in
            LanguageRow(language: language)
                .tag(language)
        }
        #else
        List(visibleLanguages) { language in
            Button {
                selectedLanguage = language
            } label: {
                LanguageRow(language: language)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
        }
        #endif
    }

    private var voicePage: some View {
        VStack(alignment: .leading, spacing: 10) {
            if suggestions.isEmpty && !loading {
                Text("No voice for this language is available yet.")
                    .foregroundStyle(.secondary)
            }
            voiceList
                .frame(minHeight: 220)
            Toggle("Show every voice for this language", isOn: $showEverything)
                .onChange(of: showEverything) { _, _ in rebuildSuggestions() }
            Text("More voices are in the Voice Store.")
                .font(.caption).foregroundStyle(.secondary)
        }
        .padding(24)
    }

    @ViewBuilder
    private var voiceList: some View {
        #if os(macOS)
        List(suggestions, selection: $selectedVoice) { voice in
            VoiceRow(voice: voice).tag(voice)
        }
        #else
        List(suggestions) { voice in
            Button {
                selectedVoice = voice
            } label: {
                VoiceRow(voice: voice)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
        }
        #endif
    }

    private var installingPage: some View {
        VStack(spacing: 14) {
            ProgressView(value: store.downloadProgress.state?.fraction ?? 0)
            Text(selectedVoice?.title ?? "")
                .font(.title3).bold()
            Text(store.downloadProgress.state?.phase ?? "Preparing download…")
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.center)
        }
        .padding(24)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    private var donePage: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 14) {
                Text("Your voice is ready")
                    .font(.title2).bold()
                Text(installed.map { "\($0.title) is installed and registered with \(VoiceGardenPlatform.name)." } ?? "")
                    .fixedSize(horizontal: false, vertical: true)
                Text("To speak with it, turn on Spoken Content in \(VoiceGardenPlatform.spokenContent), "
                     + "then choose the voice in the Spoken Content menu.")
                    .font(.callout)
                    .fixedSize(horizontal: false, vertical: true)
                Divider()
                Toggle("Send anonymous usage analytics", isOn: $shareUsage)
                Text("Off by default. It helps us see which voices are used and how fast the speech starts. "
                     + "The text you speak, voice names, API keys, personal information, audio and file paths "
                     + "are never sent. You can change this later in Settings.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(24)
        }
    }

    // MARK: The work

    private func load() async {
        await store.reloadModels()
        await store.loadOnlineVoices()
        rebuildLanguages()
        loading = false
    }

    private func rebuildLanguages() {
        languages = QuickStartCatalog.languages(models: store.models, online: store.onlineVoices)
    }

    private func chooseLanguage() {
        guard selectedLanguage != nil else { return }
        showEverything = false
        rebuildSuggestions()
        page = .voice
    }

    private func rebuildSuggestions() {
        guard let selectedLanguage else { return }
        suggestions = QuickStartCatalog.suggest(language: selectedLanguage, models: store.models,
                                              online: store.onlineVoices, everything: showEverything)
    }

    private func install() {
        guard let voice = selectedVoice, let modelID = voice.modelID,
              let model = store.models.first(where: { $0.id == modelID }) else {
            problem = "That voice cannot be installed."
            return
        }
        problem = ""
        page = .installing
        Task {
            do {
                try await store.installForQuickStart(model)
                installed = voice
                page = .done
            } catch {
                problem = error.localizedDescription
                page = .voice
            }
        }
    }

    private func close() {
        Analytics.quickStartShown = true
        Analytics.promptShown = true
        Analytics.isEnabled = shareUsage
        store.reportAnalytics()
        dismiss()
    }
}

/// A language in the quick start's list.
private struct LanguageRow: View {
    let language: QuickStartLanguage

    var body: some View {
        VStack(alignment: .leading, spacing: 2) {
            HStack(spacing: 8) {
                Text(language.nativeName).fontWeight(.medium)
                Text(language.englishName).foregroundStyle(.secondary)
            }
            Text(language.availability).font(.caption).foregroundStyle(.secondary)
        }
        .accessibilityLabel("\(language.nativeName), \(language.englishName). \(language.availability)")
    }
}

/// A voice in the quick start's list.
private struct VoiceRow: View {
    let voice: QuickStartVoice

    var body: some View {
        HStack(alignment: .center, spacing: 10) {
            Text(voice.isOffline ? "Offline" : "Online")
                .font(.caption2).bold()
                .padding(.horizontal, 6).padding(.vertical, 2)
                .background(voice.isOffline ? Color.green.opacity(0.2) : Color.blue.opacity(0.2))
                .clipShape(RoundedRectangle(cornerRadius: 4))
            VStack(alignment: .leading, spacing: 2) {
                HStack(spacing: 8) {
                    Text(voice.title).fontWeight(.medium)
                    if voice.isInstalled {
                        Text("Installed").font(.caption2).bold()
                            .padding(.horizontal, 5).padding(.vertical, 1)
                            .background(Color.green.opacity(0.25))
                            .clipShape(RoundedRectangle(cornerRadius: 4))
                    }
                }
                Text(voice.family).font(.caption).foregroundStyle(.secondary)
            }
            Spacer()
            VStack(alignment: .trailing, spacing: 2) {
                Text(voice.kind).font(.caption).foregroundStyle(.secondary)
                if voice.note != .none {
                    Text(noteText).font(.caption).bold().foregroundStyle(Color.accentColor)
                }
            }
        }
        .accessibilityElement(children: .combine)
        .accessibilityLabel("\(voice.title), \(voice.family). \(voice.kind)"
            + (voice.note == .none ? "" : ". \(noteText)")
            + (voice.isInstalled ? ". Installed" : ""))
    }

    private var noteText: String {
        switch voice.note {
        case .recommended: return "Recommended"
        case .higherQuality: return "Higher quality"
        case .smallAndFast: return "Small and quick"
        case .unverified: return "Not checked yet"
        case .none: return ""
        }
    }
}
