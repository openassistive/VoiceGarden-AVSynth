import Darwin
import Foundation
import VoiceGardenBridgeC

/// A value in an analytics event. Only text, numbers, flags and lists of text, so
/// that nothing unexpected can be sent by accident.
public enum AnalyticsValue: Codable, Equatable, Sendable {
    case text(String)
    case number(Double)
    case flag(Bool)
    case list([String])

    enum CodingKeys: String, CodingKey { case text, number, flag, list }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        if let value = try container.decodeIfPresent(String.self, forKey: .text) {
            self = .text(value)
        } else if let value = try container.decodeIfPresent(Double.self, forKey: .number) {
            self = .number(value)
        } else if let value = try container.decodeIfPresent(Bool.self, forKey: .flag) {
            self = .flag(value)
        } else {
            self = .list(try container.decode([String].self, forKey: .list))
        }
    }

    public func encode(to encoder: Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        switch self {
        case .text(let value): try container.encode(value, forKey: .text)
        case .number(let value): try container.encode(value, forKey: .number)
        case .flag(let value): try container.encode(value, forKey: .flag)
        case .list(let value): try container.encode(value, forKey: .list)
        }
    }
}

/// Anonymous usage analytics, opt-in, as in the Windows build.
///
/// The app posts events to PostHog (EU hosted). The speech extension has no
/// network entitlement — it must not, or macOS's speech service refuses to load it
/// — so the extension queues its events in the app group and the app posts them.
///
/// Nothing here carries spoken text, credentials, voice names, personal information
/// or file paths.
public enum Analytics {
    /// The PostHog project key, the same project as the Windows build.
    static let apiKey = "phc_tExS6nJkQJynVY7WQGrjfGhrJbPcgxW7dGhkgwXSvDhc"
    static let endpoint = URL(string: "https://eu.i.posthog.com/capture/")!

    private static let enabledKey = "analytics_enabled"
    private static let promptKey = "analytics_prompt_shown"
    private static let quickStartKey = "quick_start_shown"
    private static let idKey = "analytics_id"
    private static let queueName = "analytics-queue.jsonl"

    private static var defaults: UserDefaults {
        UserDefaults(suiteName: VoiceGardenStorage.appGroup) ?? .standard
    }

    /// Whether the user agreed to send anonymous usage analytics.
    public static var isEnabled: Bool {
        get { defaults.bool(forKey: enabledKey) }
        set { defaults.set(newValue, forKey: enabledKey) }
    }

    /// Whether the first-run question has been answered.
    public static var promptShown: Bool {
        get { defaults.bool(forKey: promptKey) }
        set { defaults.set(newValue, forKey: promptKey) }
    }

    /// Whether the quick start has been run.
    public static var quickStartShown: Bool {
        get { defaults.bool(forKey: quickStartKey) }
        set { defaults.set(newValue, forKey: quickStartKey) }
    }

    /// Whether the quick start should be offered.
    ///
    /// It is offered when it has never been seen, when no VoiceGarden voice is
    /// registered with system speech yet — someone who never got as far as a voice —
    /// or when the question about analytics was never answered. Those who have a
    /// voice go straight to the app, and the Voice Store runs the quick start again.
    public static func shouldOfferQuickStart(registeredVoices: Int) -> Bool {
        if !quickStartShown { return true }
        if registeredVoices == 0 { return true }
        return !promptShown
    }

    /// An anonymous identifier made on this machine. It is not linked to an account,
    /// and deleting it starts a new one.
    public static var distinctId: String {
        if let existing = defaults.string(forKey: idKey), !existing.isEmpty { return existing }
        let id = UUID().uuidString.replacingOccurrences(of: "-", with: "").lowercased()
        defaults.set(id, forKey: idKey)
        return id
    }

    /// True in the speech extension, which cannot reach the network.
    public static var isExtension: Bool {
        Bundle.main.bundleIdentifier?.hasSuffix(".AudioUnit") == true
    }

    /// Records an event. The app posts it at once; the extension queues it for the app.
    public static func track(_ event: String, _ properties: [String: AnalyticsValue] = [:]) {
        guard isEnabled else { return }
        if isExtension {
            queue(event, properties)
        } else {
            post(event, properties)
            flushQueue()
        }
    }

