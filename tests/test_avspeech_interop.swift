import AVFoundation
import Foundation

final class SpeechDelegate: NSObject, AVSpeechSynthesizerDelegate {
    var finished = false
    var cancelled = false

    func speechSynthesizer(_ synthesizer: AVSpeechSynthesizer, didFinish utterance: AVSpeechUtterance) {
        finished = true
    }

    func speechSynthesizer(_ synthesizer: AVSpeechSynthesizer, didCancel utterance: AVSpeechUtterance) {
        cancelled = true
    }
}

let prefix = "org.voicegarden.mac.voice."
let requested = CommandLine.arguments.dropFirst().first
let available = AVSpeechSynthesisVoice.speechVoices().filter { $0.identifier.contains(prefix) }
guard let voice = available.first(where: { requested == nil || $0.identifier == requested }) else {
    print("No matching VoiceGarden voice is visible to AVSpeechSynthesizer.")
    exit(1)
}

print("Testing \(voice.name) [\(voice.identifier)]")
let synthesizer = AVSpeechSynthesizer()
let delegate = SpeechDelegate()
synthesizer.delegate = delegate
let utterance = AVSpeechUtterance(string: "VoiceGarden system speech verification.")
utterance.voice = voice
synthesizer.speak(utterance)

let deadline = Date().addingTimeInterval(20)
while !delegate.finished && !delegate.cancelled && Date() < deadline {
    RunLoop.current.run(until: Date().addingTimeInterval(0.1))
}
print(delegate.finished ? "VoiceGarden playback completed." : "VoiceGarden playback did not complete.")
exit(delegate.finished ? 0 : 1)
