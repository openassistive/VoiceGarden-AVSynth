import Foundation

/// A language in the quick start's list, and what is known to exist for it.
public struct QuickStartLanguage: Identifiable, Equatable, Hashable, Sendable {
    /// The language's key, such as "en".
    public let id: String
    /// The language in its own words.
    public let nativeName: String
    /// The language in English.
    public let englishName: String
    /// How many offline voices the catalogue has for it.
    public let offlineVoices: Int
    /// Whether an online voice that needs no key exists for it.
    public let hasFreeOnline: Bool

    public init(id: String, nativeName: String, englishName: String, offlineVoices: Int, hasFreeOnline: Bool) {
        self.id = id
        self.nativeName = nativeName
        self.englishName = englishName
        self.offlineVoices = offlineVoices
        self.hasFreeOnline = hasFreeOnline
    }

    /// What the row says about what exists for the language.
    public var availability: String {
        var parts: [String] = []
        if offlineVoices > 0 { parts.append("\(offlineVoices) offline") }
        if hasFreeOnline { parts.append("free online") }
        return parts.joined(separator: " · ")
    }
}

/// A voice the quick start offers, and what to say about it.
public struct QuickStartVoice: Identifiable, Equatable, Hashable, Sendable {
    /// What is worth saying about a suggested voice, beyond what it is.
    public enum Note: String, Equatable, Sendable {
        case none
        case recommended
        /// Better sounding than the rest, and larger and slower with it.
        case higherQuality
        /// Small, and quick to start.
        case smallAndFast
        /// The runtime has not checked this voice.
        case unverified
    }

    public let id: String
    /// The offline model to install, when the voice is one.
    public let modelID: String?
    /// The online engine that speaks the voice, when it is one.
    public let onlineEngine: String?
    /// The voice to ask that engine for, when it is one.
    public let onlineVoiceID: String?
    /// What the voice is called.
    public let title: String
    /// Whose voice it is: "Piper", "Phonon", "Microsoft Edge".
    public let family: String
    /// What it asks of you: "Works offline · 60 MB".
    public let kind: String
    public let note: Note
    public let isOffline: Bool
    public let isInstalled: Bool
    public let sizeMb: Double
    public let language: String

    public init(id: String, modelID: String?, onlineEngine: String?, onlineVoiceID: String?, title: String,
                family: String, kind: String, note: Note, isOffline: Bool, isInstalled: Bool,
                sizeMb: Double, language: String) {
        self.id = id
        self.modelID = modelID
        self.onlineEngine = onlineEngine
        self.onlineVoiceID = onlineVoiceID
        self.title = title
        self.family = family
        self.kind = kind
        self.note = note
        self.isOffline = isOffline
        self.isInstalled = isInstalled
        self.sizeMb = sizeMb
        self.language = language
    }
}

/// The shortlist the quick start offers, built from the catalogue the app already has.
///
/// A first-run user should not meet 1,790 models: three offline voices and three
/// online ones are enough to choose from, and the Voice Store has the rest.
public enum QuickStartCatalog {
    /// The online voice that needs no key.
    public static let freeOnlineEngine = "edge"

    /// Models that are a character or a mood rather than someone to read aloud.
    static let notForAFirstVoice = ["glados", "turret", "emotional"]

    /// Families that sound better than Piper's, at the cost of size and speed.
    static let higherQualityFamilies = ["kokoro", "kyutai", "supertonic"]

    /// The voice the runtime brings itself, which is small and quick to start.
    static let ownEngine = "phonon"

    /// Every language that has a voice the quick start can offer.
    public static func languages(models: [LocalModel], online: [Voice]) -> [QuickStartLanguage] {
        var offline: [String: Int] = [:]
        var names: [String: String] = [:]
        for model in models where !model.requiresReference {
            for language in model.languages {
                let key = key(language.code)
                guard !key.isEmpty else { continue }
                offline[key, default: 0] += 1
                if names[key] == nil, !language.name.isEmpty, language.name != "Unknown" {
                    names[key] = language.name
                }
            }
        }
        let onlineKeys = Set(online.filter { $0.engine == freeOnlineEngine }
            .flatMap { $0.languages.map(key) }.filter { !$0.isEmpty })
        return Set(offline.keys).union(onlineKeys)
            .map { key in
                let english = names[key] ?? key.uppercased()
                let native = Locale.current.localizedString(forRegionCode: key) ?? english
                return QuickStartLanguage(id: key, nativeName: native, englishName: english,
                                         offlineVoices: offline[key] ?? 0, hasFreeOnline: onlineKeys.contains(key))
            }
            .sorted { left, right in
                // The reader's own language first, then the rest by name.
                if left.id == ownLanguage { return true }
                if right.id == ownLanguage { return false }
                return left.nativeName.localizedCaseInsensitiveCompare(right.nativeName) == .orderedAscending
            }
    }

