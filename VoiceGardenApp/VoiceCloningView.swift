import AppKit
import SwiftUI
import UniformTypeIdentifiers
import VoiceGardenBridge

struct VoiceCloningView: View {
    @EnvironmentObject private var store: VoiceEngineStore
    @State private var enrolledEngines: [String] = []
    @StateObject private var recording = CloneRecording()
    @State private var engine = ""
    @State private var model = ""
    @State private var name = ""
    @State private var language: String?
    @State private var engineLanguages: [String] = []
    @State private var speechLanguages: [String] = []
    @State private var sample: URL?
    @State private var transcript = ""
    @State private var automaticTranscript: String?
    @State private var transcriptJob: TranscriptJob?
    @State private var transcribing = false
    @State private var transcriptionError: String?

    private struct TranscriptJob: Equatable {
        let id = UUID()
        let source: URL
        let language: String
    }
    @State private var consent: VoiceCloning.Consent?
    @State private var consentRecording: URL?
    @State private var consentMetadata: [String: String] = [:]
    @State private var project = ""
    @State private var permitted = false
    @State private var busy = false
    @State private var status = ""
    @State private var removal: SavedClone?

    private let references = ["sherpaonnx", "omnivoice-local", "pocket"]
    private var usesReferenceFile: Bool { references.contains(engine) }
    private var onDevice: Bool { usesReferenceFile || engine == "qwen3-local" }
    private var hasManualModel: Bool {
        guard engine != "sherpaonnx", let setup = store.engine(engine) else { return false }
        return store.isConfigured(setup)
    }

    private var modelOptions: [LocalModel] {
        store.models.filter {
            $0.engine == engine && $0.supportsReferenceCloning && ($0.installed || $0.canInstall)
        }
    }

    private var usesManualModel: Bool {
        hasManualModel && (model == "manual" || (model.isEmpty && !modelOptions.contains(where: \.installed)))
    }

    private var selectedModel: LocalModel? {
        if usesManualModel { return nil }
        return modelOptions.first { $0.id == model }
            ?? modelOptions.first(where: \.installed)
            ?? modelOptions.first { $0.modelType == "pocket" && $0.id.hasSuffix("-int8") }
            ?? modelOptions.first
    }

    private var modelReady: Bool {
        guard ["sherpaonnx", "qwen3-local", "omnivoice-local"].contains(engine) else { return true }
        if let selectedModel { return selectedModel.installed }
        return engine != "sherpaonnx" && hasManualModel
    }

    private var requiresTranscript: Bool {
        engine == "omnivoice-local" || selectedModel?.modelType == "zipvoice"
    }

    private var languageOptions: [String] {
        if engine == "google" { return [consent?.locale ?? "en-US"] }
        let supported: [String]
        switch engine {
        case "pocket": supported = ["en"]
        case "sherpaonnx": supported = selectedModel?.languages.map(\.code) ?? ["en"]
        case "qwen3-local", "omnivoice-local": supported = engineLanguages
        default: supported = speechLanguages
        }
        return VoiceCloning.languageOptions(supported: supported, preferred: Locale.preferredLanguages)
    }

    private var selectedLanguage: String {
        if let language, languageOptions.contains(language) { return language }
        return languageOptions.first ?? "en-US"
    }

    private func languageLabel(_ tag: String) -> String {
        let label = Locale.current.localizedString(forIdentifier: tag) ?? tag
        return "\(label) · \(tag)"
    }

    private var choices: [EngineSetup] {
        store.engines.filter { setup in
            guard store.enabled.contains(setup.id) else { return false }
            if setup.id == "pocket" { return !(store.settings(setup)["bundleDir"] ?? "").isEmpty }
            if setup.id == "google" { return !(store.settings(setup)["accessToken"] ?? "").isEmpty }
            if ["sherpaonnx", "qwen3-local", "omnivoice-local"].contains(setup.id) { return true }
            return enrolledEngines.contains(setup.id) && store.isConfigured(setup)
        }
    }

