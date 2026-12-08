import AVFoundation
import SwiftUI

@MainActor
final class CloneRecording: ObservableObject {
    enum Input { case reference, consent }

    @Published private(set) var requestingPermission = false
    @Published private(set) var active: Input?
    @Published private(set) var error: String?

    private var attempt = UUID()
    private var recorder: AVAudioRecorder?
    private var player: AVAudioPlayer?
    private let directory = FileManager.default.temporaryDirectory
        .appending(path: UUID().uuidString, directoryHint: .isDirectory)
    private var retained: [Input: URL] = [:]

    deinit { try? FileManager.default.removeItem(at: directory) }

    func start(_ input: Input) async {
        guard active == nil, !requestingPermission else { return }
        player?.stop()
        error = nil
        guard Bundle.main.object(forInfoDictionaryKey: "NSMicrophoneUsageDescription") != nil else {
            error = "Microphone recording requires the VoiceGarden app bundle."
            return
        }
        let id = UUID()
        attempt = id
        requestingPermission = true
        let allowed = await AVCaptureDevice.requestAccess(for: .audio)
        guard id == attempt else { return }
        requestingPermission = false
        guard allowed else {
            error = "Allow VoiceGarden to use the microphone in System Settings → Privacy & Security → Microphone."
            return
        }

        let target = directory.appending(path: input == .consent
            ? "Consent-\(UUID().uuidString).wav" : "Reference-\(UUID().uuidString).wav")
        do {
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
            let settings: [String: Any] = [
                AVFormatIDKey: kAudioFormatLinearPCM,
                AVSampleRateKey: 24_000,
                AVNumberOfChannelsKey: 1,
                AVLinearPCMBitDepthKey: 16,
                AVLinearPCMIsFloatKey: false,
                AVLinearPCMIsBigEndianKey: false
            ]
            let recorder = try AVAudioRecorder(url: target, settings: settings)
            guard recorder.record() else {
                error = "The microphone could not start recording."
                try? FileManager.default.removeItem(at: target)
                return
            }
            self.recorder = recorder
            active = input
        } catch {
            try? FileManager.default.removeItem(at: target)
            self.error = error.localizedDescription
        }
    }

    func stop() -> URL? {
        guard let recorder, let input = active else { return nil }
        let target = recorder.url
        recorder.stop()
        self.recorder = nil
        active = nil
        do {
            let file = try AVAudioFile(forReading: target)
            guard file.length > 0 else {
                error = "The microphone captured no audio. Try recording again."
                try? FileManager.default.removeItem(at: target)
                return nil
            }
            discard(input)
            retained[input] = target
            return target
        } catch {
            self.error = error.localizedDescription
            try? FileManager.default.removeItem(at: target)
            return nil
        }
    }

    func cancel() {
        attempt = UUID()
        requestingPermission = false
        if let recorder {
            recorder.stop()
            try? FileManager.default.removeItem(at: recorder.url)
        }
        recorder = nil
        active = nil
        player?.stop()
    }

    func discard(_ input: Input) {
        player?.stop()
        if let url = retained.removeValue(forKey: input) { try? FileManager.default.removeItem(at: url) }
    }

    func preview(_ input: Input) {
        guard let url = retained[input], active == nil else { return }
        player?.stop()
        do {
            let player = try AVAudioPlayer(contentsOf: url)
            self.player = player
            if !player.play() { error = "The recording could not be played." }
        } catch { self.error = error.localizedDescription }
    }

    func recorded(_ input: Input) -> Bool { retained[input] != nil }
}