    /// The language this Mac reads in, when the catalogue has a voice for it.
    static var ownLanguage: String {
        let identifier = Locale.current.identifier(.bcp47)
        let language = key(identifier)
        return language.isEmpty ? "en" : language
    }

    /// The language a voice is listed under: the base language, so that "en-US",
    /// "en-GB" and "zh-Hans" are one language, as the catalogue has them.
    public static func key(_ code: String) -> String {
        let canonical = canonical(code)
        guard !canonical.isEmpty else { return "" }
        if let language = Locale(identifier: canonical).language.languageCode?.identifier, !language.isEmpty {
            return language
        }
        // A code the platform does not know is kept as the catalogue has it.
        return canonical
    }

    /// The voices to offer for one language: offline first — the best small voice
    /// and one more worth knowing about — and then the online ones that need no key.
    /// Asked for `everything`, the language's other offline voices follow.
    public static func suggest(language: QuickStartLanguage, models: [LocalModel], online: [Voice],
                               everything: Bool = false) -> [QuickStartVoice] {
        let mine = models.filter { model in
            !model.requiresReference && model.languages.contains { key($0.code) == language.id }
        }
        // The voices that can be installed, and the ones the runtime has not
        // checked: the latter are the only offline voice some languages have, so
        // they are offered too, last.
        let offerable = mine.filter { $0.canInstall || $0.installed }
        let checked = offerable.filter { !$0.availability.hasPrefix("blocked") && $0.availability != "unverified" }
        let unchecked = offerable.filter { $0.availability.hasPrefix("blocked") || $0.availability == "unverified" }
        var result: [QuickStartVoice] = []

        // Piper: the best small voice, and a second one that is really another voice.
        let piper = checked.filter { family(of: $0) == "piper" && isSomeoneToRead($0) }
        let first = piper.sorted { better($0, $1) }.first
        if let first {
            result.append(voice(from: first, note: .recommended))
            let second = piper.filter { identity(of: $0) != identity(of: first) }
                .sorted { better($0, $1) }.first
            if let second { result.append(voice(from: second, note: .none)) }
        }

        // The runtime's own small model, or the best-sounding one that is not huge.
        if let own = checked.filter({ $0.engine == ownEngine }).sorted(by: { $0.filesizeMb < $1.filesizeMb }).first {
            result.append(voice(from: own, note: .smallAndFast))
        } else if let better = checked.filter({
            family(of: $0) != "piper" && isSomeoneToRead($0) && $0.filesizeMb <= 200
                && higherQualityFamilies.contains(family(of: $0))
        }).sorted(by: { $0.filesizeMb < $1.filesizeMb }).first {
            result.append(voice(from: better, note: .higherQuality))
        }

        // Where the language has none of those: any voice that is one person and
        // not a huge one.
        if result.isEmpty {
            if let other = checked.filter({
                family(of: $0) != "piper" && isSomeoneToRead($0) && $0.filesizeMb <= 200
            }).sorted(by: { $0.filesizeMb < $1.filesizeMb }).first {
                result.append(voice(from: other, note: .none))
            }
        }

        // The online voices that need no key.
        for onlineVoice in online.filter({ $0.engine == freeOnlineEngine
            && $0.languages.contains(where: { key($0) == language.id }) }).prefix(3) {
            result.append(QuickStartVoice(id: "edge/\(onlineVoice.voice)", modelID: nil, onlineEngine: "edge",
                                          onlineVoiceID: onlineVoice.voice, title: onlineVoice.name,
                                          family: "Microsoft Edge", kind: "Online · free · no key", note: .none,
                                          isOffline: false, isInstalled: false, sizeMb: 0,
                                          language: language.id))
        }

        // The voices the runtime has not checked come last, as a caution.
        if result.isEmpty {
            if let other = unchecked.filter({ isSomeoneToRead($0) }).sorted(by: { $0.filesizeMb < $1.filesizeMb }).first {
                result.append(voice(from: other, note: .unverified))
            }
        }

        // Asked for everything: the language's other voices follow the shortlist.
        if everything {
            let shown = Set(result.map(\.id))
            for model in offerable where !shown.contains(model.id) {
                let unverified = model.availability.hasPrefix("blocked") || model.availability == "unverified"
                result.append(voice(from: model, note: unverified ? .unverified : .none))
            }
        }
        return result
    }

