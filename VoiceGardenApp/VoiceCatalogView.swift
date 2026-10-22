import SwiftUI
import AVFoundation
import VoiceGardenBridge

struct VoiceModelPack: Identifiable, Hashable {
    let id: String
    let name: String
    let language: String
    let quality: String
    let sizeMB: Double
    let downloadURL: URL?
    let jsonURL: URL?
    var isInstalled: Bool
}

struct VoiceCatalogView: View {
    @ObservedObject private var engineStore = VoiceEngineStore.shared
    @State private var voicePacks: [VoiceModelPack] = []
    @State private var cloudVoicesByEngine: [String: [VoiceInfo]] = [:]
    @State private var cloudLoading: Set<String> = []
    @State private var searchText: String = ""
    @State private var selectedLanguageFilter: String = "All"
    @State private var isLoadingCatalog: Bool = false
    @State private var isDownloading: [String: Bool] = [:]
    @State private var downloadProgress: [String: Double] = [:]
    @State private var statusMessage: String = "Loading catalog..."

    var filteredPacks: [VoiceModelPack] {
        voicePacks.filter { pack in
            let matchesSearch = searchText.isEmpty ||
                pack.name.localizedCaseInsensitiveContains(searchText) ||
                pack.language.localizedCaseInsensitiveContains(searchText) ||
                pack.id.localizedCaseInsensitiveContains(searchText)

            let matchesLang = selectedLanguageFilter == "All" || pack.language == selectedLanguageFilter
            return matchesSearch && matchesLang
        }
    }

