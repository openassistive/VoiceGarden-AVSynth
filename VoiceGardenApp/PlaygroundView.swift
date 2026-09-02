import SwiftUI
import AVFoundation
import VoiceGardenBridge
import VoiceGardenBridgeC

struct SelectableVoice: Identifiable, Hashable {
    let id: String
    let name: String
    let provider: String
    let language: String
    let gender: String
    let path: String?
}

struct VoiceGroup: Identifiable {
    let id: String
    let provider: String
    let voices: [SelectableVoice]
}

struct HighlightingTextRenderer: View {
    let fullText: String
    let range: NSRange?

    var body: some View {
        var attributed = AttributedString(fullText)
        if let range = range,
           let strRange = Range(range, in: fullText),
           let attrRange = Range(strRange, in: attributed) {
            attributed[attrRange].backgroundColor = .yellow
            attributed[attrRange].foregroundColor = .black
        }
        return Text(attributed)
            .font(.system(.title3, design: .rounded))
            .lineSpacing(6)
    }
}

struct PlaygroundView: View {
    @State private var inputText: String = "Welcome to VoiceGarden on macOS! Neural speech synthesis is running offline natively."
    @State private var rate: Float = 1.0
    @State private var pitch: Float = 1.0
    @State private var volume: Float = 1.0
    @State private var isPlaying: Bool = false
    @State private var highlightedRange: NSRange? = nil
    @State private var statusText: String = "Ready for synthesis"
    
    @State private var selectedEngineFilter: String = "All"
    @State private var availableVoices: [SelectableVoice] = []
    @State private var selectedVoiceID: String = ""

    // Audio Engine for speaker playback
    @State private var audioEngine = AVAudioEngine()
    @State private var playerNode = AVAudioPlayerNode()

    var engineFilters: [String] {
        var filters = ["All", "ONNX Local"]
        let groupDefaults = UserDefaults(suiteName: "group.org.voicegarden.mac") ?? .standard
        let stdDefaults = UserDefaults.standard

        func hasKey(_ key: String) -> Bool {
            if let val = groupDefaults.string(forKey: key), !val.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty { return true }
            return !(stdDefaults.string(forKey: key) ?? "").trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        }

        if hasKey("azure_speech_key") { filters.append("Azure Speech") }
        if hasKey("elevenlabs_api_key") { filters.append("ElevenLabs") }
        if hasKey("openai_api_key") { filters.append("OpenAI Speech") }
        if hasKey("google_tts_key") { filters.append("Google Cloud") }
        if hasKey("aws_polly_key") { filters.append("Amazon Polly") }
        if hasKey("watson_key") { filters.append("IBM Watson") }
        if hasKey("cartesia_key") { filters.append("Cartesia AI") }
        if hasKey("deepgram_key") { filters.append("Deepgram Aura") }
        if hasKey("playht_key") { filters.append("Play.ht") }
        if hasKey("rime_key") { filters.append("Rime AI") }
        if hasKey("inworld_key") { filters.append("Inworld AI") }
        return filters
    }