    private var modelSelector: some View {
        Group {
            if !modelOptions.isEmpty {
                Picker("Model", selection: Binding(
                    get: { usesManualModel ? "manual" : selectedModel?.id ?? "" },
                    set: { model = $0 }
                )) {
                    ForEach(modelOptions) { Text($0.name).tag($0.id) }
                    if hasManualModel { Text("Use model files from Voice Engines").tag("manual") }
                }
                .disabled(busy)
                if let selectedModel, !selectedModel.installed {
                    LabeledContent("\(Int(selectedModel.filesizeMb.rounded())) MB download") {
                        ModelInstallControl(model: selectedModel)
                    }
                    if !store.modelStatus.isEmpty { Text(store.modelStatus).foregroundStyle(.secondary) }
                }
            } else if engine == "sherpaonnx" {
                Text("Sherpa supports cloning with PocketTTS and ZipVoice models.")
                    .foregroundStyle(.secondary)
            }
        }
    }

    var body: some View {
        Form {
            Section("Create a Voice") {
                Picker("Engine", selection: Binding(get: { engine }, set: selectEngine)) {
                    Text("Select an engine").tag("")
                    ForEach(choices) { Text($0.name).tag($0.id) }
                }
                .disabled(busy || recording.active != nil || recording.requestingPermission)
                if engine.isEmpty {
                    Text("Enable and configure a cloning-capable engine in Voice Engines.")
                        .foregroundStyle(.secondary)
                } else {
                    TextField("Voice name", text: $name)
                    modelSelector
                    if engine == "google" {
                        LabeledContent("Consent language", value: languageLabel(selectedLanguage))
                    } else {
                        Picker("Reference language", selection: Binding(
                            get: { selectedLanguage }, set: { language = $0 }
                        )) {
                            ForEach(languageOptions, id: \.self) { Text(languageLabel($0)).tag($0) }
                        }
                        .disabled(busy)
                    }
                    if engine == "sherpaonnx" {
                        Text("PocketTTS uses reference audio. ZipVoice also needs its transcript.")
                            .font(.caption).foregroundStyle(.secondary)
                    }
                    recordingRow(.reference, selected: $sample)
                    if requiresTranscript {
                        TextField("Reference transcript", text: $transcript, axis: .vertical)
                            .lineLimit(2...5)
                        HStack {
                            if transcribing { ProgressView("Transcribing on this Mac…").controlSize(.small) }
                            else {
                                Button("Transcribe on Mac") { queueTranscript(replace: true) }
                                    .disabled(sample == nil || busy || recording.active != nil)
                            }
                            if automaticTranscript != nil && !transcript.isEmpty {
                                Text("Check the transcript against the recording.")
                                    .font(.caption).foregroundStyle(.secondary)
                            }
                        }
                        if let transcriptionError { Text(transcriptionError).font(.caption).foregroundStyle(.secondary) }
                    }
                    if let consent {
                        LabeledContent("Consent script") { Text(consent.script).textSelection(.enabled) }
                        recordingRow(.consent, selected: $consentRecording)
                        forConsentFields(consent)
                        TextField("Project ID", text: $project)
                    }
                    Toggle(onDevice ? "I have permission to use this voice"
                           : "I have permission to send this recording to the selected provider",
                           isOn: $permitted)
                    Button(onDevice ? "Save Local Voice" : "Create Voice") {
                        Task { await create() }
                    }
                    .buttonStyle(.borderedProminent)
                    .disabled(!canSubmit)
                    if let submitBlocker, !busy {
                        Text(submitBlocker)
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                }
                if recording.requestingPermission { ProgressView("Requesting microphone access…").controlSize(.small) }
                if let message = recording.error { Text(message).foregroundStyle(.secondary) }
                if busy { ProgressView().controlSize(.small) }
                if !status.isEmpty { Text(status).foregroundStyle(.secondary) }
            }
            Section("Saved Voices") {
                if store.clones.isEmpty { Text("No saved voices").foregroundStyle(.secondary) }
                ForEach(store.clones) { clone in
                    HStack {
                        VStack(alignment: .leading) {
                            Text(clone.name)
                            Text(store.engine(clone.engine)?.name ?? clone.engine)
                                .font(.caption).foregroundStyle(.secondary)
                        }
                        Spacer()
                        if clone.jobId != nil {
                            Button("Check Enrollment") { Task { await poll(clone) } }.disabled(busy)
                        } else if let voice = clone.voice, voice.canRegister {
                            Button(store.isRegistered(voice) ? "Unregister" : "Register for System Speech") {
                                store.toggleRegistration(voice)
                            }
                            .disabled(!store.enabled.contains(voice.engine))
                        }
                        Button("Remove…", role: .destructive) { removal = clone }.disabled(busy)
                    }
                }
            }
        }
        .formStyle(.grouped)
        .task {
            do { enrolledEngines = try VoiceCloning.engines() }
            catch { status = error.localizedDescription }
            speechLanguages = await Task.detached { ReferenceTranscriber.languageTags }.value
        }
        .task(id: engine) { await loadEngine() }
        .task(id: transcriptJob) { await transcribeReference() }
        .onChange(of: sample) {
            transcript = ""
            automaticTranscript = nil
            queueTranscript()
        }
        .onChange(of: selectedLanguage) { queueTranscript() }
        .onChange(of: requiresTranscript) { queueTranscript() }
        .onDisappear { recording.cancel() }
        .confirmationDialog("Remove \(removal?.name ?? "voice")?", isPresented: Binding(
            get: { removal != nil }, set: { if !$0 { removal = nil } }
        ), titleVisibility: .visible) {
            Button("Remove Voice", role: .destructive) {
                guard let clone = removal else { return }
                removal = nil
                Task { await remove(clone) }
            }
        } message: {
            Text("Removes the voice from VoiceGarden and requests deletion from the provider when supported.")
        }
    }

    private var canSubmit: Bool { submitBlocker == nil }

    private var submitBlocker: String? {
        if busy { return "Creating voice…" }
        if recording.requestingPermission { return "Waiting for microphone access." }
        if recording.active != nil { return "Stop recording to continue." }
        if engine.isEmpty { return "Choose a voice engine." }
        if let selectedModel, store.modelOperation == selectedModel.id {
            return "Waiting for the model installation to finish."
        }
        if !modelReady { return "Install the selected model above." }
        if name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty { return "Enter a voice name." }
        if sample == nil { return "Record or choose a reference recording." }
        if requiresTranscript && transcript.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            return transcribing ? "Transcribing the reference recording…"
                : "Enter the words spoken in the reference recording, or use Transcribe on Mac."
        }
        if !permitted { return "Confirm that you have permission to use this voice." }
        if ["azure", "google"].contains(engine) {
            guard let consent else { return "Waiting for the provider’s consent requirements." }
            if consentRecording == nil { return "Record or choose a consent recording." }
            if project.isEmpty { return "Enter the project ID." }
            if consent.metadataKeys.contains(where: {
                !["locale", "language_code"].contains($0) && (consentMetadata[$0] ?? "").isEmpty
            }) { return "Complete the consent details above." }
        }
        return nil
    }