    /// Sends the events the extension queued, and clears the queue.
    public static func flushQueue() {
        guard isEnabled, !isExtension else { return }
        for event in readQueue() { post(event.name, event.properties) }
    }

    // MARK: Sending

    private static func post(_ event: String, _ properties: [String: AnalyticsValue]) {
        var payload: [String: Any] = [
            "api_key": apiKey,
            "event": event,
            "timestamp": ISO8601DateFormatter().string(from: Date()),
        ]
        var all = properties
        all["distinct_id"] = .text(distinctId)
        all["app_version"] = .text(appVersion)
        all["os_build"] = .text(osBuild)
        payload["properties"] = all.mapValues { value -> Any in
            switch value {
            case .text(let text): return text
            case .number(let number): return number
            case .flag(let flag): return flag
            case .list(let list): return list
            }
        }
        var request = URLRequest(url: endpoint)
        request.httpMethod = "POST"
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.timeoutInterval = 5
        request.httpBody = try? JSONSerialization.data(withJSONObject: payload)
        // Fire and forget: analytics must never hold up the app.
        URLSession.shared.dataTask(with: request).resume()
    }

    /// The app's version, as the release name and the build number.
    public static var appVersion: String {
        let info = Bundle.main.infoDictionary
        let version = info?["CFBundleShortVersionString"] as? String ?? "unknown"
        let build = info?["CFBundleVersion"] as? String ?? "unknown"
        return "\(version) (\(build))"
    }

    /// The macOS build, such as "26D5036g".
    public static var osBuild: String {
        var size = 0
        var info = [CChar](repeating: 0, count: 64)
        _ = info.withUnsafeMutableBufferPointer { buffer in
            sysctlbyname("kern.osversion", buffer.baseAddress, &size, nil, 0)
        }
        return String(cString: info)
    }

    // MARK: The queue

    struct QueuedEvent: Codable {
        let name: String
        let properties: [String: AnalyticsValue]
    }

    private static var queueURL: URL {
        VoiceGardenStorage.root.appending(path: "analytics/\(queueName)")
    }

    /// Appends an event for the app to send.
    static func queue(_ event: String, _ properties: [String: AnalyticsValue]) {
        guard let encoded = try? JSONEncoder().encode(QueuedEvent(name: event, properties: properties)) else { return }
        var data = encoded
        data.append(0x0A)
        try? FileManager.default.createDirectory(at: queueURL.deletingLastPathComponent(),
                                                withIntermediateDirectories: true)
        let fd = open(queueURL.path, O_WRONLY | O_APPEND | O_CREAT, 0o600)
        guard fd >= 0 else { return }
        defer { close(fd) }
        flock(fd, LOCK_EX)
        _ = data.withUnsafeBytes { write(fd, $0.baseAddress, $0.count) }
        flock(fd, LOCK_UN)
    }

    /// Takes the queued events and clears the queue.
    static func readQueue() -> [QueuedEvent] {
        let fd = open(queueURL.path, O_RDWR | O_CREAT, 0o600)
        guard fd >= 0 else { return [] }
        defer { close(fd) }
        flock(fd, LOCK_EX)
        defer { flock(fd, LOCK_UN) }
        var text = Data()
        var buffer = [UInt8](repeating: 0, count: 4096)
        while true {
            let read = Darwin.read(fd, &buffer, buffer.count)
            if read <= 0 { break }
            text.append(buffer, count: read)
        }
        ftruncate(fd, 0)
        guard let string = String(data: text, encoding: .utf8) else { return [] }
        return string.split(separator: "\n").compactMap { line in
            try? JSONDecoder().decode(QueuedEvent.self, from: Data(line.utf8))
        }
    }
}

/// Counts of the speech requests this process served.
///
/// The counts are per voice engine. Voice names are not reported: only how many
/// different voices were used.
public final class SpeechAnalytics: @unchecked Sendable {
    public struct Counts: Equatable, Sendable {
        public var requests = 0
        public var completed = 0
        public var cancelled = 0
        public var failed = 0
        /// The time to the first audio of each request, in milliseconds.
        public var firstAudio: [Int] = []
        /// The voices used. Only the count is reported.
        public var voices = Set<String>()
        /// The failures by the runtime's own code, such as "NetworkError".
        public var failures: [String: Int] = [:]
    }