    var groupedVoices: [VoiceGroup] {
        let filtered = availableVoices.filter { voice in
            if selectedEngineFilter == "All" { return true }
            return voice.provider == selectedEngineFilter
        }
        let dictionary = Dictionary(grouping: filtered, by: { $0.provider })
        return dictionary.map { VoiceGroup(id: $0.key, provider: $0.key, voices: $0.value) }
            .sorted(by: { $0.provider < $1.provider })
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            HStack {
                Text("TTS Diagnostic Playground")
                    .font(.title)
                    .bold()
                Spacer()
                Button(action: loadAvailableVoices) {
                    Label("Reload Voices", systemImage: "arrow.triangle.2.circlepath")
                }
                .buttonStyle(.borderless)
            }

            // Engine Provider Filter & Broken-up Voice Picker
            VStack(alignment: .leading, spacing: 8) {
                HStack {
                    Text("Engine Filter:")
                        .font(.subheadline)
                        .bold()
                    Picker("Engine Filter", selection: $selectedEngineFilter) {
                        ForEach(engineFilters, id: \.self) { filter in
                            Text(filter).tag(filter)
                        }
                    }
                    .pickerStyle(.segmented)
                    .frame(maxWidth: 600)
                    .onChange(of: selectedEngineFilter) {
                        ensureValidVoiceSelection()
                    }
                }

                HStack {
                    Text("Selected Voice:")
                        .font(.headline)
                    Picker("Selected Voice", selection: $selectedVoiceID) {
                        ForEach(groupedVoices) { group in
                            Section(header: Text(group.provider)) {
                                ForEach(group.voices) { voice in
                                    Text("\(voice.name) (\(voice.language) • \(voice.gender))")
                                        .tag(voice.id)
                                }
                            }
                        }
                    }
                    .pickerStyle(.menu)
                    .frame(maxWidth: 420)

                    Button(action: registerSelectedVoiceWithSystem) {
                        Label("Register for macOS System Speech", systemImage: "badge.plus.radiowaves.forward")
                    }
                    .buttonStyle(.bordered)

                    Button(action: checkSystemSpeechStatus) {
                        Label("Check System Voices", systemImage: "checkmark.seal")
                    }
                    .buttonStyle(.bordered)

                    Spacer()
                }
            }

            // Interactive Text Box & Real-Time Glowing Highlighting View
            VStack(alignment: .leading, spacing: 12) {
                Text("Input Text / Real-Time Karaoke Highlight")
                    .font(.caption)
                    .foregroundColor(.secondary)

                HighlightingTextRenderer(fullText: inputText, range: isPlaying ? highlightedRange : nil)
                    .padding(12)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .background(Color(NSColor.controlBackgroundColor))
                    .cornerRadius(8)
                    .overlay(
                        RoundedRectangle(cornerRadius: 8)
                            .stroke(Color.accentColor.opacity(0.3), lineWidth: 1)
                    )

                TextEditor(text: $inputText)
                    .font(.system(.body, design: .monospaced))
                    .padding(6)
                    .overlay(
                        RoundedRectangle(cornerRadius: 6)
                            .stroke(Color.gray.opacity(0.3), lineWidth: 1)
                    )
                    .frame(height: 80)
            }

            HStack(spacing: 24) {
                VStack(alignment: .leading) {
                    Text("Speed (Rate): \(String(format: "%.2f", rate))")
                    Slider(value: $rate, in: 0.5...2.0)
                }

                VStack(alignment: .leading) {
                    Text("Pitch: \(String(format: "%.2f", pitch))")
                    Slider(value: $pitch, in: 0.5...2.0)
                }

                VStack(alignment: .leading) {
                    Text("Volume: \(String(format: "%.2f", volume))")
                    Slider(value: $volume, in: 0.0...2.0)
                }
            }
            .padding(.vertical, 4)

            HStack {
                Button(action: toggleSynthesis) {
                    Label(isPlaying ? "Stop Playback" : "Synthesize & Play Out Loud", systemImage: isPlaying ? "stop.fill" : "play.fill")
                }
                .buttonStyle(.borderedProminent)

                Spacer()

                Text(statusText)
                    .font(.footnote)
                    .foregroundColor(.secondary)
            }
        }
        .padding()
        .onAppear {
            loadAvailableVoices()
        }
        .onReceive(NotificationCenter.default.publisher(for: UserDefaults.didChangeNotification)) { _ in
            loadAvailableVoices()
        }
        .onDisappear {
            stopAudioEngine()
        }
    }

    private func ensureValidVoiceSelection() {
        let allValidVoices = groupedVoices.flatMap(\.voices)
        if !allValidVoices.contains(where: { $0.id == selectedVoiceID }) {
            selectedVoiceID = allValidVoices.first?.id ?? ""
        }
    }

    private func registerSelectedVoiceWithSystem() {
        guard let voice = availableVoices.first(where: { $0.id == selectedVoiceID }) else { return }

        let appGroup = "group.org.voicegarden.mac"
        guard let groupDefaults = UserDefaults(suiteName: appGroup) else {
            statusText = "Error: App Group '\(appGroup)' not accessible."
            return
        }

        // Resolve the language tag NOW (safe: we're on main thread in the host app, not in the XPC extension)
        // Store as "voiceID|langTag" so the AudioUnit's speechVoices getter can be zero-I/O
        let langTag = resolveLanguageTag(for: voice.id)
        let entry = "\(voice.id)|\(langTag)"

        var registered = (groupDefaults.array(forKey: "voices") as? [String]) ?? []
        // Remove any old plain entry for this voice before adding tagged entry
        registered.removeAll { $0 == voice.id || $0.hasPrefix("\(voice.id)|") }
        registered.append(entry)
        groupDefaults.set(registered, forKey: "voices")
        groupDefaults.synchronize()

        // Tell macOS the voice list has changed
        AVSpeechSynthesisProviderVoice.updateSpeechVoices()
        statusText = "Registered '\(voice.name)' [\(langTag)] with macOS System Speech!"
    }

    /// Resolves BCP-47 language tag from the .onnx.json sidecar. Safe to call on main thread.
    private func resolveLanguageTag(for voiceID: String) -> String {
        let cleanID = voiceID
            .replacingOccurrences(of: "org.voicegarden.mac.voice.", with: "")
            .replacingOccurrences(of: "org.voicegarden.voice.", with: "")

        let fm = FileManager.default
        let appSupportModels = fm.urls(for: .applicationSupportDirectory, in: .userDomainMask).first!
            .appendingPathComponent("VoiceGarden/models").path

        for baseDir in [appSupportModels, "/tmp/VoiceGarden/models"] {
            let jsonPath = "\(baseDir)/\(cleanID).onnx.json"
            if fm.fileExists(atPath: jsonPath),
               let jsonData = try? Data(contentsOf: URL(fileURLWithPath: jsonPath)),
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
                    return v
                }
            }
        }
        // Fallback: parse from filename e.g. en_GB-aru-medium → en-GB
        let components = cleanID.components(separatedBy: "-")
        if components.count >= 2 {
            let lang = components[0].replacingOccurrences(of: "_", with: "-")
            let parts = lang.components(separatedBy: "-")
            if parts.count >= 2 && parts[0].count == 2 && parts[1].count == 2 {
                return "\(parts[0].lowercased())-\(parts[1].uppercased())"
            }
        }
        return "en-US"
    }

    private func checkSystemSpeechStatus() {
        // Read what we've actually stored in groupDefaults (what speechsynthesisd will see)
        let appGroup = "group.org.voicegarden.mac"
        guard let groupDefaults = UserDefaults(suiteName: appGroup) else {
            statusText = "Error: App Group not accessible."
            return
        }
        let stored = (groupDefaults.array(forKey: "voices") as? [String]) ?? []
        if stored.isEmpty {
            statusText = "No voices registered yet. Use 'Register for macOS System Speech' first."
        } else {
            statusText = "Registered \(stored.count) voice(s) in App Group: \(stored.joined(separator: ", "))"
            NSLog("[Diagnostic] groupDefaults[voices] = %@", stored)
        }
    }

    private func prepareAudioEngine(sampleRate: Double) {
        let monoFormat = AVAudioFormat(standardFormatWithSampleRate: sampleRate, channels: 1)!
        audioEngine.stop()
        playerNode.stop()
        audioEngine.reset()

        audioEngine.attach(playerNode)
        audioEngine.connect(playerNode, to: audioEngine.mainMixerNode, format: monoFormat)
        playerNode.volume = self.volume

        do {
            try audioEngine.start()
            playerNode.play()
        } catch {
            print("Failed to start Mac audio engine: \(error)")
        }
    }

    private func stopAudioEngine() {
        playerNode.stop()
        audioEngine.stop()
    }

    private func loadAvailableVoices() {
        var voices: [SelectableVoice] = []

        // Local ONNX Voices
        let fm = FileManager.default
        let appSupportModelsDir = fm.urls(for: .applicationSupportDirectory, in: .userDomainMask).first!
            .appendingPathComponent("VoiceGarden/models")
        let sharedModelsDir = URL(fileURLWithPath: "/Users/Shared/VoiceGarden/models")
        let appGroupDir = fm.containerURL(forSecurityApplicationGroupIdentifier: "group.org.voicegarden.mac")?.appendingPathComponent("models")

        var scannedNames = Set<String>()
        for dirURL in [appSupportModelsDir, sharedModelsDir, appGroupDir].compactMap({ $0 }) {
            if let files = try? fm.contentsOfDirectory(at: dirURL, includingPropertiesForKeys: nil) {
                for file in files where file.pathExtension == "onnx" {
                    let name = file.deletingPathExtension().lastPathComponent
                    if !scannedNames.contains(name) {
                        scannedNames.insert(name)
                        voices.append(SelectableVoice(id: name, name: name.capitalized, provider: "ONNX Local", language: "en-US", gender: "Neutral", path: file.path))
                    }
                }
            }
        }

        let groupDefaults = UserDefaults(suiteName: "group.org.voicegarden.mac") ?? .standard
        let stdDefaults = UserDefaults.standard

        func getSetting(_ key: String) -> String {
            if let val = groupDefaults.string(forKey: key), !val.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                return val
            }
            return stdDefaults.string(forKey: key) ?? ""
        }

        // Dynamically fetch cloud voices using Rust C FFI (VoiceGardenEngine.listVoices)
        let cloudProviders = [
            ("azure", "azure_speech_key", "azure_region"),
            ("elevenlabs", "elevenlabs_api_key", ""),
            ("openai", "openai_api_key", ""),
            ("google", "google_tts_key", ""),
            ("aws", "aws_polly_key", ""),
            ("watson", "watson_key", ""),
            ("wit", "wit_key", ""),
            ("cartesia", "cartesia_key", ""),
            ("deepgram", "deepgram_key", ""),
            ("playht", "playht_key", ""),
            ("rime", "rime_key", ""),
            ("inworld", "inworld_key", "")
        ]

        for (prov, keyName, extraName) in cloudProviders {
            let key = getSetting(keyName)
            if !key.isEmpty {
                let extra = extraName.isEmpty ? "" : getSetting(extraName)
                let dynamicVoices = VoiceGardenEngine.listVoices(provider: prov, apiKey: key, extraParam: extra)
                for v in dynamicVoices {
                    voices.append(SelectableVoice(id: v.id, name: v.name, provider: v.provider, language: v.language, gender: v.gender, path: nil))
                }
            }
        }

        if voices.isEmpty {
            voices.append(SelectableVoice(id: "default-fallback", name: "VoiceGarden Default", provider: "Fallback", language: "en-US", gender: "Neutral", path: nil))
        }

        self.availableVoices = voices
        ensureValidVoiceSelection()
    }

    private func toggleSynthesis() {
        if isPlaying {
            stopAudioEngine()
            isPlaying = false
            statusText = "Stopped"
            return
        }

        guard let selectedVoice = availableVoices.first(where: { $0.id == selectedVoiceID }) else {
            statusText = "Please select a valid voice engine."
            return
        }

        isPlaying = true
        statusText = "Synthesizing with \(selectedVoice.name)..."

        // Handle Cloud Voice Synthesis (Azure / ElevenLabs / OpenAI)
        if selectedVoice.path == nil {
            let groupDefaults = UserDefaults(suiteName: "group.org.voicegarden.mac") ?? .standard
            let stdDefaults = UserDefaults.standard

            func getSetting(_ key: String) -> String {
                if let val = groupDefaults.string(forKey: key), !val.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty { return val }
                return stdDefaults.string(forKey: key) ?? ""
            }

            if selectedVoice.provider == "Azure Speech" {
                let key = getSetting("azure_speech_key")
                let region = getSetting("azure_region")
                statusText = "Synthesizing with Azure (\(selectedVoice.name))..."

                VoiceGardenEngine.synthesizeAzureCloudVoice(
                    voiceId: selectedVoice.id,
                    language: selectedVoice.language,
                    text: inputText,
                    apiKey: key,
                    region: region.isEmpty ? "eastus" : region,
                    options: VoiceGardenSynthesisOptions(rate: rate, pitch: pitch, volume: volume)
                ) { result in
                    DispatchQueue.main.async {
                        switch result {
                        case .success(let (samples, sampleRate, markers)):
                            self.prepareAudioEngine(sampleRate: sampleRate)

                            let format = AVAudioFormat(standardFormatWithSampleRate: sampleRate, channels: 1)!
                            let frameCount = AVAudioFrameCount(samples.count)
                            if let pcmBuffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: frameCount) {
                                pcmBuffer.frameLength = frameCount
                                if let channelData = pcmBuffer.floatChannelData?[0] {
                                    for (index, sample) in samples.enumerated() {
                                        channelData[index] = sample
                                    }
                                }
                                self.playerNode.scheduleBuffer(pcmBuffer)
                            }

                            for marker in markers {
                                let startTime = marker.start_time_seconds
                                let offset = Int(marker.char_offset)
                                let length = Int(marker.char_length)
                                DispatchQueue.main.asyncAfter(deadline: .now() + startTime) {
                                    if self.isPlaying {
                                        self.highlightedRange = NSRange(location: offset, length: length)
                                    }
                                }
                            }

                            let duration = Double(samples.count) / sampleRate
                            DispatchQueue.main.asyncAfter(deadline: .now() + duration) {
                                if self.isPlaying {
                                    self.isPlaying = false
                                    self.highlightedRange = nil
                                    self.statusText = "Azure playback complete."
                                }
                            }
                        case .failure(let error):
                            self.isPlaying = false
                            self.statusText = "Azure error: \(error.localizedDescription)"
                        }
                    }
                }
                return
            } else {
                statusText = "Cloud engine \(selectedVoice.provider) is ready."
                isPlaying = false
                return
            }
        }

        guard let modelPath = selectedVoice.path else { return }

        // Handle Local ONNX Model Synthesis
        DispatchQueue.global(qos: .default).async {
            guard let engine = VoiceGardenEngine(modelPath: modelPath) else {
                DispatchQueue.main.async {
                    self.statusText = "Failed to initialize engine for \(selectedVoice.name)"
                    self.isPlaying = false
                }
                return
            }

            let sampleRate = Double(engine.sampleRate > 0 ? engine.sampleRate : 22050)
            guard let format = AVAudioFormat(standardFormatWithSampleRate: sampleRate, channels: 1) else {
                DispatchQueue.main.async {
                    self.statusText = "Invalid audio format"
                    self.isPlaying = false
                }
                return
            }

            // Prepare audio engine with mono format
            DispatchQueue.main.sync {
                self.prepareAudioEngine(sampleRate: sampleRate)
            }

            var totalSamples = 0
            let result = engine.synthesize(
                input: self.inputText,
                isSSML: self.inputText.contains("<speak>"),
                options: VoiceGardenSynthesisOptions(rate: self.rate, pitch: self.pitch, volume: self.volume),
                audioHandler: { samples in
                    guard !samples.isEmpty else { return }
                    totalSamples += samples.count

                    let frameCount = AVAudioFrameCount(samples.count)
                    if let pcmBuffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: frameCount) {
                        pcmBuffer.frameLength = frameCount
                        if let channelData = pcmBuffer.floatChannelData?[0] {
                            for (index, sample) in samples.enumerated() {
                                channelData[index] = sample
                            }
                        }
                        self.playerNode.scheduleBuffer(pcmBuffer)
                    }
                },
                markerHandler: { marker in
                    let startTime = marker.start_time_seconds
                    let offset = Int(marker.char_offset)
                    let length = Int(marker.char_length)
                    DispatchQueue.main.asyncAfter(deadline: .now() + startTime) {
                        if self.isPlaying {
                            self.highlightedRange = NSRange(location: offset, length: length)
                        }
                    }
                }
            )

            let duration = max(0.5, Double(totalSamples) / sampleRate)
            DispatchQueue.main.asyncAfter(deadline: .now() + duration) {
                if self.isPlaying {
                    self.isPlaying = false
                    self.highlightedRange = nil
                    self.statusText = result == 0 ? "Playback complete." : "Synthesis returned code \(result)"
                }
            }
        }
    }
}