    var availableLanguages: [String] {
        let langs = Set(voicePacks.map { $0.language })
        return ["All"] + langs.sorted()
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            HStack {
                VStack(alignment: .leading) {
                    Text("VoiceGarden Neural Catalog")
                        .font(.title)
                        .bold()
                    Text("Browse and download offline neural voices, and browse live cloud voices — gated by the engines you enable in Voice Engines")
                        .font(.subheadline)
                        .foregroundColor(.secondary)
                }
                Spacer()
                Button(action: clearAllVoicesAndReset) {
                    Label("Reset All Voices", systemImage: "trash")
                }
                .buttonStyle(.bordered)
                .foregroundColor(.red)

                Button(action: fetchOnlineCatalog) {
                    if isLoadingCatalog {
                        ProgressView()
                            .scaleEffect(0.8)
                    } else {
                        Label("Refresh Catalog", systemImage: "arrow.clockwise")
                    }
                }
                .buttonStyle(.borderedProminent)
            }

            // Search Bar & Language Filter
            HStack(spacing: 12) {
                HStack {
                    Image(systemName: "magnifyingglass")
                        .foregroundColor(.secondary)
                    TextField("Search voices by name, language, or ID...", text: $searchText)
                        .textFieldStyle(.plain)
                }
                .padding(8)
                .background(Color(NSColor.controlBackgroundColor))
                .cornerRadius(8)
                .overlay(
                    RoundedRectangle(cornerRadius: 8)
                        .stroke(Color.gray.opacity(0.3), lineWidth: 1)
                )

                Picker("Language:", selection: $selectedLanguageFilter) {
                    ForEach(availableLanguages, id: \.self) { lang in
                        Text(lang).tag(lang)
                    }
                }
                .pickerStyle(.menu)
                .frame(maxWidth: 220)
            }

            if !engineStore.isEnabled("onnx-local") {
                HStack {
                    Image(systemName: "cpu")
                    Text("ONNX Local is disabled — enable it in Voice Engines to browse downloadable offline voices.")
                        .font(.callout)
                        .foregroundColor(.secondary)
                    Spacer()
                    Button("Open Voice Engines") { NotificationCenter.default.post(name: .switchToEnginesTab, object: nil) }
                        .buttonStyle(.bordered)
                }
                .padding(12)
                .background(Color(NSColor.controlBackgroundColor))
                .cornerRadius(8)
            }

            ForEach(cloudEngineSections) { engine in
                cloudEngineSection(engine)
            }

            List(filteredPacks) { pack in
                HStack {
                    VStack(alignment: .leading, spacing: 2) {
                        HStack(spacing: 8) {
                            Text(pack.name)
                                .font(.headline)
                            Text(pack.quality)
                                .font(.caption2)
                                .padding(.horizontal, 6)
                                .padding(.vertical, 2)
                                .background(Color.accentColor.opacity(0.15))
                                .cornerRadius(4)
                        }
                        Text("\(pack.language) • \(String(format: "%.1f MB", pack.sizeMB)) • ID: \(pack.id)")
                            .font(.caption)
                            .foregroundColor(.secondary)
                    }

                    Spacer()

                    if pack.isInstalled {
                        HStack(spacing: 12) {
                            Label("Installed", systemImage: "checkmark.circle.fill")
                                .foregroundColor(.green)
                                .bold()

                            Button(role: .destructive) {
                                deleteAndUnregisterVoice(pack)
                            } label: {
                                Image(systemName: "trash")
                            }
                            .buttonStyle(.bordered)
                            .help("Unregister and delete model")
                        }
                    } else if isDownloading[pack.id] == true {
                        VStack(alignment: .trailing) {
                            ProgressView(value: downloadProgress[pack.id] ?? 0.1)
                                .progressViewStyle(.linear)
                                .frame(width: 100)
                            Text("Downloading...")
                                .font(.caption2)
                                .foregroundColor(.secondary)
                        }
                    } else {
                        Button("Download Voice") {
                            downloadVoicePack(pack)
                        }
                        .buttonStyle(.bordered)
                    }
                }
                .padding(.vertical, 4)
            }

            HStack {
                Text(statusMessage)
                    .font(.footnote)
                    .foregroundColor(.secondary)
                Spacer()
                Text(engineStore.isEnabled("onnx-local") ? "\(filteredPacks.count) offline voices available" : "Offline catalog hidden (ONNX Local disabled)")
                    .font(.footnote)
                    .foregroundColor(.secondary)
            }
        }
        .padding()
        .onAppear {
            fetchOnlineCatalog()
        }
    }

    private func refreshInstalledStatus() {
        let appSupportModelsDir = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first!
            .appendingPathComponent("VoiceGarden/models")
        let sharedModelsDir = URL(fileURLWithPath: "/Users/Shared/VoiceGarden/models")
        let fm = FileManager.default

        for i in 0..<voicePacks.count {
            let appSupportFile = appSupportModelsDir.appendingPathComponent("\(voicePacks[i].id).onnx")
            let sharedFile = sharedModelsDir.appendingPathComponent("\(voicePacks[i].id).onnx")
            voicePacks[i].isInstalled = fm.fileExists(atPath: appSupportFile.path) || fm.fileExists(atPath: sharedFile.path)
        }
    }

    private func fetchOnlineCatalog() {
        isLoadingCatalog = true
        statusMessage = "Fetching Piper/VoiceGarden voices catalog from HuggingFace..."

        let catalogURL = URL(string: "https://huggingface.co/rhasspy/piper-voices/raw/main/voices.json")!
        let config = URLSessionConfiguration.default
        config.requestCachePolicy = .reloadRevalidatingCacheData
        config.timeoutIntervalForRequest = 15.0

        let session = URLSession(configuration: config)
        session.dataTask(with: catalogURL) { data, response, error in
            DispatchQueue.main.async {
                self.isLoadingCatalog = false
            }

            guard let data = data,
                  let rootDict = try? JSONSerialization.jsonObject(with: data) as? [String: [String: Any]] else {
                DispatchQueue.main.async {
                    self.loadFallbackCatalog()
                    self.statusMessage = "Using cached catalog (network unavailable)."
                }
                return
            }

            var packs: [VoiceModelPack] = []
            let baseURL = "https://huggingface.co/rhasspy/piper-voices/resolve/v1.0.0/"

            for (key, dict) in rootDict {
                let name = (dict["name"] as? String)?.capitalized ?? key
                let quality = (dict["quality"] as? String)?.capitalized ?? "Medium"

                let langObj = dict["language"] as? [String: Any]
                let lang = (langObj?["name_english"] as? String) ?? (langObj?["code"] as? String) ?? "English"

                let files = dict["files"] as? [String: [String: Any]] ?? [:]

                // Find relative path for .onnx file
                if let onnxRelPath = files.keys.first(where: { $0.hasSuffix(".onnx") && !$0.hasSuffix(".onnx.json") }) {
                    let sizeBytes = (files[onnxRelPath]?["size_bytes"] as? Double) ?? 60_000_000.0
                    let sizeMB = sizeBytes / (1024.0 * 1024.0)

                    let downloadURL = URL(string: baseURL + onnxRelPath)
                    let jsonURL = URL(string: baseURL + onnxRelPath + ".json")

                    packs.append(VoiceModelPack(
                        id: key,
                        name: "\(name) (\(quality))",
                        language: lang,
                        quality: quality,
                        sizeMB: sizeMB,
                        downloadURL: downloadURL,
                        jsonURL: jsonURL,
                        isInstalled: false
                    ))
                }
            }

            let sortedPacks = packs.sorted(by: { $0.language < $1.language })

            DispatchQueue.main.async {
                self.voicePacks = sortedPacks
                self.refreshInstalledStatus()
                self.statusMessage = "Catalog loaded successfully (\(sortedPacks.count) voices)."
            }
        }.resume()
    }

    private func loadFallbackCatalog() {
        self.voicePacks = [
            VoiceModelPack(
                id: "en_US-lessac-medium",
                name: "Lessac (Medium)",
                language: "English (United States)",
                quality: "Medium",
                sizeMB: 65.4,
                downloadURL: URL(string: "https://huggingface.co/rhasspy/piper-voices/resolve/v1.0.0/en/en_US/lessac/medium/en_US-lessac-medium.onnx"),
                jsonURL: URL(string: "https://huggingface.co/rhasspy/piper-voices/resolve/v1.0.0/en/en_US/lessac/medium/en_US-lessac-medium.onnx.json"),
                isInstalled: false
            ),
            VoiceModelPack(
                id: "en_US-amy-medium",
                name: "Amy (Medium)",
                language: "English (United States)",
                quality: "Medium",
                sizeMB: 62.1,
                downloadURL: URL(string: "https://huggingface.co/rhasspy/piper-voices/resolve/v1.0.0/en/en_US/amy/medium/en_US-amy-medium.onnx"),
                jsonURL: URL(string: "https://huggingface.co/rhasspy/piper-voices/resolve/v1.0.0/en/en_US/amy/medium/en_US-amy-medium.onnx.json"),
                isInstalled: false
            ),
            VoiceModelPack(
                id: "de_DE-thorsten-medium",
                name: "Thorsten (Medium)",
                language: "German (Germany)",
                quality: "Medium",
                sizeMB: 71.8,
                downloadURL: URL(string: "https://huggingface.co/rhasspy/piper-voices/resolve/v1.0.0/de/de_DE/thorsten/medium/de_DE-thorsten-medium.onnx"),
                jsonURL: URL(string: "https://huggingface.co/rhasspy/piper-voices/resolve/v1.0.0/de/de_DE/thorsten/medium/de_DE-thorsten-medium.onnx.json"),
                isInstalled: false
            )
        ]
        refreshInstalledStatus()
    }

    private func downloadVoicePack(_ pack: VoiceModelPack) {
        guard let modelURL = pack.downloadURL else { return }

        isDownloading[pack.id] = true
        downloadProgress[pack.id] = 0.1
        statusMessage = "Downloading \(pack.name)..."

        let config = URLSessionConfiguration.default
        config.waitsForConnectivity = true
        config.timeoutIntervalForRequest = 180.0
        config.timeoutIntervalForResource = 600.0

        let session = URLSession(configuration: config)
        let fm = FileManager.default

        // IMPORTANT: Save to the App Group container — the ONLY location both the
        // host app AND the AudioUnit extension (speechsynthesisd) can read from.
        guard let appGroupModelsDir = fm.containerURL(forSecurityApplicationGroupIdentifier: "group.org.voicegarden.mac")?
                .appendingPathComponent("models") else {
            DispatchQueue.main.async {
                self.isDownloading[pack.id] = false
                self.statusMessage = "Error: App Group container not accessible."
            }
            return
        }
        try? fm.createDirectory(at: appGroupModelsDir, withIntermediateDirectories: true)

        let destinationModelURL = appGroupModelsDir.appendingPathComponent("\(pack.id).onnx")
        let destinationJsonURL = appGroupModelsDir.appendingPathComponent("\(pack.id).onnx.json")

        var modelRequest = URLRequest(url: modelURL)
        modelRequest.httpShouldHandleCookies = true

        let task = session.dataTask(with: modelRequest) { data, response, error in
            if let error = error {
                DispatchQueue.main.async {
                    self.isDownloading[pack.id] = false
                    self.statusMessage = "Download error: \(error.localizedDescription)"
                }
                return
            }

            guard let data = data else {
                DispatchQueue.main.async {
                    self.isDownloading[pack.id] = false
                    self.statusMessage = "Invalid download response."
                }
                return
            }

            let httpResponse = response as? HTTPURLResponse
            let statusCode = httpResponse?.statusCode ?? 0

            guard statusCode == 200, data.count > 500_000 else {
                DispatchQueue.main.async {
                    self.isDownloading[pack.id] = false
                    self.statusMessage = "Download failed: HTTP \(statusCode) (Invalid or missing model binary for \(pack.name))."
                }
                return
            }

            do {
                try data.write(to: destinationModelURL, options: .atomic)

                // Download matching .onnx.json config sidecar to the same App Group dir
                if let jsonURL = pack.jsonURL {
                    let jsonTask = session.dataTask(with: jsonURL) { jsonData, _, _ in
                        if let jsonData = jsonData {
                            try? jsonData.write(to: destinationJsonURL, options: .atomic)
                        }
                    }
                    jsonTask.resume()
                }

                // Register voice with App Group defaults (voiceID|langTag format)
                let langTag = self.resolveLanguageTagFromJSON(at: destinationJsonURL, voiceID: pack.id)
                let entry = "\(pack.id)|\(langTag)"
                if let groupDefaults = UserDefaults(suiteName: "group.org.voicegarden.mac") {
                    var registered = (groupDefaults.array(forKey: "voices") as? [String]) ?? []
                    registered.removeAll { $0 == pack.id || $0.hasPrefix("\(pack.id)|") }
                    registered.append(entry)
                    groupDefaults.set(registered, forKey: "voices")
                    groupDefaults.synchronize()
                }

                DispatchQueue.main.async {
                    self.isDownloading[pack.id] = false
                    self.refreshInstalledStatus()
                    self.statusMessage = "\(pack.name) installed and registered [\(langTag)]!"
                    AVSpeechSynthesisProviderVoice.updateSpeechVoices()
                }
            } catch {
                DispatchQueue.main.async {
                    self.isDownloading[pack.id] = false
                    self.statusMessage = "Save error: \(error.localizedDescription)"
                }
            }
        }

        task.resume()
    }

    /// Resolves BCP-47 tag from a .onnx.json file, or falls back to parsing the voice ID.
    private func resolveLanguageTagFromJSON(at jsonURL: URL, voiceID: String) -> String {
        if let jsonData = try? Data(contentsOf: jsonURL),
           let jsonDict = try? JSONSerialization.jsonObject(with: jsonData) as? [String: Any] {
            if let langObj = jsonDict["language"] as? [String: Any],
               let code = langObj["code"] as? String, !code.isEmpty {
                let parts = code.replacingOccurrences(of: "_", with: "-").components(separatedBy: "-")
                if parts.count >= 2 { return "\(parts[0].lowercased())-\(parts[1].uppercased())" }
                return code
            }
            if let espeakObj = jsonDict["espeak"] as? [String: Any],
               let v = espeakObj["voice"] as? String, !v.isEmpty {
                let parts = v.replacingOccurrences(of: "_", with: "-").components(separatedBy: "-")
                if parts.count >= 2 { return "\(parts[0].lowercased())-\(parts[1].uppercased())" }
            }
        }
        let components = voiceID.components(separatedBy: "-")
        if components.count >= 2 {
            let lang = components[0].replacingOccurrences(of: "_", with: "-")
            let parts = lang.components(separatedBy: "-")
            if parts.count >= 2 && parts[0].count == 2 && parts[1].count == 2 {
                return "\(parts[0].lowercased())-\(parts[1].uppercased())"
            }
        }
        return "en-US"
    }

    private func deleteAndUnregisterVoice(_ pack: VoiceModelPack) {
        let fm = FileManager.default

        // 1. Remove from Application Support
        let appSupportDir = fm.urls(for: .applicationSupportDirectory, in: .userDomainMask).first!
            .appendingPathComponent("VoiceGarden")
        let appSupportModelsDir = appSupportDir.appendingPathComponent("models")
        try? fm.removeItem(at: appSupportModelsDir.appendingPathComponent("\(pack.id).onnx"))
        try? fm.removeItem(at: appSupportModelsDir.appendingPathComponent("\(pack.id).onnx.json"))

        // 2. Remove from /Users/Shared/VoiceGarden/models
        let sharedModelsDir = URL(fileURLWithPath: "/Users/Shared/VoiceGarden/models")
        try? fm.removeItem(at: sharedModelsDir.appendingPathComponent("\(pack.id).onnx"))
        try? fm.removeItem(at: sharedModelsDir.appendingPathComponent("\(pack.id).onnx.json"))

        // 3. Remove from AppGroup models if accessible
        if let appGroupDir = fm.containerURL(forSecurityApplicationGroupIdentifier: "group.org.voicegarden.mac")?.appendingPathComponent("models") {
            try? fm.removeItem(at: appGroupDir.appendingPathComponent("\(pack.id).onnx"))
            try? fm.removeItem(at: appGroupDir.appendingPathComponent("\(pack.id).onnx.json"))
        }

        // 4. Remove from registered plists
        for plistPath in [appSupportDir.appendingPathComponent("registered_voices.plist").path, "/Users/Shared/VoiceGarden/registered_voices.plist"] {
            if var list = NSArray(contentsOfFile: plistPath) as? [String] {
                list.removeAll { $0 == pack.id || $0.contains(pack.id) }
                (list as NSArray).write(toFile: plistPath, atomically: true)
            }
        }

        // 5. Remove from groupDefaults
        let appGroup = "group.org.voicegarden.mac"
        if let groupDefaults = UserDefaults(suiteName: appGroup) {
            var registered = groupDefaults.array(forKey: "voices") as? [String] ?? []
            registered.removeAll { $0 == pack.id || $0.contains(pack.id) }
            groupDefaults.set(registered, forKey: "voices")
            groupDefaults.set(registered, forKey: "registered_system_voices")
        }

        refreshInstalledStatus()
        statusMessage = "Unregistered and deleted '\(pack.name)'."

        DispatchQueue.global(qos: .userInitiated).async {
            AVSpeechSynthesisProviderVoice.updateSpeechVoices()
        }
    }

    private func clearAllVoicesAndReset() {
        let fm = FileManager.default

        // 1. Remove Application Support VoiceGarden directory
        let appSupportDir = fm.urls(for: .applicationSupportDirectory, in: .userDomainMask).first!
            .appendingPathComponent("VoiceGarden")
        try? fm.removeItem(at: appSupportDir)

        // 2. Remove /Users/Shared/VoiceGarden
        try? fm.removeItem(atPath: "/Users/Shared/VoiceGarden")

        // 3. Remove AppGroup models directory
        if let appGroupDir = fm.containerURL(forSecurityApplicationGroupIdentifier: "group.org.voicegarden.mac")?.appendingPathComponent("models") {
            try? fm.removeItem(at: appGroupDir)
        }

        // 4. Reset groupDefaults
        let appGroup = "group.org.voicegarden.mac"
        if let groupDefaults = UserDefaults(suiteName: appGroup) {
            groupDefaults.removeObject(forKey: "voices")
            groupDefaults.removeObject(forKey: "registered_system_voices")
        }

        refreshInstalledStatus()
        statusMessage = "Cleared all installed voices and reset registration."

        DispatchQueue.global(qos: .userInitiated).async {
            AVSpeechSynthesisProviderVoice.updateSpeechVoices()
        }
    }

    // MARK: - Cloud engine sections (Voice Store shows enabled engines' voices)

    var cloudEngineSections: [VoiceEngine] {
        engineStore.usableEngines().filter { $0.kind == .cloud }
    }

    @ViewBuilder
    private func cloudEngineSection(_ engine: VoiceEngine) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Image(systemName: engine.iconName)
                    .foregroundStyle(.secondary)
                Text("\(engine.name) — live voices")
                    .font(.headline)
                Text("nothing to download — synthesized via API")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                Spacer()
                if cloudLoading.contains(engine.id) {
                    ProgressView().scaleEffect(0.8)
                } else {
                    Button("Refresh") { loadCloudVoices(for: engine) }
                        .buttonStyle(.borderless)
                }
            }
            if let voices = cloudVoicesByEngine[engine.id], !voices.isEmpty {
                LazyVGrid(columns: [GridItem(.adaptive(minimum: 240), spacing: 8)], spacing: 8) {
                    ForEach(voices.prefix(24)) { voice in
                        VStack(alignment: .leading, spacing: 2) {
                            Text(voice.name)
                                .font(.subheadline)
                                .lineLimit(1)
                            Text("\(voice.language) • \(voice.gender)")
                                .font(.caption2)
                                .foregroundStyle(.secondary)
                        }
                        .padding(8)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .background(Color(NSColor.controlBackgroundColor))
                        .cornerRadius(6)
                    }
                }
                if voices.count > 24 {
                    Text("+ \(voices.count - 24) more voices available in the Playground voice picker")
                        .font(.caption)
                        .foregroundStyle(.tertiary)
                }
            } else if !cloudLoading.contains(engine.id) {
                Text("No voices loaded — hit Refresh.")
                    .font(.caption)
                    .foregroundStyle(.tertiary)
            }
        }
        .padding(12)
        .background(Color.accentColor.opacity(0.05))
        .cornerRadius(8)
        .onAppear { loadCloudVoices(for: engine) }
    }

    private func loadCloudVoices(for engine: VoiceEngine) {
        guard cloudVoicesByEngine[engine.id] == nil else { return }
        let key = VoiceEngineStore.credentialValue(for: engine)
        guard !key.isEmpty else { return }
        cloudLoading.insert(engine.id)
        let extra = VoiceEngineStore.extraValue(for: engine)
        DispatchQueue.global(qos: .userInitiated).async {
            let voices = VoiceGardenEngine.listVoices(provider: engine.id, apiKey: key, extraParam: extra)
            DispatchQueue.main.async {
                self.cloudVoicesByEngine[engine.id] = voices
                self.cloudLoading.remove(engine.id)
            }
        }
    }
}
