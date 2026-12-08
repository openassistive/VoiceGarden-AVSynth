import AVFoundation
import CoreAudioKit

public final class ProbeFactory: NSObject, AUAudioUnitFactory {
    public func beginRequest(with context: NSExtensionContext) {}
    public func createAudioUnit(with componentDescription: AudioComponentDescription) throws -> AUAudioUnit {
        probeLog("factory pid=\(getpid())")
        DispatchQueue.global().async { runProbe(from: "extension-factory") }
        return try ProbeUnit(componentDescription: componentDescription, options: [])
    }
}

final class ProbeUnit: AVSpeechSynthesisProviderAudioUnit {
    private let bus = try! AUAudioUnitBus(format: AVAudioFormat(standardFormatWithSampleRate: 22050, channels: 1)!)
    private var buses: AUAudioUnitBusArray!
    override init(componentDescription: AudioComponentDescription, options: AudioComponentInstantiationOptions) throws {
        try super.init(componentDescription: componentDescription, options: options)
        buses = AUAudioUnitBusArray(audioUnit: self, busType: .output, busses: [bus])
    }
    override var outputBusses: AUAudioUnitBusArray { buses }
    override var speechVoices: [AVSpeechSynthesisProviderVoice] {
        get {
            probeLog("enumeration pid=\(getpid())")
            return [AVSpeechSynthesisProviderVoice(name: "VoiceGarden Network Spike", identifier: probeVoiceID,
                                                   primaryLanguages: ["en-US"], supportedLanguages: ["en-US"])]
        }
        set {}
    }
    override func synthesizeSpeechRequest(_ request: AVSpeechSynthesisProviderRequest) {
        probeLog("synthesize pid=\(getpid())")
        runProbe(from: "extension-synthesis")
        speechSynthesisOutputMetadataBlock?([], request)
    }
    override var internalRenderBlock: AUInternalRenderBlock {
        { flags, _, count, _, buffers, _, _ in
            if let data = buffers.pointee.mBuffers.mData { memset(data, 0, Int(count) * 4) }
            flags.pointee.insert(.offlineUnitRenderAction_Complete)
            return noErr
        }
    }
}
