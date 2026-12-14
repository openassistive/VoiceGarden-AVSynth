import AVFoundation
import CoreAudioKit
import VoiceGardenBridge

public class VoiceGardenAudioUnitFactory: NSObject, AUAudioUnitFactory {
    public override init() {
        super.init()
    }

    public func beginRequest(with context: NSExtensionContext) {
    }

    @objc
    public func createAudioUnit(with componentDescription: AudioComponentDescription) throws -> AUAudioUnit {
        try VoiceGardenAudioUnit(componentDescription: componentDescription, options: [])
    }
}

/// Renders offline VoiceGarden voices for AVSpeechSynthesizer and accessibility clients.
public final class VoiceGardenAudioUnit: AVSpeechSynthesisProviderAudioUnit {
    private let outputBus: AUAudioUnitBus
    private var buses: AUAudioUnitBusArray!
    private var emptyBuses: AUAudioUnitBusArray!
    private let stateLock = NSLock()
    private let synthesisQueue = DispatchQueue(label: "org.voicegarden.provider-synthesis", qos: .userInitiated)
    private var requestID = UUID()
    private var engine: VoiceGardenEngine?
    private var buffer: AVAudioPCMBuffer?
    private var frame = 0
    private var synthesizing = false
    private var renderScratch: AVAudioPCMBuffer?

    private struct CachedOmniVoice {
        let voiceID: String
        let settings: [String: String]
        let engine: VoiceGardenEngine
    }

    private let cacheLock = NSLock()
    private var idleOmniVoice: CachedOmniVoice?

