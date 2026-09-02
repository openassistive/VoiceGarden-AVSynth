import AVFoundation
import CoreAudioKit
import VoiceGardenBridge
import VoiceGardenBridgeC

@objc(VoiceGardenAudioUnitFactory)
public class VoiceGardenAudioUnitFactory: NSObject, AUAudioUnitFactory {
    private var audioUnit: AUAudioUnit?

    public override init() {
        super.init()
    }

    public func beginRequest(with context: NSExtensionContext) {
    }

    @objc
    public func createAudioUnit(with componentDescription: AudioComponentDescription) throws -> AUAudioUnit {
        audioUnit = try VoiceGardenAudioUnit(componentDescription: componentDescription, options: [])
        return audioUnit!
    }
}

/// System-wide AVSpeechSynthesisProviderAudioUnit implementation for VoiceGarden-AVSynth.
public class VoiceGardenAudioUnit: AVSpeechSynthesisProviderAudioUnit {

    private var currentEngine: VoiceGardenEngine?
    private var isCancelled: Bool = false
    private let appGroupIdentifier = "group.org.voicegarden.mac"

    private var outputBus: AUAudioUnitBus
    private var _outputBusses: AUAudioUnitBusArray!
    private var format: AVAudioFormat
    private var currentPCMBuffer: AVAudioPCMBuffer?
    private var framePosition: AVAudioFramePosition = 0

    @objc
    public override init(componentDescription: AudioComponentDescription, options: AudioComponentInstantiationOptions = []) throws {
        let basicDescription = AudioStreamBasicDescription(
            mSampleRate: 22_050,
            mFormatID: kAudioFormatLinearPCM,
            mFormatFlags: kAudioFormatFlagsNativeFloatPacked | kAudioFormatFlagIsNonInterleaved,
            mBytesPerPacket: 4,
            mFramesPerPacket: 1,
            mBytesPerFrame: 4,
            mChannelsPerFrame: 1,
            mBitsPerChannel: 32,
            mReserved: 0
        )

        self.format = AVAudioFormat(cmAudioFormatDescription: try! CMAudioFormatDescription(audioStreamBasicDescription: basicDescription))
        self.outputBus = try AUAudioUnitBus(format: self.format)

        try super.init(componentDescription: componentDescription, options: options)

        self._outputBusses = AUAudioUnitBusArray(
            audioUnit: self,
            busType: AUAudioUnitBusType.output,
            busses: [self.outputBus]
        )
    }

    public override var outputBusses: AUAudioUnitBusArray {
        return _outputBusses
    }

    public override func allocateRenderResources() throws {
        try super.allocateRenderResources()
    }

    public override var internalRenderBlock: AUInternalRenderBlock {
        return { [weak self] actionFlags, timestamp, frameCount, outputBusNumber, outputAudioBufferList, _, _ in
            guard let self = self else { return noErr }

            let unsafeBuffer = UnsafeMutableAudioBufferListPointer(outputAudioBufferList)[0]
            let frames = unsafeBuffer.mData!.assumingMemoryBound(to: Float32.self)

            for frame in 0..<frameCount {
                frames[Int(frame)] = 0.0
            }

            guard let currentBuffer = self.currentPCMBuffer else {
                return noErr
            }

            let sourceBuffer = UnsafeMutableAudioBufferListPointer(currentBuffer.mutableAudioBufferList)[0]
            let sourceFrames = sourceBuffer.mData!.assumingMemoryBound(to: Float32.self)

            for frame in 0..<frameCount {
                if self.framePosition < currentBuffer.frameLength {
                    frames[Int(frame)] = sourceFrames[Int(self.framePosition)]
                    self.framePosition += 1
                } else {
                    actionFlags.pointee = .offlineUnitRenderAction_Complete
                    break
                }
            }
            return noErr
        }
    }

    /// Shared directory path for downloaded models and configuration.
    private var sharedModelsDirectory: URL {
        if let containerURL = FileManager.default.containerURL(forSecurityApplicationGroupIdentifier: appGroupIdentifier) {
            return containerURL.appendingPathComponent("models")
        }
        // Fallback for local testing / non-entitled builds
        return URL(fileURLWithPath: "/Users/Shared/VoiceGarden/models")
    }