    // MARK: The voices

    private static func voice(from model: LocalModel, note: QuickStartVoice.Note) -> QuickStartVoice {
        QuickStartVoice(id: model.id, modelID: model.id, onlineEngine: nil, onlineVoiceID: nil,
                        title: name(of: model), family: family(of: model).capitalized,
                        kind: "Works offline · \(Int(model.filesizeMb)) MB", note: note, isOffline: true,
                        isInstalled: model.installed, sizeMb: model.filesizeMb,
                        language: model.languages.first.map { canonical($0.code) } ?? "")
    }

    /// The voice's own name, without the quality and precision the catalogue adds.
    static func name(of model: LocalModel) -> String {
        let display = model.displayName
        if let bracket = display.firstIndex(of: "(") {
            let base = display[display.startIndex..<bracket].trimmingCharacters(in: .whitespaces)
            if !base.isEmpty { return base }
        }
        return display
    }

    /// Which voice a model holds: "piper-en_GB-alan", without the quality and
    /// precision. The same voice in a larger file is the same voice.
    static func identity(of model: LocalModel) -> String {
        let parts = model.id.split(separator: "-").map(String.init)
        var kept: [String] = []
        for part in parts {
            if kept.count >= 2, isQualityOrPrecision(part) { break }
            kept.append(part)
        }
        return kept.joined(separator: "-")
    }

    /// The parts of a model id that say which file it is, not which voice it is.
    private static func isQualityOrPrecision(_ part: String) -> Bool {
        let known = ["low", "medium", "high", "x_low", "fp16", "fp32", "int8", "int16", "q8", "q8_0", "q4", "q4_0",
                     "q5_0", "q5_1", "q6k", "q8k", "q8_1"]
        return known.contains(part.lowercased())
    }

    /// The family the voice belongs to, as its id begins: "piper", "phonon".
    static func family(of model: LocalModel) -> String {
        model.id.split(separator: "-").first.map(String.init) ?? model.id
    }

    /// A voice with a name of its own, rather than one named for the dataset it
    /// came from ("upc_ona", "hfc_female").
    static func hasPlainName(_ model: LocalModel) -> Bool {
        let name = name(of: model)
        return !name.isEmpty && name.allSatisfy { $0.isLetter }
    }

    /// A voice that someone would read aloud: one voice, and not a character.
    static func isSomeoneToRead(_ model: LocalModel) -> Bool {
        model.numSpeakers <= 1 && !notForAFirstVoice.contains { model.id.lowercased().contains($0) }
    }

    /// Medium first: a small voice that keeps up on modest hardware. Then high,
    /// then low.
    static func qualityRank(_ model: LocalModel) -> Int {
        switch model.quality {
        case "medium": return 0
        case "high": return 1
        case "low": return 2
        default: return 3
        }
    }

    /// The better of two voices to offer first.
    static func better(_ a: LocalModel, _ b: LocalModel) -> Bool {
        if qualityRank(a) != qualityRank(b) { return qualityRank(a) < qualityRank(b) }
        if hasPlainName(a) != hasPlainName(b) { return hasPlainName(a) }
        if a.filesizeMb != b.filesizeMb { return a.filesizeMb < b.filesizeMb }
        return a.displayName.localizedCaseInsensitiveCompare(b.displayName) == .orderedAscending
    }

    /// The language's key in the form the app uses: "en_GB" as "en-GB".
    public static func canonical(_ code: String) -> String {
        let trimmed = code.trimmingCharacters(in: .whitespaces).replacingOccurrences(of: "_", with: "-")
        guard !trimmed.isEmpty else { return "" }
        let canonical = Locale(identifier: trimmed).identifier(.bcp47)
        guard canonical != "und", !canonical.hasPrefix("und-") else { return trimmed }
        return canonical
    }
}