    @ViewBuilder
    private func forConsentFields(_ consent: VoiceCloning.Consent) -> some View {
        ForEach(consent.metadataKeys.filter { !["locale", "language_code"].contains($0) }, id: \.self) { key in
            TextField(key == "voiceTalentName" ? "Voice talent’s name" : "Company name", text: Binding(
                get: { consentMetadata[key] ?? "" }, set: { consentMetadata[key] = $0 }
            ))
        }
    }

    private func recordingRow(_ input: CloneRecording.Input, selected: Binding<URL?>) -> some View {
        LabeledContent(input == .reference ? "Reference recording" : "Consent recording") {
            HStack {
                if recording.active == input {
                    Label("Recording…", systemImage: "mic.fill")
                        .foregroundStyle(.red)
                    Button("Stop", systemImage: "stop.fill") {
                        if let url = recording.stop() {
                            selected.wrappedValue = url
                            permitted = false
                        }
                    }
                } else {
                    if let url = selected.wrappedValue {
                        Text(recording.recorded(input) ? "Mic recording" : url.lastPathComponent)
                            .lineLimit(1)
                        if recording.recorded(input) {
                            Button("Preview", systemImage: "play.fill") { recording.preview(input) }
                                .labelStyle(.iconOnly)
                        }
                        Button("Clear", systemImage: "xmark.circle") {
                            recording.discard(input)
                            selected.wrappedValue = nil
                            permitted = false
                        }
                        .labelStyle(.iconOnly)
                    }
                    Button(selected.wrappedValue == nil ? "Record" : "Record Again", systemImage: "mic") {
                        Task { await recording.start(input) }
                    }
                    Button("Choose File…") {
                        let panel = NSOpenPanel()
                        panel.allowedContentTypes = input == .consent ? [.audio] : usesReferenceFile ? [.wav] : [.audio, .zip]
                        if panel.runModal() == .OK, let url = panel.url {
                            recording.discard(input)
                            selected.wrappedValue = url
                            permitted = false
                        }
                    }
                }
            }
            .disabled(busy || recording.requestingPermission
                      || (recording.active != nil && recording.active != input))
        }
    }