    private let lock = NSLock()
    private var counts: [String: Counts] = [:]
    private var lastFlush = Date()

    /// The counts of this process. The host makes a new audio unit for each request,
    /// so the counts have to outlive one.
    public static let shared = SpeechAnalytics()

    /// How many requests to gather before sending a summary.
    public var flushAfterRequests = 25
    /// How long to gather them before sending a summary.
    public var flushAfter: TimeInterval = 60

    public init() {}

    /// Records a request that finished.
    public func record(engine: String, voice: String, outcome: Outcome,
                       firstAudioMilliseconds: Int?, failureKind: String? = nil) {
        lock.lock()
        defer { lock.unlock() }
        var counts = self.counts[engine] ?? Counts()
        counts.requests += 1
        switch outcome {
        case .completed: counts.completed += 1
        case .cancelled: counts.cancelled += 1
        case .failed: counts.failed += 1
        }
        if let firstAudioMilliseconds { counts.firstAudio.append(firstAudioMilliseconds) }
        if let failureKind { counts.failures[failureKind, default: 0] += 1 }
        counts.voices.insert(voice)
        self.counts[engine] = counts
    }

    public enum Outcome: String, Sendable {
        case completed, cancelled, failed
    }

    /// The counts gathered since the last call, and clears them.
    public func drain() -> [String: Counts] {
        lock.lock()
        defer { lock.unlock() }
        let drained = counts
        counts = [:]
        lastFlush = Date()
        return drained
    }

    /// Whether enough has been gathered to send a summary.
    public func shouldFlush(now: Date = Date()) -> Bool {
        lock.lock()
        defer { lock.unlock() }
        let total = counts.values.reduce(0) { $0 + $1.requests }
        return total >= flushAfterRequests || (total > 0 && now.timeIntervalSince(lastFlush) >= flushAfter)
    }

    /// The event that describes the gathered counts.
    public static func event(for counts: [String: Counts]) -> (String, [String: AnalyticsValue]) {
        var properties: [String: AnalyticsValue] = [:]
        var requests = 0
        var completed = 0
        var cancelled = 0
        var failed = 0
        var voices = 0
        var firstAudio: [Int] = []
        var failures: [String: Int] = [:]
        for (engine, count) in counts {
            requests += count.requests
            completed += count.completed
            cancelled += count.cancelled
            failed += count.failed
            voices += count.voices.count
            firstAudio += count.firstAudio
            properties["engine_\(engine)_requests"] = .number(Double(count.requests))
            properties["engine_\(engine)_voices"] = .number(Double(count.voices.count))
            if !count.firstAudio.isEmpty {
                let sorted = count.firstAudio.sorted()
                properties["engine_\(engine)_first_audio_p50_ms"] = .number(Double(percentile(sorted, 0.5)))
                properties["engine_\(engine)_first_audio_p90_ms"] = .number(Double(percentile(sorted, 0.9)))
            }
            for (kind, number) in count.failures {
                failures[kind, default: 0] += number
                properties["engine_\(engine)_failure_\(kind)"] = .number(Double(number))
            }
        }
        properties["requests"] = .number(Double(requests))
        properties["completed"] = .number(Double(completed))
        properties["cancelled"] = .number(Double(cancelled))
        properties["failed"] = .number(Double(failed))
        properties["voices"] = .number(Double(voices))
        for (kind, number) in failures {
            properties["failure_\(kind)"] = .number(Double(number))
        }
        if !firstAudio.isEmpty {
            let sorted = firstAudio.sorted()
            properties["first_audio_p50_ms"] = .number(Double(percentile(sorted, 0.5)))
            properties["first_audio_p90_ms"] = .number(Double(percentile(sorted, 0.9)))
        }
        return ("speech_requests", properties)
    }

    private static func percentile(_ sorted: [Int], _ fraction: Double) -> Int {
        guard !sorted.isEmpty else { return 0 }
        let index = min(sorted.count - 1, max(0, Int((Double(sorted.count - 1) * fraction).rounded())))
        return sorted[index]
    }
}
