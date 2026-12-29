import AVFoundation
import SwiftUI
import VoiceGardenBridge

struct PlaygroundView: View {
    @EnvironmentObject private var store: VoiceEngineStore
    @StateObject private var playback = PreviewPlayback()
    @State private var engineID = ""
    @State private var voiceID = ""
    @State private var text = "Welcome to VoiceGarden."
    @State private var options = SynthesisOptions()
    @FocusState private var textFocused: Bool

    private var voices: [Voice] { store.voices(engineID) }
    private var selectedVoice: Voice? { voices.first { $0.id == voiceID } }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                Picker("Engine", selection: $engineID) {
                    Text("Select an engine").tag("")
                    ForEach(store.voiceEngines) { Text($0.name).tag($0.id) }
                }
                Button("Reload", systemImage: "arrow.clockwise") {
                    Task { await store.loadVoices(engineID, reload: true) }
                }
                .labelStyle(.iconOnly)
                .disabled(engineID.isEmpty || store.loadingVoices.contains(engineID))
            }
            HStack {
                Picker("Voice", selection: $voiceID) {
                    Text("Select a voice").tag("")
                    ForEach(voices) { voice in
                        Text("\(voice.name) (\(voice.languageTags.joined(separator: ", ")))").tag(voice.id)
                    }
                }
                if let voice = selectedVoice, voice.canRegister, voice.model == nil, voice.cloneID == nil {
                    Button(store.isRegistered(voice) ? "Unregister" : "Register for System Speech") {
                        store.toggleRegistration(voice)
                    }
                }
            }
            if store.loadingVoices.contains(engineID) {
                ProgressView("Loading voices…").controlSize(.small)
            } else if let error = store.errors[engineID] {
                Text(error).foregroundStyle(.secondary)
            }

            TextEditor(text: $text)
                .font(.body.monospaced())
                .frame(minHeight: 90)
                .border(.quaternary)
                .accessibilityLabel("Text to speak")
                .focused($textFocused)
            if let range = playback.highlight, let index = Range(range, in: text) {
                Text(AttributedString(text[..<index.lowerBound])
                     + highlighted(text[index]) + AttributedString(text[index.upperBound...]))
                    .lineLimit(3)
            }
            if let engine = store.engine(engineID) {
                // A phone has no room for the three sliders side by side.
                #if os(macOS)
                HStack {
                    if engine.capabilities.supportsRate { control("Rate", value: $options.rate, range: 0.5...2) }
                    if engine.capabilities.supportsPitch { control("Pitch", value: $options.pitch, range: 0.5...2) }
                    if engine.capabilities.supportsVolume { control("Volume", value: $options.volume, range: 0...1) }
                }
                #else
                VStack(alignment: .leading, spacing: 8) {
                    if engine.capabilities.supportsRate { control("Rate", value: $options.rate, range: 0.5...2) }
                    if engine.capabilities.supportsPitch { control("Pitch", value: $options.pitch, range: 0.5...2) }
                    if engine.capabilities.supportsVolume { control("Volume", value: $options.volume, range: 0...1) }
                }
                #endif
            }

            HStack {
                Button(playback.busy ? "Stop" : "Play", systemImage: playback.busy ? "stop.fill" : "play.fill") {
                    if playback.busy { playback.stop() }
                    else if let voice = selectedVoice { playback.play(text, voice: voice, options: options) }
                }
                .buttonStyle(.borderedProminent)
                .disabled(!playback.busy && (selectedVoice == nil || text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty))
                Text(playback.status).font(.caption).foregroundStyle(.secondary)
            }
        }
        .padding()
        .doneAboveKeyboard($textFocused)
        .task(id: engineID) {
            if engineID.isEmpty { engineID = store.voiceEngines.first?.id ?? "" }
            else { await store.loadVoices(engineID) }
            chooseVoice()
        }
        .onChange(of: voices) { chooseVoice() }
        .onChange(of: store.enabled) {
            if !store.voiceEngines.contains(where: { $0.id == engineID }) {
                engineID = store.voiceEngines.first?.id ?? ""
            }
        }
        .onChange(of: voiceID) { playback.discardCachedEngine() }
        .onDisappear {
            playback.stop()
            playback.discardCachedEngine()
        }
    }

    private func chooseVoice() {
        if selectedVoice == nil { voiceID = voices.first?.id ?? "" }
    }

    private func control(_ name: String, value: Binding<Float>, range: ClosedRange<Float>) -> some View {
        VStack(alignment: .leading) {
            Text("\(name) \(value.wrappedValue, specifier: "%.2f")").font(.caption)
            Slider(value: value, in: range).accessibilityLabel(name)
        }
    }

    private func highlighted(_ word: Substring) -> AttributedString {
        var text = AttributedString(word)
        text.backgroundColor = .yellow
        text.foregroundColor = .black
        return text
    }
}

