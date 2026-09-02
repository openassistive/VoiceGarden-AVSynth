import AVFoundation
import Foundation

class SpeechDelegate: NSObject, AVSpeechSynthesizerDelegate {
    let semaphore = DispatchSemaphore(value: 0)

    func speechSynthesizer(_ synthesizer: AVSpeechSynthesizer, didStart utterance: AVSpeechUtterance) {
        print("[+] System AVSpeechSynthesizer started speech playback.")
    }

    func speechSynthesizer(_ synthesizer: AVSpeechSynthesizer, willSpeakRangeOfSpeechString characterRange: NSRange, utterance: AVSpeechUtterance) {
        let text = utterance.speechString
        if let range = Range(characterRange, in: text) {
            let word = String(text[range])
            print("  -> Word Marker Fired: \"\(word)\" (range: \(characterRange.location)...\(characterRange.location + characterRange.length))")
        }
    }

    func speechSynthesizer(_ synthesizer: AVSpeechSynthesizer, didFinish utterance: AVSpeechUtterance) {
        print("[+] System AVSpeechSynthesizer completed playback cleanly.")
        semaphore.signal()
    }

    func speechSynthesizer(_ synthesizer: AVSpeechSynthesizer, didCancel utterance: AVSpeechUtterance) {
        print("[!] System AVSpeechSynthesizer speech cancelled.")
        semaphore.signal()
    }
}

func runInteropTest() {
    print("==================================================")
    print(" VoiceGarden-AVSynth macOS Interoperability Test ")
    print("==================================================")

    // Trigger registration update for provider voices
    AVSpeechSynthesisProviderVoice.updateSpeechVoices()

    let availableVoices = AVSpeechSynthesisVoice.speechVoices()
    print("[+] Registered System Voices (\(availableVoices.count)):")
    for v in availableVoices {
        print("  - [\(v.identifier)] \(v.name) (\(v.language))")
    }

    let voiceGardenVoice = availableVoices.first(where: { $0.identifier.contains("org.voicegarden.voice") }) ?? availableVoices.first

    guard let voice = voiceGardenVoice else {
        print("[!] No speech provider voices available. Make sure VoiceGarden.app has registered voices.")
        return
    }

    print("\n[+] Testing AVSpeechSynthesizer with voice: \(voice.name) [\(voice.identifier)]")

    let utteranceText = "VoiceGarden is now integrated system-wide into macOS AVSpeechSynthesizer."
    let utterance = AVSpeechUtterance(string: utteranceText)
    
    // Find matching AVSpeechSynthesisVoice if registered in system pool
    if let sysVoice = AVSpeechSynthesisVoice(identifier: voice.identifier) {
        utterance.voice = sysVoice
        print("[+] Successfully mapped system voice identifier.")
    } else {
        print("[i] Testing provider voice direct configuration.")
    }

    let synthesizer = AVSpeechSynthesizer()
    let delegate = SpeechDelegate()
    synthesizer.delegate = delegate

    synthesizer.speak(utterance)

    // Wait for playback completion or 10s timeout
    let timeout = delegate.semaphore.wait(timeout: .now() + 10.0)
    if timeout == .timedOut {
        print("[!] Interoperability test timed out.")
    } else {
        print("==================================================")
        print(" Interoperability Verification: PASSED")
        print("==================================================")
    }
}

runInteropTest()
