import Foundation

@main
struct AnimePlaybackPolicyTests {
    static func main() {
        let primary = URL(string: "https://example.com/a.mp4")!
        let alternate = URL(string: "https://example.org/a.mp4")!
        let a = ["Referer": "https://example.com/"]
        let b = ["Origin": "https://example.com"]
        let attempts = AnimePlaybackPolicy.attempts(urls: [primary, alternate, primary],
                                                    fallbackHeaders: [a, [:], b, a])
        precondition(attempts.map(\.url) == [primary, alternate, primary, primary, alternate, alternate])
        precondition(attempts.map(\.headers) == [[:], [:], a, b, a, b])
        precondition(AnimePlaybackPolicy.attempts(urls: [], fallbackHeaders: [a]).isEmpty)
        precondition(AnimePlaybackPolicy.attempts(urls: [primary], fallbackHeaders: []).count == 1)
        precondition(AnimePlaybackPolicy.uniqueURLs([primary, alternate, primary]) == [primary, alternate])
        var watch = AirPlayProgressWatch(position: 4)
        precondition(!watch.sample(position: 4, paused: false))
        precondition(!watch.sample(position: 4, paused: false))
        precondition(watch.sample(position: 4, paused: false))
        precondition(!watch.sample(position: 5, paused: false))
        for _ in 0..<4 { precondition(!watch.sample(position: 5, paused: true)) }
        print("Anime playback policy tests passed")
    }
}