    private func takeCachedEngine(for voice: Voice, settings: [String: String]) -> VoiceGardenEngine? {
        let cached = cacheLock.withLock {
            let cached = idleOmniVoice
            idleOmniVoice = nil
            return cached
        }
        guard voice.engine == "omnivoice-local", let cached,
              cached.voiceID == voice.id, cached.settings == settings else { return nil }
        return cached.engine
    }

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
            } else if self.synthesizing {
                output[0].mDataByteSize = 0
                flags.pointee.insert(.unitRenderAction_OutputIsSilence)
            } else {
                flags.pointee.insert(.offlineUnitRenderAction_Complete)
            }
            return noErr
        }
    }

    public override var speechVoices: [AVSpeechSynthesisProviderVoice] {
        get {
            // XPC enumeration reads only stored registration metadata and switches.
            let enabled = VoiceGardenStorage.enabledEngines
            return VoiceGardenStorage.registrations.flatMap { registration -> [AVSpeechSynthesisProviderVoice] in
                let voice = registration.voice
                guard voice.canRegister, enabled.contains(voice.engine) else { return [] }
                let languages = voice.languageTags
                let primary = AVSpeechSynthesisProviderVoice(name: registration.systemName,
                    identifier: registration.systemIdentifier,
                    primaryLanguages: Array(languages.prefix(1)), supportedLanguages: languages)
                guard let alias = registration.englishUSAliasIdentifier else { return [primary] }
                let compatibility = AVSpeechSynthesisProviderVoice(name: registration.systemName + " (en-US compatibility)",
                    identifier: alias, primaryLanguages: ["en-US"], supportedLanguages: ["en-US"])
                return [primary, compatibility]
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
        let registration = VoiceGardenStorage.registrations.first { $0.matchesSystemIdentifier(identifier) }
        guard let voice = registration?.voice, voice.canRegister,
              VoiceGardenStorage.enabledEngines.contains(voice.engine) else {
            finish(id: id, request: request, buffer: nil, markers: [])
            return
        }

        if voice.engine == "omnivoice-local" {
            // A long synthesis must not hold the host's synchronous XPC request open.
            synthesisQueue.async { [weak self] in
                self?.synthesize(request, id: id, voice: voice)
            }
        } else {
            synthesize(request, id: id, voice: voice)
        }
    }

    private func synthesize(_ request: AVSpeechSynthesisProviderRequest, id: UUID, voice: Voice) {
        guard stateLock.withLock({ requestID == id }) else { return }
        do {
            let plan = try ProviderSpeechRun.parse(request.ssmlRepresentation)
            let settings = try VoiceGardenStorage.synthesisSettings(for: voice)
            let engine = try takeCachedEngine(for: voice, settings: settings)
                ?? VoiceGardenEngine(engine: voice.engine, settings: settings)
            let active = stateLock.withLock {
                guard requestID == id else { return false }
                self.engine = engine
                return true
            }
            guard active else { return }
            let result = try render(plan, with: engine, voice: voice.voice) {
                self.stateLock.withLock { self.requestID == id }
            }
            let cached = voice.engine == "omnivoice-local" && result != nil
                ? CachedOmniVoice(voiceID: voice.id, settings: settings, engine: engine) : nil
            finish(id: id, request: request, buffer: result?.0, markers: result?.1 ?? [], cached: cached)
        } catch {
            NSLog("[VoiceGardenAudioUnit] Synthesis failed for %@: %@", request.voice.identifier, error.localizedDescription)
            finish(id: id, request: request, buffer: nil, markers: [])
        }
    }

    private func render(_ plan: [ProviderSpeechRun], with engine: VoiceGardenEngine, voice: String,
                        isCurrent: () -> Bool) throws -> (AVAudioPCMBuffer, [AVSpeechSynthesisMarker])? {
        let rate = outputBus.format.sampleRate
        var parts: [(audio: AVAudioPCMBuffer?, pause: Int)] = []
        var frameCount = 0
        var markers: [AVSpeechSynthesisMarker] = []

        for run in plan {
            guard isCurrent() else { return nil }
            let pause = Int((Double(run.pauseAfterMs) * rate / 1000).rounded())
            var pcm: AVAudioPCMBuffer?
            if !run.text.isEmpty {
                let audio = try engine.synthesize(run.text, voice: voice, options: run.options)
                pcm = try audio.pcmBuffer(sampleRate: rate)
                markers += run.requestMarkers(audio.markers).map { marker in
                    AVSpeechSynthesisMarker(wordRange: marker.range,
                        atByteSampleOffset: (frameCount + Int(marker.start * rate)) * MemoryLayout<Float>.size)
                }
            }
            parts.append((pcm, pause))
            frameCount += Int(pcm?.frameLength ?? 0) + pause
        }

        guard frameCount > 0 else { return nil }
        if parts.count == 1, let audio = parts[0].audio, parts[0].pause == 0 {
            return (audio, markers)
        }
        guard let frames = AVAudioFrameCount(exactly: frameCount),
              let buffer = AVAudioPCMBuffer(pcmFormat: outputBus.format, frameCapacity: frames),
              let output = buffer.floatChannelData?[0] else {
            throw VoiceGardenError("Could not allocate the combined speech audio.")
        }
        buffer.frameLength = frames
        var offset = 0
        for (audio, pause) in parts {
            if let audio, let source = audio.floatChannelData?[0] {
                output.advanced(by: offset).update(from: source, count: Int(audio.frameLength))
                offset += Int(audio.frameLength)
            }
            output.advanced(by: offset).update(repeating: 0, count: pause)
            offset += pause
        }
        return (buffer, markers)
    }

    private func finish(id: UUID, request: AVSpeechSynthesisProviderRequest, buffer: AVAudioPCMBuffer?,
                        markers: [AVSpeechSynthesisMarker], cached: CachedOmniVoice? = nil) {
        let active = stateLock.withLock {
            guard requestID == id else { return false }
            self.buffer = buffer
            engine = nil
            synthesizing = false
            return true
        }
        if active {
            if let cached {
                // Only finished engines enter the idle slot. A concurrent
                // request takes exclusive ownership before using one.
                cacheLock.withLock { idleOmniVoice = cached }
            }
            speechSynthesisOutputMetadataBlock?(markers, request)
        }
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
