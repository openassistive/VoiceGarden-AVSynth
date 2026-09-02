import Foundation
import VoiceGardenBridgeC

/// Swift wrapper around the Rust VoiceGarden TTS engine C ABI.
public final class VoiceGardenEngine {
    private var handle: OpaquePointer?

    public init?(modelPath: String, configPath: String = "") {
        guard let engineHandle = vg_tts_engine_open_onnx(modelPath, configPath) else {
            return nil
        }
        self.handle = engineHandle
    }

    deinit {
        if let handle = handle {
            vg_tts_engine_free(handle)
        }
    }

    /// Audio sample rate in Hz (e.g. 22050 or 24000).
    public var sampleRate: Int {
        guard let handle = handle else { return -1 }
        return Int(vg_tts_engine_get_sample_rate(handle))
    }

    /// Context passed to FFI callbacks
    private class CallbackBox {
        let audioHandler: ([Float]) -> Void
        let markerHandler: (VoiceGardenWordMarker) -> Void

        init(
            audioHandler: @escaping ([Float]) -> Void,
            markerHandler: @escaping (VoiceGardenWordMarker) -> Void
        ) {
            self.audioHandler = audioHandler
            self.markerHandler = markerHandler
        }
    }

    /// Synthesize text or SSML into audio PCM float samples and word timing markers.
    public func synthesize(
        input: String,
        isSSML: Bool = false,
        options: VoiceGardenSynthesisOptions = VoiceGardenSynthesisOptions(rate: 1.0, pitch: 1.0, volume: 1.0),
        audioHandler: @escaping ([Float]) -> Void,
        markerHandler: @escaping (VoiceGardenWordMarker) -> Void
    ) -> Int32 {
        guard let handle = handle else { return -1 }

        let box = CallbackBox(audioHandler: audioHandler, markerHandler: markerHandler)
        let boxPointer = Unmanaged.passUnretained(box).toOpaque()

        var opts = options

        let audioCallback: vg_tts_audio_callback = { samples, count, userData in
            guard let samples = samples, let userData = userData else { return }
            let box = Unmanaged<CallbackBox>.fromOpaque(userData).takeUnretainedValue()
            let buffer = Array(UnsafeBufferPointer(start: samples, count: count))
            box.audioHandler(buffer)
        }

        let markerCallback: vg_tts_marker_callback = { marker, userData in
            guard let marker = marker, let userData = userData else { return }
            let box = Unmanaged<CallbackBox>.fromOpaque(userData).takeUnretainedValue()
            box.markerHandler(marker.pointee)
        }

        return vg_tts_synthesize(
            handle,
            input,
            isSSML ? 1 : 0,
            &opts,
            audioCallback,
            markerCallback,
            boxPointer
        )
    }

    /// Validate credentials for a remote cloud engine (e.g. "elevenlabs", "azure", "openai").
    public static func validateCredentials(provider: String, apiKey: String, extraParam: String = "") -> Result<Void, ValidationError> {
        var errBuf = [CChar](repeating: 0, count: 256)
        let status = vg_tts_validate_credentials(provider, apiKey, extraParam, &errBuf, errBuf.count)
        if status == 0 {
            return .success(())
        } else {
            let errMsg = String(cString: errBuf)
            return .failure(ValidationError(message: errMsg.isEmpty ? "Invalid credentials for \(provider)" : errMsg))
        }
    }

    private class VoiceListBox {
        var voices: [VoiceInfo] = []
    }

