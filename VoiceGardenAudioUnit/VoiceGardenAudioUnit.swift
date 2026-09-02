import AVFoundation
import CoreAudioKit
import VoiceGardenBridge
import VoiceGardenBridgeC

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
    private var _inputBusses: AUAudioUnitBusArray!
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
        self._inputBusses = AUAudioUnitBusArray(
            audioUnit: self,
            busType: AUAudioUnitBusType.input,
            busses: []
        )
    }

    public override var channelCapabilities: [NSNumber]? {
        return [NSNumber(value: 0), NSNumber(value: 1)]
    }

    public override var outputBusses: AUAudioUnitBusArray {
        return _outputBusses
    }

    public override var inputBusses: AUAudioUnitBusArray {
        return _inputBusses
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
        let appSupportModels = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first!
            .appendingPathComponent("VoiceGarden/models")
        if FileManager.default.fileExists(atPath: appSupportModels.path) {
            return appSupportModels
        }
        let sharedURL = URL(fileURLWithPath: "/Users/Shared/VoiceGarden/models")
        if FileManager.default.fileExists(atPath: sharedURL.path) {
            return sharedURL
        }
        if let containerURL = FileManager.default.containerURL(forSecurityApplicationGroupIdentifier: appGroupIdentifier) {
            return containerURL.appendingPathComponent("models")
        }
        return appSupportModels
    }

    private let groupDefaults = UserDefaults(suiteName: "group.org.voicegarden.mac")

    /// Reads BCP-47 language tag from model's .onnx.json sidecar file or falls back to BCP-47 alias resolution
    private func extractLanguageTag(from id: String) -> String {
        let cleanID = id.replacingOccurrences(of: "org.voicegarden.mac.voice.", with: "")
                        .replacingOccurrences(of: "org.voicegarden.voice.", with: "")
                        .replacingOccurrences(of: "cloud-", with: "")

        let fm = FileManager.default
        let appSupportModels = fm.urls(for: .applicationSupportDirectory, in: .userDomainMask).first!
            .appendingPathComponent("VoiceGarden/models").path

        for baseDir in ["/tmp/VoiceGarden/models", appSupportModels, "/Users/Shared/VoiceGarden/models"] {
            let jsonPath = "\(baseDir)/\(cleanID).onnx.json"
            if fm.fileExists(atPath: jsonPath),
               let jsonData = try? Data(contentsOf: URL(fileURLWithPath: jsonPath)),
               let jsonDict = try? JSONSerialization.jsonObject(with: jsonData) as? [String: Any] {
                // 1. Read language.code from .onnx.json sidecar
                if let langObj = jsonDict["language"] as? [String: Any],
                   let code = langObj["code"] as? String, !code.isEmpty {
                    let formatted = code.replacingOccurrences(of: "_", with: "-")
                    let parts = formatted.components(separatedBy: "-")
                    if parts.count >= 2 {
                        return "\(parts[0].lowercased())-\(parts[1].uppercased())"
                    }
                    return formatted
                }
                // 2. Read espeak.voice from .onnx.json sidecar
                if let espeakObj = jsonDict["espeak"] as? [String: Any],
                   let voice = espeakObj["voice"] as? String, !voice.isEmpty {
                    let formatted = voice.replacingOccurrences(of: "_", with: "-")
                    let parts = formatted.components(separatedBy: "-")
                    if parts.count >= 2 {
                        return "\(parts[0].lowercased())-\(parts[1].uppercased())"
                    }
                    return formatted
                }
            }
        }

        // Fallback string parsing for cloud voices or missing sidecars
        let components = cleanID.components(separatedBy: "-")
        if components.count >= 2 {
            let candidate = (components[0] + "-" + components[1]).replacingOccurrences(of: "_", with: "-")
            let parts = candidate.components(separatedBy: "-")
            if parts.count >= 2 && parts[0].count == 2 && parts[1].count == 2 {
                return "\(parts[0].lowercased())-\(parts[1].uppercased())"
            }
        }
        if components.count >= 1 {
            let first = components[0].replacingOccurrences(of: "_", with: "-")
            if first.count == 2 {
                return "\(first.lowercased())-\(first.uppercased())"
            }
        }
        return "en-US"
    }

    /// List of user-registered VoiceGarden voices visible to macOS accessibility.
    public override var speechVoices: [AVSpeechSynthesisProviderVoice] {
        get {
            var rawVoices: [String] = []

            // 1. Read AppGroup Defaults
            if let groupVoices = groupDefaults?.value(forKey: "voices") as? [String] {
                rawVoices.append(contentsOf: groupVoices)
            }
            if let groupSysVoices = groupDefaults?.value(forKey: "registered_system_voices") as? [String] {
                rawVoices.append(contentsOf: groupSysVoices)
            }

            // 2. Read /tmp/VoiceGarden/registered_voices.plist (World-readable)
            if let plistArray = NSArray(contentsOfFile: "/tmp/VoiceGarden/registered_voices.plist") as? [String] {
                rawVoices.append(contentsOf: plistArray)
            }

            // 3. Read Application Support Plist File
            let appSupportPlist = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first!
                .appendingPathComponent("VoiceGarden/registered_voices.plist").path
            if let plistArray = NSArray(contentsOfFile: appSupportPlist) as? [String] {
                rawVoices.append(contentsOf: plistArray)
            }

            // 4. Read Shared Plist File (/Users/Shared/VoiceGarden/registered_voices.plist)
            if let plistArray = NSArray(contentsOfFile: "/Users/Shared/VoiceGarden/registered_voices.plist") as? [String] {
                rawVoices.append(contentsOf: plistArray)
            }

            // 5. Scan models directories (/tmp/VoiceGarden/models, Application Support, /Users/Shared/VoiceGarden/models)
            let fm = FileManager.default
            let appSupportModels = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first!
                .appendingPathComponent("VoiceGarden/models").path
            for dir in ["/tmp/VoiceGarden/models", appSupportModels, "/Users/Shared/VoiceGarden/models"] {
                if let files = try? fm.contentsOfDirectory(atPath: dir) {
                    for file in files where file.hasSuffix(".onnx") {
                        let voiceName = (file as NSString).deletingPathExtension
                        rawVoices.append(voiceName)
                    }
                }
            }

            // Deduplicate voices
            var uniqueIDs: [String] = []
            for v in rawVoices {
                let cleanID = v.replacingOccurrences(of: "org.voicegarden.mac.voice.", with: "").replacingOccurrences(of: "org.voicegarden.voice.", with: "")
                if !uniqueIDs.contains(cleanID) && !cleanID.isEmpty {
                    uniqueIDs.append(cleanID)
                }
            }

            if uniqueIDs.isEmpty {
                NSLog("[VoiceGardenAudioUnit] speechVoices called: No registered voices found. Returning empty array.")
                return []
            }

            NSLog("[VoiceGardenAudioUnit] speechVoices called by system speech daemon. Returning %ld voices: %@", uniqueIDs.count, uniqueIDs)

            return uniqueIDs.compactMap { cleanID in
                guard !cleanID.isEmpty else { return nil }
                let langTag = self.extractLanguageTag(from: cleanID)
                
                let nameParts = cleanID.components(separatedBy: "-")
                let friendlyName: String
                if nameParts.count >= 3 {
                    friendlyName = "\(nameParts[1].capitalized) (\(nameParts[2]))"
                } else if nameParts.count >= 2 {
                    friendlyName = nameParts[1].capitalized
                } else {
                    friendlyName = cleanID.capitalized
                }

                return AVSpeechSynthesisProviderVoice(
                    name: "VoiceGarden \(friendlyName)",
                    identifier: "org.voicegarden.mac.voice.\(cleanID)",
                    primaryLanguages: [langTag],
                    supportedLanguages: [langTag]
                )
            }
        }
        set { }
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