    /// List of user-registered VoiceGarden voices visible to macOS accessibility.
    public override var speechVoices: [AVSpeechSynthesisProviderVoice] {
        get {
            var systemVoices: [AVSpeechSynthesisProviderVoice] = []
            let groupDefaults = UserDefaults(suiteName: appGroupIdentifier) ?? .standard
            let registeredIDs = (groupDefaults.array(forKey: "registered_system_voices") as? [String])
                ?? (UserDefaults.standard.array(forKey: "registered_system_voices") as? [String])
                ?? []

            let fm = FileManager.default
            let modelsDir = sharedModelsDirectory

            // 1. Installed Local ONNX Models
            if let files = try? fm.contentsOfDirectory(at: modelsDir, includingPropertiesForKeys: nil) {
                for file in files where file.pathExtension == "onnx" {
                    let voiceName = file.deletingPathExtension().lastPathComponent
                    let voiceID = "org.voicegarden.mac.voice.\(voiceName)"
                    let voice = AVSpeechSynthesisProviderVoice(
                        name: "VoiceGarden \(voiceName.capitalized)",
                        identifier: voiceID,
                        primaryLanguages: ["en-US"],
                        supportedLanguages: ["en-US"]
                    )
                    voice.version = "1.0.0"
                    voice.gender = .unspecified
                    voice.age = 30
                    voice.voiceSize = 50_000_000
                    systemVoices.append(voice)
                }
            }

            // 2. User-registered voices from App
            for voiceID in registeredIDs {
                let cleanID = voiceID.replacingOccurrences(of: "org.voicegarden.mac.voice.", with: "").replacingOccurrences(of: "org.voicegarden.voice.", with: "")
                let sysID = "org.voicegarden.mac.voice.\(cleanID)"
                if !systemVoices.contains(where: { $0.identifier == sysID }) {
                    let displayName = cleanID.replacingOccurrences(of: "cloud-", with: "").capitalized
                    let voice = AVSpeechSynthesisProviderVoice(
                        name: "VoiceGarden \(displayName)",
                        identifier: sysID,
                        primaryLanguages: ["en-US"],
                        supportedLanguages: ["en-US"]
                    )
                    voice.version = "1.0.0"
                    voice.gender = .unspecified
                    voice.age = 30
                    voice.voiceSize = 50_000_000
                    systemVoices.append(voice)
                }
            }

            if systemVoices.isEmpty {
                let defaultVoice = AVSpeechSynthesisProviderVoice(
                    name: "VoiceGarden Default Voice",
                    identifier: "org.voicegarden.mac.voice.default",
                    primaryLanguages: ["en-US"],
                    supportedLanguages: ["en-US"]
                )
                defaultVoice.version = "1.0.0"
                defaultVoice.gender = .unspecified
                defaultVoice.age = 30
                defaultVoice.voiceSize = 50_000_000
                systemVoices.append(defaultVoice)
            }

            return systemVoices
        }
        set {
            super.speechVoices = newValue
        }
    }

    /// Handle a synthesis request from AVSpeechSynthesizer / VoiceOver / macOS.
    public override func synthesizeSpeechRequest(_ request: AVSpeechSynthesisProviderRequest) {
        self.isCancelled = false

        let voiceID = request.voice.identifier
        let text = request.ssmlRepresentation
        let isSSML = true

        // Resolve ONNX model path
        let modelFileName = voiceID.replacingOccurrences(of: "org.voicegarden.mac.voice.", with: "").replacingOccurrences(of: "org.voicegarden.voice.", with: "")
        let modelPath = sharedModelsDirectory.appendingPathComponent("\(modelFileName).onnx").path

        guard let engine = VoiceGardenEngine(modelPath: modelPath) else {
            return
        }
        self.currentEngine = engine

        var sampleOffset: Int = 0

        _ = engine.synthesize(
            input: text,
            isSSML: isSSML,
            options: VoiceGardenSynthesisOptions(rate: 1.0, pitch: 1.0, volume: 1.0),
            audioHandler: { [weak self] pcmBuffer in
                guard let self = self, !self.isCancelled else { return }
                sampleOffset += pcmBuffer.count
            },
            markerHandler: { [weak self] marker in
                guard let self = self, !self.isCancelled else { return }

                let range = NSRange(location: Int(marker.char_offset), length: Int(marker.char_length))
                let sysMarker = AVSpeechSynthesisMarker(
                    markerType: .word,
                    forTextRange: range,
                    atByteSampleOffset: sampleOffset
                )

                self.speechSynthesisOutputMetadataBlock?([sysMarker], request)
            }
        )
    }

    /// Cancel active speech synthesis request immediately.
    public override func cancelSpeechRequest() {
        self.isCancelled = true
        self.currentEngine = nil
    }
}
