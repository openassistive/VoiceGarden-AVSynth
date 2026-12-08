import AVFoundation
import CoreAudioKit
import VoiceGardenBridge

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

/// Renders offline VoiceGarden voices for AVSpeechSynthesizer and accessibility clients.
public final class VoiceGardenAudioUnit: AVSpeechSynthesisProviderAudioUnit {
    private let outputBus: AUAudioUnitBus
    private var buses: AUAudioUnitBusArray!
    private var emptyBuses: AUAudioUnitBusArray!
    private let stateLock = NSLock()
    private var requestID = UUID()
    private var engine: VoiceGardenEngine?
    private var buffer: AVAudioPCMBuffer?
    private var frame = 0
    private var synthesizing = false
    private var renderScratch: AVAudioPCMBuffer?

    @objc
    public override init(componentDescription: AudioComponentDescription,
                         options: AudioComponentInstantiationOptions = []) throws {
        let format = AVAudioFormat(standardFormatWithSampleRate: 22_050, channels: 1)!
        outputBus = try AUAudioUnitBus(format: format)
        try super.init(componentDescription: componentDescription, options: options)
        buses = AUAudioUnitBusArray(audioUnit: self, busType: .output, busses: [outputBus])
        emptyBuses = AUAudioUnitBusArray(audioUnit: self, busType: .input, busses: [])
    }

    public override var channelCapabilities: [NSNumber]? { [0, 1] }
    public override var outputBusses: AUAudioUnitBusArray { buses }
    public override var inputBusses: AUAudioUnitBusArray { emptyBuses }

    public override func allocateRenderResources() throws {
        guard outputBus.format.channelCount == 1,
              outputBus.format.commonFormat == .pcmFormatFloat32,
              let scratch = AVAudioPCMBuffer(pcmFormat: outputBus.format, frameCapacity: maximumFramesToRender) else {
            throw NSError(domain: NSOSStatusErrorDomain, code: Int(kAudioUnitErr_FormatNotSupported))
        }
        renderScratch = scratch
        try super.allocateRenderResources()
    }

    public override func deallocateRenderResources() {
        super.deallocateRenderResources()
        renderScratch = nil
    }

    public override var internalRenderBlock: AUInternalRenderBlock {
        { [weak self] flags, _, frameCount, _, output, _, _ in
            guard let self else { return kAudioUnitErr_Uninitialized }
            let output = UnsafeMutableAudioBufferListPointer(output)
            guard output.count == 1 else { return kAudioUnitErr_FormatNotSupported }
            if output[0].mData == nil {
                guard let scratch = self.renderScratch, frameCount <= scratch.frameCapacity,
                      let channel = scratch.floatChannelData?[0] else { return kAudioUnitErr_TooManyFramesToProcess }
                output[0].mData = UnsafeMutableRawPointer(channel)
            }
            let byteCount = Int(frameCount) * MemoryLayout<Float>.size
            output[0].mDataByteSize = UInt32(byteCount)
            guard let destination = output[0].mData else { return kAudio_ParamError }
            memset(destination, 0, byteCount)

            // The render thread never waits for synthesis or cancellation.
            guard self.stateLock.try() else { return noErr }
            defer { self.stateLock.unlock() }
            if let buffer = self.buffer, let source = buffer.floatChannelData?[0] {
                let count = min(Int(frameCount), Int(buffer.frameLength) - self.frame)
                destination.assumingMemoryBound(to: Float.self).update(from: source + self.frame, count: count)
                self.frame += count
                if self.frame == buffer.frameLength { flags.pointee.insert(.offlineUnitRenderAction_Complete) }
            } else if !self.synthesizing {
                flags.pointee.insert(.offlineUnitRenderAction_Complete)
            }
            return noErr
        }
    }

    public override var speechVoices: [AVSpeechSynthesisProviderVoice] {
        get {
            // XPC enumeration reads only stored registration metadata and switches.
            let enabled = VoiceGardenStorage.enabledEngines
            return VoiceGardenStorage.registrations.compactMap { registration in
                let voice = registration.voice
                guard voice.canRegister, enabled.contains(voice.engine) else { return nil }
                return AVSpeechSynthesisProviderVoice(name: "VoiceGarden \(voice.name)",
                    identifier: VoiceGardenStorage.voicePrefix + registration.id,
                    primaryLanguages: Array(voice.languageTags.prefix(1)), supportedLanguages: voice.languageTags)
            }
        }
        set {}
    }

    public override func synthesizeSpeechRequest(_ request: AVSpeechSynthesisProviderRequest) {
        let id = UUID()
        let previous = stateLock.withLock {
            let previous = engine
            requestID = id
            engine = nil
            buffer = nil
            frame = 0
            synthesizing = true
            return previous
        }
        previous?.stop()

        let identifier = request.voice.identifier
        let registration = VoiceGardenStorage.registrations.first {
            let raw = VoiceGardenStorage.voicePrefix + $0.id
            return identifier == raw || identifier == "org.voicegarden.mac.AudioUnit." + raw
        }
        guard let voice = registration?.voice, voice.canRegister,
              VoiceGardenStorage.enabledEngines.contains(voice.engine) else {
            finish(id: id, request: request, buffer: nil, markers: [])
            return
        }

        do {
            let settings = try VoiceGardenStorage.synthesisSettings(for: voice)
            let engine = try VoiceGardenEngine(engine: voice.engine, settings: settings)
            let active = stateLock.withLock {
                guard requestID == id else { return false }
                self.engine = engine
                return true
            }
            guard active else { return }
            let rate = outputBus.format.sampleRate
            let audio = try engine.synthesize(request.ssmlRepresentation, voice: voice.voice)
            let buffer = try audio.pcmBuffer(sampleRate: rate)
            let markers = audio.markers.map {
                AVSpeechSynthesisMarker(wordRange: $0.range,
                    atByteSampleOffset: Int($0.start * rate) * MemoryLayout<Float>.size)
            }
            finish(id: id, request: request, buffer: buffer, markers: markers)
        } catch {
            NSLog("[VoiceGardenAudioUnit] Synthesis failed for %@: %@", identifier, error.localizedDescription)
            finish(id: id, request: request, buffer: nil, markers: [])
        }
    }

    private func finish(id: UUID, request: AVSpeechSynthesisProviderRequest, buffer: AVAudioPCMBuffer?,
                        markers: [AVSpeechSynthesisMarker]) {
        let active = stateLock.withLock {
            guard requestID == id else { return false }
            self.buffer = buffer
            engine = nil
            synthesizing = false
            return true
        }
        if active { speechSynthesisOutputMetadataBlock?(markers, request) }
    }

    public override func cancelSpeechRequest() {
        let active = stateLock.withLock {
            let active = engine
            requestID = UUID()
            engine = nil
            buffer = nil
            frame = 0
            synthesizing = false
            return active
        }
        active?.stop()
    }
}