    private func queueTranscript(replace: Bool = false) {
        transcriptJob = nil
        transcribing = false
        transcriptionError = nil
        guard requiresTranscript, let sample, !busy,
              replace || transcript.isEmpty || transcript == automaticTranscript else { return }
        transcriptJob = TranscriptJob(source: sample, language: selectedLanguage)
    }

    private func transcribeReference() async {
        guard let job = transcriptJob else { return }
        let previous = transcript
        transcribing = true
        defer { if transcriptJob == job { transcribing = false } }
        do {
            let text = try await ReferenceTranscriber.transcribe(job.source, language: job.language)
            guard !Task.isCancelled, transcriptJob == job, transcript == previous else { return }
            transcript = text
            automaticTranscript = text
        } catch {
            if !Task.isCancelled, transcriptJob == job {
                transcriptionError = error.localizedDescription
            }
        }
    }

    private func resetDraft() {
        recording.cancel()
        name = ""
        transcriptJob = nil
        transcript = ""
        automaticTranscript = nil
        transcribing = false
        transcriptionError = nil
        recording.discard(.reference)
        recording.discard(.consent)
        permitted = false
        sample = nil
        consentRecording = nil
        consentMetadata = [:]
        project = ""
    }

    private func selectEngine(_ id: String) {
        guard engine != id else { return }
        resetDraft()
        engineLanguages = []
        language = nil
        model = ""
        consent = nil
        status = ""
        engine = id
    }

    private func loadEngine() async {
        let id = engine
        if ["qwen3-local", "omnivoice-local"].contains(id), engineLanguages.isEmpty {
            do {
                let available = try await Task.detached { try VoiceCloning.languageTags(engine: id) }.value
                if !Task.isCancelled, engine == id { engineLanguages = available }
            } catch { if !Task.isCancelled, engine == id { status = error.localizedDescription } }
        }
        guard !Task.isCancelled, consent == nil, ["azure", "google"].contains(id),
              let setup = store.engine(id) else { return }
        let request = VoiceCloning.Request(action: "consent", engine: id, credentials: store.settings(setup))
        do {
            let spec = try await Task.detached { try VoiceCloning.request(request, as: VoiceCloning.Consent.self) }.value
            if !Task.isCancelled, engine == id { consent = spec }
        } catch { if !Task.isCancelled, engine == id { status = error.localizedDescription } }
    }

