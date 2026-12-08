import AVFoundation
import Foundation

let arguments = Array(CommandLine.arguments.dropFirst())
let builtin = arguments.contains("--built-in")
let listOnly = arguments.contains("--enumeration-only")
let identifiers = arguments.filter { !$0.hasPrefix("--") }
let validOptions = arguments.allSatisfy {
    !$0.hasPrefix("--") || $0 == "--built-in" || $0 == "--enumeration-only"
}
guard validOptions, identifiers.count <= 1, !builtin || identifiers.isEmpty else {
    fputs("Usage: test_avspeech_interop [--built-in | identifier] [--enumeration-only]\n", stderr)
    exit(64)
}

DispatchQueue.global().asyncAfter(deadline: .now() + 40) {
    fputs("Timed out waiting for macOS speech. Check axassetsd and its crash reports.\n", stderr)
    exit(124)
}

let available = AVSpeechSynthesisVoice.speechVoices()
let baseline = available.filter {
    $0.identifier.hasPrefix("com.apple.") && !$0.voiceTraits.contains(.isPersonalVoice)
}
print("Built-in voices visible: \(baseline.count)")
guard !baseline.isEmpty else {
    fputs("macOS returned no built-in voices.\n", stderr)
    exit(1)
}

let selected: AVSpeechSynthesisVoice?
if builtin {
    selected = baseline.first { $0.name == "Samantha" } ?? baseline.first
} else if let requested = identifiers.first {
    selected = available.first { $0.identifier == requested || $0.identifier.hasSuffix("." + requested) }
} else {
    selected = available.first { $0.identifier.contains("org.voicegarden.mac.voice.") }
}
guard let voice = selected else {
    fputs("The requested provider voice is missing from the macOS voice list.\n", stderr)
    exit(1)
}

print("Found \(voice.name) [\(voice.identifier)]")
if listOnly { exit(0) }

final class RenderResult: @unchecked Sendable {
    private let lock = NSLock()
    private var completed = false
    private var hasAudio = false

    func accept(_ buffer: AVAudioPCMBuffer) {
        lock.withLock {
            if buffer.frameLength == 0 {
                completed = true
            } else if !hasAudio {
                hasAudio = UnsafeMutableAudioBufferListPointer(buffer.mutableAudioBufferList).contains { audio in
                    UnsafeRawBufferPointer(start: audio.mData, count: Int(audio.mDataByteSize)).contains { $0 != 0 }
                }
            }
        }
    }

    var isComplete: Bool { lock.withLock { completed } }
    var renderedAudio: Bool { lock.withLock { hasAudio } }
}

let synthesizer = AVSpeechSynthesizer()
let result = RenderResult()
let utterance = AVSpeechUtterance(string: "This is a system speech test.")
utterance.voice = voice
synthesizer.write(utterance) { buffer in
    if let pcm = buffer as? AVAudioPCMBuffer { result.accept(pcm) }
}
while !result.renderedAudio && !result.isComplete {
    RunLoop.current.run(until: Date().addingTimeInterval(0.1))
}
guard result.renderedAudio else {
    fputs("The system voice produced no audible samples.\n", stderr)
    exit(1)
}
print("System speech rendered audio.")
