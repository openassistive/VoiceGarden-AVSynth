import AVFAudio
import Foundation
@preconcurrency import Speech
import VoiceGardenBridge

enum ReferenceTranscriber {
    static var languageTags: [String] {
        SFSpeechRecognizer.supportedLocales().map { $0.identifier(.bcp47) }.sorted()
    }

    static func transcribe(_ source: URL, language: String) async throws -> String {
        let scoped = source.startAccessingSecurityScopedResource()
        defer { if scoped { source.stopAccessingSecurityScopedResource() } }
        let locale = Locale(identifier: language)
        let text: String
        if #available(macOS 26.0, *), SpeechTranscriber.isAvailable,
           let equivalent = await SpeechTranscriber.supportedLocale(equivalentTo: locale) {
            text = try await analyze(source, locale: equivalent)
        } else {
            text = try await recognize(source, locale: locale)
        }
        let cleaned = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !cleaned.isEmpty else { throw VoiceGardenError("No speech was recognized in this clip.") }
        return cleaned
    }

    @available(macOS 26.0, *)
    private static func analyze(_ source: URL, locale: Locale) async throws -> String {
        let transcriber = SpeechTranscriber(locale: locale, preset: .transcription)
        if let assets = try await AssetInventory.assetInstallationRequest(supporting: [transcriber]) {
            try await assets.downloadAndInstall()
        }
        try Task.checkCancellation()
        let analyzer = SpeechAnalyzer(modules: [transcriber])
        let audio = try AVAudioFile(forReading: source)
        return try await withTaskCancellationHandler {
            async let transcript: String = collect(transcriber)
            do {
                try await analyzer.start(inputAudioFile: audio, finishAfterFile: true)
                return try await transcript
            } catch {
                await analyzer.cancelAndFinishNow()
                throw error
            }
        } onCancel: {
            Task { await analyzer.cancelAndFinishNow() }
        }
    }

    @available(macOS 26.0, *)
    private static func collect(_ transcriber: SpeechTranscriber) async throws -> String {
        var segments: [String] = []
        for try await result in transcriber.results where result.isFinal {
            segments.append(String(result.text.characters).trimmingCharacters(in: .whitespacesAndNewlines))
        }
        return segments.joined(separator: " ")
    }

    private static func recognize(_ source: URL, locale: Locale) async throws -> String {
        let candidates = [locale] + SFSpeechRecognizer.supportedLocales().filter {
            $0.language.languageCode == locale.language.languageCode
        }.sorted { $0.identifier < $1.identifier }
        guard let recognizer = candidates.lazy.compactMap({ SFSpeechRecognizer(locale: $0) })
            .first(where: { $0.supportsOnDeviceRecognition && $0.isAvailable }) else {
            throw VoiceGardenError("On-device transcription is unavailable for this language. Enter the transcript manually.")
        }
        guard Bundle.main.object(forInfoDictionaryKey: "NSSpeechRecognitionUsageDescription") != nil else {
            throw VoiceGardenError("Speech recognition requires the VoiceGarden app bundle.")
        }
        let status = await withCheckedContinuation { continuation in
            SFSpeechRecognizer.requestAuthorization { continuation.resume(returning: $0) }
        }
        try Task.checkCancellation()
        guard status == .authorized else {
            throw VoiceGardenError("Allow Speech Recognition in System Settings, or enter the transcript manually.")
        }

        let request = SFSpeechURLRecognitionRequest(url: source)
        request.requiresOnDeviceRecognition = true
        request.shouldReportPartialResults = false
        let results = AsyncThrowingStream<String, Error> { continuation in
            let task = recognizer.recognitionTask(with: request) { result, error in
                if let result, result.isFinal {
                    continuation.yield(result.bestTranscription.formattedString)
                    continuation.finish()
                } else if let error {
                    continuation.finish(throwing: error)
                }
            }
            continuation.onTermination = { _ in task.cancel() }
        }
        for try await result in results { return result }
        throw CancellationError()
    }
}