    /// Dynamically list available voices for a cloud or local provider using live HTTP API query or C FFI.
    public static func listVoices(provider: String, apiKey: String = "", extraParam: String = "") -> [VoiceInfo] {
        let provLower = provider.lowercased()

        // Dynamic Live Azure Speech Voices Query
        if provLower == "azure", !apiKey.isEmpty {
            let region = extraParam.isEmpty ? "eastus" : extraParam
            let urlString = "https://\(region).tts.speech.microsoft.com/cognitiveservices/voices/list"
            if let url = URL(string: urlString) {
                var request = URLRequest(url: url)
                request.httpMethod = "GET"
                request.setValue(apiKey, forHTTPHeaderField: "Ocp-Apim-Subscription-Key")
                request.setValue("VoiceGarden-macOS", forHTTPHeaderField: "User-Agent")

                let semaphore = DispatchSemaphore(value: 0)
                var fetchedVoices: [VoiceInfo] = []

                let task = URLSession.shared.dataTask(with: request) { data, response, error in
                    defer { semaphore.signal() }
                    guard let data = data,
                          let jsonArray = try? JSONSerialization.jsonObject(with: data) as? [[String: Any]] else {
                        return
                    }

                    for item in jsonArray {
                        guard let shortName = item["ShortName"] as? String else { continue }
                        let displayName = (item["DisplayName"] as? String) ?? (item["LocalName"] as? String) ?? shortName
                        let locale = (item["Locale"] as? String) ?? "en-US"
                        let gender = (item["Gender"] as? String) ?? "Neutral"

                        fetchedVoices.append(VoiceInfo(
                            id: shortName,
                            name: "\(displayName) (\(shortName))",
                            provider: "Azure Speech",
                            language: locale,
                            gender: gender
                        ))
                    }
                }
                task.resume()
                _ = semaphore.wait(timeout: .now() + 4.0)

                if !fetchedVoices.isEmpty {
                    return fetchedVoices.sorted(by: { $0.name < $1.name })
                }
            }
        }

        // Dynamic Live ElevenLabs Voices Query
        if provLower == "elevenlabs", !apiKey.isEmpty {
            let urlString = "https://api.elevenlabs.io/v1/voices"
            if let url = URL(string: urlString) {
                var request = URLRequest(url: url)
                request.httpMethod = "GET"
                request.setValue(apiKey, forHTTPHeaderField: "xi-api-key")

                let semaphore = DispatchSemaphore(value: 0)
                var fetchedVoices: [VoiceInfo] = []

                let task = URLSession.shared.dataTask(with: request) { data, response, error in
                    defer { semaphore.signal() }
                    guard let data = data,
                          let root = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
                          let voicesList = root["voices"] as? [[String: Any]] else {
                        return
                    }

                    for item in voicesList {
                        guard let voiceId = item["voice_id"] as? String,
                              let name = item["name"] as? String else { continue }
                        let labels = item["labels"] as? [String: Any]
                        let gender = (labels?["gender"] as? String)?.capitalized ?? "Neutral"
                        let lang = (labels?["accent"] as? String)?.capitalized ?? "en-US"

                        fetchedVoices.append(VoiceInfo(
                            id: voiceId,
                            name: name,
                            provider: "ElevenLabs",
                            language: lang,
                            gender: gender
                        ))
                    }
                }
                task.resume()
                _ = semaphore.wait(timeout: .now() + 4.0)

                if !fetchedVoices.isEmpty {
                    return fetchedVoices.sorted(by: { $0.name < $1.name })
                }
            }
        }

        // Dynamic Live Google Cloud Voices Query
        if provLower == "google", !apiKey.isEmpty {
            let urlString = "https://texttospeech.googleapis.com/v1/voices?key=\(apiKey)"
            if let url = URL(string: urlString) {
                var request = URLRequest(url: url)
                request.httpMethod = "GET"

                let semaphore = DispatchSemaphore(value: 0)
                var fetchedVoices: [VoiceInfo] = []

                let task = URLSession.shared.dataTask(with: request) { data, response, error in
                    defer { semaphore.signal() }
                    guard let data = data,
                          let root = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
                          let voicesList = root["voices"] as? [[String: Any]] else {
                        return
                    }

                    for item in voicesList {
                        guard let name = item["name"] as? String else { continue }
                        let langCodes = item["languageCodes"] as? [String]
                        let lang = langCodes?.first ?? "en-US"
                        let gender = (item["ssmlGender"] as? String)?.capitalized ?? "Neutral"

                        fetchedVoices.append(VoiceInfo(
                            id: name,
                            name: name,
                            provider: "Google Cloud",
                            language: lang,
                            gender: gender
                        ))
                    }
                }
                task.resume()
                _ = semaphore.wait(timeout: .now() + 4.0)

                if !fetchedVoices.isEmpty {
                    return fetchedVoices.sorted(by: { $0.name < $1.name })
                }
            }
        }

        // Fallback to C FFI listVoices
        let box = VoiceListBox()
        let boxPointer = Unmanaged.passUnretained(box).toOpaque()

        let cb: vg_tts_voice_info_callback = { infoPtr, userData in
            guard let infoPtr = infoPtr, let userData = userData else { return }
            let box = Unmanaged<VoiceListBox>.fromOpaque(userData).takeUnretainedValue()
            let info = infoPtr.pointee
            let id = String(cString: info.id)
            let name = String(cString: info.name)
            let provider = String(cString: info.provider)
            let language = String(cString: info.language)
            let gender = String(cString: info.gender)
            box.voices.append(VoiceInfo(id: id, name: name, provider: provider, language: language, gender: gender))
        }

        _ = vg_tts_list_voices(provider, apiKey, extraParam, cb, boxPointer)
        return box.voices
    }

