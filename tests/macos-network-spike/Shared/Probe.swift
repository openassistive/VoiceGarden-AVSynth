import Foundation
import OSLog

let probeVoiceID = "org.voicegarden.networkspike.voice"
let probeLabel = "VG_NETWORK_SPIKE"

func probeLog(_ message: String) {
    Logger(subsystem: "org.voicegarden.networkspike", category: "test")
        .notice("\(message, privacy: .public)")
    NSLog("%@ %@", probeLabel, message)
}

func runProbe(from caller: String) {
    let config = URLSessionConfiguration.ephemeral
    config.timeoutIntervalForRequest = 4
    config.timeoutIntervalForResource = 6
    let session = URLSession(configuration: config)
    let responses = DispatchGroup()
    for urlString in ["http://127.0.0.1:48321/\(caller)", "https://example.com/"] {
        responses.enter()
        var request = URLRequest(url: URL(string: urlString)!)
        request.httpMethod = "HEAD"
        request.cachePolicy = .reloadIgnoringLocalCacheData
        session.dataTask(with: request) { _, response, error in
            let status = (response as? HTTPURLResponse)?.statusCode ?? 0
            probeLog("caller=\(caller) pid=\(getpid()) url=\(urlString) http=\(status) error=\(String(describing: error))")
            responses.leave()
        }.resume()
    }
    if responses.wait(timeout: .now() + 8) == .timedOut {
        probeLog("caller=\(caller) deadline")
    }
    session.invalidateAndCancel()
}
