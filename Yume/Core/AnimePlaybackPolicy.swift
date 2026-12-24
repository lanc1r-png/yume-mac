import Foundation

/// Public media URLs first: AirPlay receivers do not necessarily receive
/// application-supplied request headers. Legacy header options remain a local
/// compatibility fallback, never an attempt to override a provider's access rules.
enum AnimePlaybackPolicy {
    struct Attempt: Equatable {
        let url: URL
        let headers: [String: String]
    }

    static func uniqueURLs(_ urls: [URL]) -> [URL] {
        var seen = Set<URL>()
        return urls.filter { seen.insert($0).inserted }
    }

    static func attempts(urls: [URL], fallbackHeaders: [[String: String]]) -> [Attempt] {
        let urls = uniqueURLs(urls)
        var result = urls.map { Attempt(url: $0, headers: [:]) }
        for url in urls {
            for headers in fallbackHeaders where !headers.isEmpty {
                let attempt = Attempt(url: url, headers: headers)
                if !result.contains(attempt) { result.append(attempt) }
            }
        }
        return result
    }
}

 
/// Three consecutive four-second samples without advancement while play is requested.
/// A paused player is not a failure; the sample cannot prove a frame was rendered on Mac.
struct AirPlayProgressWatch {
    private var previous: Double
    private var stalled = 0

    init(position: Double) { previous = position }

    mutating func sample(position: Double, paused: Bool) -> Bool {
        let progressed = position.isFinite && previous.isFinite && abs(position - previous) > 0.3
        if progressed || paused { stalled = 0 }
        else { stalled += 1 }
        if position.isFinite { previous = position }
        return stalled >= 3
    }
}