@MainActor
private final class PreviewPlayback: NSObject, ObservableObject, AVSpeechSynthesizerDelegate {
    @Published var busy = false
    @Published var status = ""
    @Published var highlight: NSRange?

    private let player = AVAudioPlayerNode()
    private let output = AVAudioEngine()
    private let apple = AVSpeechSynthesizer()
    private var utterance: AVSpeechUtterance?
    private var task: Task<Void, Never>?
    private var active = UUID()
    private var engine: VoiceGardenEngine?
    private struct CachedEngine {
        let voiceID: String
        let settings: [String: String]
        let runtime: VoiceGardenEngine
    }
    private var cachedEngine: CachedEngine?

    override init() {
        super.init()
        apple.delegate = self
        output.attach(player)
    }

    func play(_ text: String, voice: Voice, options: SynthesisOptions) {
        stop()
        #if os(iOS)
        // iOS keeps the app's own audio quiet unless the session asks for it.
        let session = AVAudioSession.sharedInstance()
        try? session.setCategory(.playback, mode: .spokenAudio, options: [.duckOthers])
        try? session.setActive(true)
        #endif
        let id = active
        busy = true
        status = "Synthesizing…"
        if voice.engine == "avsynth" {
            let utterance = AVSpeechUtterance(ssmlRepresentation: text) ?? AVSpeechUtterance(string: text)
            utterance.voice = AVSpeechSynthesisVoice(identifier: voice.voice)
            utterance.rate = AVSpeechUtteranceDefaultSpeechRate * options.rate
            utterance.pitchMultiplier = options.pitch
            utterance.volume = options.volume
            self.utterance = utterance
            apple.speak(utterance)
            status = "Playing"
            return
        }

        task = Task { [self] in
            do {
                let settings = try VoiceGardenStorage.synthesisSettings(for: voice)
                let cached = cachedEngine
                cachedEngine = nil
                let runtime: VoiceGardenEngine
                if let cached, cached.voiceID == voice.id, cached.settings == settings {
                    runtime = cached.runtime
                } else {
                    if voice.engine == "omnivoice-local" { status = "Loading OmniVoice…" }
                    runtime = try await Task.detached(priority: .userInitiated) {
                        try VoiceGardenEngine(engine: voice.engine, settings: settings)
                    }.value
                }
                guard id == active else { return }
                status = "Synthesizing…"
                engine = runtime
                let audio = try await Task.detached(priority: .userInitiated) {
                    try runtime.synthesize(text, voice: voice.voice, options: options)
                }.value
                guard id == active else { return }
                engine = nil
                if voice.engine == "omnivoice-local" {
                    cachedEngine = .init(voiceID: voice.id, settings: settings, runtime: runtime)
                }
                let buffer = try audio.pcmBuffer()
                output.disconnectNodeOutput(player)
                output.connect(player, to: output.mainMixerNode, format: buffer.format)
                try output.start()
                player.scheduleBuffer(buffer, completionCallbackType: .dataPlayedBack) { [weak self] _ in
                    Task { @MainActor in self?.complete(id) }
                }
                player.play()
                status = "Playing"
                var cursor = 0.0
                for marker in audio.markers {
                    try await Task.sleep(for: .seconds(max(0, marker.start - cursor)))
                    guard active == id, busy else { return }
                    highlight = marker.range
                    cursor = marker.start
                }
            } catch {
                if active == id { stop(); status = error.localizedDescription }
            }
        }
    }

    func discardCachedEngine() { cachedEngine = nil }

    func stop() {
        active = UUID()
        task?.cancel()
        task = nil
        engine?.stop()
        engine = nil
        utterance = nil
        apple.stopSpeaking(at: .immediate)
        player.stop()
        output.stop()
        highlight = nil
        if busy { status = "Stopped" }
        busy = false
    }

    private func complete(_ id: UUID) {
        guard id == active, busy else { return }
        stop()
        status = "Playback complete"
    }

    nonisolated func speechSynthesizer(_ synthesizer: AVSpeechSynthesizer, didFinish utterance: AVSpeechUtterance) {
        Task { @MainActor in if self.utterance === utterance { complete(active) } }
    }

    nonisolated func speechSynthesizer(_ synthesizer: AVSpeechSynthesizer, willSpeakRangeOfSpeechString range: NSRange,
                                      utterance: AVSpeechUtterance) {
        Task { @MainActor in if self.utterance === utterance { highlight = range } }
    }
}
