import AppKit
import AVFoundation

let app = NSApplication.shared
app.setActivationPolicy(.prohibited)
let synthesizer = AVSpeechSynthesizer()
var retainedAudioUnit: AVAudioUnit?

DispatchQueue.global().async { runProbe(from: "host") }

if !CommandLine.arguments.contains("--speech") {
    func fourCC(_ value: String) -> UInt32 {
        value.utf8.reduce(0) { $0 << 8 | UInt32($1) }
    }
    let description = AudioComponentDescription(componentType: fourCC("ausp"), componentSubType: fourCC("vgnt"),
        componentManufacturer: fourCC("Vgdn"), componentFlags: 0, componentFlagsMask: 0)
    AVAudioUnit.instantiate(with: description, options: .loadOutOfProcess) { unit, error in
        DispatchQueue.main.async {
            retainedAudioUnit = unit
            probeLog("out-of-process AU instantiate result: \(String(describing: unit)), error: \(String(describing: error))")
        }
    }
} else {
    DispatchQueue.global().async {
        AVSpeechSynthesisProviderVoice.updateSpeechVoices()
        let fullID = "org.voicegarden.networkspike.Provider.\(probeVoiceID)"
        for _ in 0..<10 {
            if let voice = AVSpeechSynthesisVoice(identifier: fullID)
                ?? AVSpeechSynthesisVoice.speechVoices().first(where: { $0.identifier.hasSuffix(probeVoiceID) }) {
                DispatchQueue.main.async {
                    probeLog("AVSpeechSynthesizer selected \(voice.identifier) pid=\(getpid())")
                    let utterance = AVSpeechUtterance(string: "VoiceGarden test")
                    utterance.voice = voice
                    synthesizer.write(utterance) { buffer in
                        if let pcm = buffer as? AVAudioPCMBuffer { probeLog("host received \(pcm.frameLength) frames") }
                    }
                }
                return
            }
            Thread.sleep(forTimeInterval: 1)
        }
        probeLog("probe voice was not discovered")
    }
}

DispatchQueue.main.asyncAfter(deadline: .now() + 25) { app.terminate(nil) }
app.run()