    private func create() async {
        guard let source = sample, let setup = store.engine(engine), canSubmit else { return }
        var clone = SavedClone(engine: engine, name: name.trimmingCharacters(in: .whitespacesAndNewlines),
                              language: selectedLanguage)
        clone.model = selectedModel?.id
        busy = true
        status = "Creating \(clone.name)…"
        defer { busy = false }
        do {
            if usesReferenceFile {
                let folder = "clones/\(clone.id.uuidString)"
                let recording = try await Task.detached {
                    try VoiceGardenStorage.saveReferenceAudio(source, subdirectory: folder)
                }.value
                clone.referenceAudio = "\(folder)/\(recording.lastPathComponent)"
                clone.transcript = transcript
            } else {
                let consentURL = consentRecording
                var credentials = store.settings(setup)
                if let modelID = clone.model { credentials["modelId"] = modelID }
                if !project.isEmpty { credentials["projectId"] = project; clone.projectId = project }
                var request = VoiceCloning.Request(action: "enroll", engine: clone.engine, credentials: credentials)
                request.name = clone.name
                request.language = clone.language
                request.source = source.path
                request.consentFile = consentURL?.path
                request.consentMetadata = consentMetadata
                let input = request
                let outcome = try await Task.detached {
                    let sourceAccess = source.startAccessingSecurityScopedResource()
                    let consentAccess = consentURL?.startAccessingSecurityScopedResource() ?? false
                    defer {
                        if sourceAccess { source.stopAccessingSecurityScopedResource() }
                        if consentAccess { consentURL?.stopAccessingSecurityScopedResource() }
                    }
                    return try VoiceCloning.request(input, as: VoiceCloning.Outcome.self)
                }.value
                guard let outcome else { throw VoiceGardenError("The provider returned no voice or enrollment job.") }
                clone.handle = outcome.handle
                clone.jobId = outcome.jobId
            }
            VoiceGardenStorage.saveClone(clone)
            store.refreshClones()
            resetDraft()
            status = clone.jobId == nil ? "Saved \(clone.name). Select it in Playground." : "Enrollment submitted."
        } catch { status = error.localizedDescription }
    }

    private func poll(_ clone: SavedClone) async {
        guard let setup = store.engine(clone.engine), let job = clone.jobId else { return }
        var credentials = store.settings(setup)
        credentials["projectId"] = clone.projectId
        var request = VoiceCloning.Request(action: "poll", engine: clone.engine, credentials: credentials)
        request.jobId = job
        let input = request
        busy = true
        defer { busy = false }
        do {
            if let outcome = try await Task.detached(operation: {
                try VoiceCloning.request(input, as: VoiceCloning.Outcome.self)
            }).value {
                var updated = clone
                updated.handle = outcome.handle
                updated.jobId = outcome.jobId
                VoiceGardenStorage.saveClone(updated)
                store.refreshClones()
                status = updated.jobId == nil ? "Voice is ready in Playground." : "Enrollment is still pending."
            }
        } catch { status = error.localizedDescription }
    }

    private func remove(_ clone: SavedClone) async {
        busy = true
        defer { busy = false }
        do {
            if let handle = clone.handle, !["google", "qwen3-local"].contains(clone.engine),
               let setup = store.engine(clone.engine) {
                var credentials = store.settings(setup)
                credentials["projectId"] = clone.projectId
                var request = VoiceCloning.Request(action: "delete", engine: clone.engine, credentials: credentials)
                request.handle = handle
                let input = request
                let _: VoiceGardenRuntime.Empty? = try await Task.detached {
                    try VoiceCloning.request(input, as: VoiceGardenRuntime.Empty.self)
                }.value
            }
            let wasRegistered = clone.voice.map(store.isRegistered) ?? false
            VoiceGardenStorage.removeClone(clone)
            if wasRegistered { store.refreshSystemVoices() }
            else { store.refreshClones() }
            status = "Removed \(clone.name)."
        } catch { status = error.localizedDescription }
    }
}