    /// Synthesize Azure cloud voice text into PCM float audio samples at 24kHz.
    public static func synthesizeAzureCloudVoice(
        voiceId: String,
        language: String,
        text: String,
        apiKey: String,
        region: String,
        options: VoiceGardenSynthesisOptions = VoiceGardenSynthesisOptions(rate: 1.0, pitch: 1.0, volume: 1.0),
        completion: @escaping (Result<([Float], Double, [VoiceGardenWordMarker]), Error>) -> Void
    ) {
        let endpoint = "https://\(region.isEmpty ? "eastus" : region).tts.speech.microsoft.com/cognitiveservices/v1"
        guard let url = URL(string: endpoint) else {
            completion(.failure(NSError(domain: "VoiceGarden", code: -1, userInfo: [NSLocalizedDescriptionKey: "Invalid Azure endpoint URL"])))
            return
        }

        var request = URLRequest(url: url)
        request.httpMethod = "POST"
        request.setValue(apiKey, forHTTPHeaderField: "Ocp-Apim-Subscription-Key")
        request.setValue("application/ssml+xml", forHTTPHeaderField: "Content-Type")
        request.setValue("riff-24khz-16bit-mono-pcm", forHTTPHeaderField: "X-Microsoft-OutputFormat")
        request.setValue("VoiceGarden-macOS", forHTTPHeaderField: "User-Agent")

        let ssml: String
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.hasPrefix("<speak") {
            ssml = text
        } else {
            let escapedText = text.replacingOccurrences(of: "&", with: "&amp;").replacingOccurrences(of: "<", with: "&lt;").replacingOccurrences(of: ">", with: "&gt;")
            ssml = """
            <speak version='1.0' xml:lang='\(language.isEmpty ? "en-US" : language)'>
                <voice xml:lang='\(language.isEmpty ? "en-US" : language)' name='\(voiceId)'>
                    <prosody rate='\(Int(options.rate * 100))%'>\(escapedText)</prosody>
                </voice>
            </speak>
            """
        }
        request.httpBody = ssml.data(using: .utf8)

        URLSession.shared.dataTask(with: request) { data, response, error in
            if let error = error {
                completion(.failure(error))
                return
            }
            guard let data = data, data.count > 44 else {
                let statusCode = (response as? HTTPURLResponse)?.statusCode ?? -1
                completion(.failure(NSError(domain: "VoiceGarden", code: -1, userInfo: [NSLocalizedDescriptionKey: "Azure API returned error code \(statusCode)"])))
                return
            }

            let pcmData: Data
            var sampleRate: Double = 24000.0

            if data.count > 44, let header = String(data: data.prefix(4), encoding: .ascii), header == "RIFF" {
                pcmData = data.advanced(by: 44)
                let extractedSR = data.withUnsafeBytes { raw -> UInt32 in
                    raw.load(fromByteOffset: 24, as: UInt32.self)
                }
                if extractedSR >= 8000 && extractedSR <= 96000 {
                    sampleRate = Double(extractedSR)
                }
            } else {
                pcmData = data
            }

            let sampleCount = pcmData.count / 2
            var floatSamples = [Float](repeating: 0, count: sampleCount)

            pcmData.withUnsafeBytes { rawBuffer in
                if let int16Buffer = rawBuffer.bindMemory(to: Int16.self).baseAddress {
                    for i in 0..<sampleCount {
                        let sample = Float(int16Buffer[i]) / 32768.0
                        let scaled = sample * options.volume
                        floatSamples[i] = min(1.0, max(-1.0, scaled))
                    }
                }
            }

            let totalDuration = Double(sampleCount) / sampleRate
            let words = text.components(separatedBy: .whitespacesAndNewlines).filter { !$0.isEmpty }
            var markers: [VoiceGardenWordMarker] = []
            var currentOffset = 0
            var currentTime = 0.0

            let totalChars = max(1, text.count)
            for word in words {
                if let range = text.range(of: word, range: text.index(text.startIndex, offsetBy: currentOffset)..<text.endIndex) {
                    let charOffset = text.distance(from: text.startIndex, to: range.lowerBound)
                    let charLen = word.count
                    let wordDuration = (Double(charLen) / Double(totalChars)) * totalDuration

                    markers.append(VoiceGardenWordMarker(
                        char_offset: UInt32(charOffset),
                        char_length: UInt32(charLen),
                        start_time_seconds: currentTime,
                        duration_seconds: wordDuration
                    ))

                    currentOffset = charOffset + charLen
                    currentTime += wordDuration
                }
            }

            completion(.success((floatSamples, sampleRate, markers)))
        }.resume()
    }
}

public struct VoiceInfo: Identifiable, Hashable {
    public let id: String
    public let name: String
    public let provider: String
    public let language: String
    public let gender: String

    public init(id: String, name: String, provider: String, language: String, gender: String) {
        self.id = id
        self.name = name
        self.provider = provider
        self.language = language
        self.gender = gender
    }
}

public struct ValidationError: LocalizedError {
    public let message: String
    public var errorDescription: String? { message }
}
