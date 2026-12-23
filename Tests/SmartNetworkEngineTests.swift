import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif

private final class StubHTTP: URLProtocol {
    static let lock = NSLock()
    static var hits: [String: Int] = [:]
    static func count(_ path: String) -> Int {
        lock.lock(); defer { lock.unlock() }; return hits[path, default: 0]
    }
    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func startLoading() {
        let path = request.url!.path
        Self.lock.lock()
        Self.hits[path, default: 0] += 1
        let hit = Self.hits[path, default: 0]
        Self.lock.unlock()
        let status = (path == "/limited" || path == "/write") && hit == 1 ? 429 : 200
        let metadata = path == "/api/constants" || path == "/api/manga"
        let cacheControl = metadata && request.url?.query != "no-store" ? "private, max-age=60" : "no-store"
        DispatchQueue.global().asyncAfter(deadline: .now() + 0.1) { [weak self] in
            guard let self, let client = self.client, let url = self.request.url else { return }
            let response = HTTPURLResponse(url: url, statusCode: status, httpVersion: "HTTP/1.1",
                                           headerFields: ["Retry-After": "1", "Cache-Control": cacheControl, "Content-Type": "application/json"])!
            client.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
            client.urlProtocol(self, didLoad: Data("ok".utf8))
            client.urlProtocolDidFinishLoading(self)
        }
    }
    override func stopLoading() {}
}

@main
struct SmartNetworkEngineTests {
    static func main() async throws {
        let now = Date(timeIntervalSince1970: 0)
        precondition(SmartNetworkPolicy.retryAfter("120", now: now, strikes: 1) == 120)
        precondition(SmartNetworkPolicy.retryAfter("Thu, 01 Jan 1970 00:01:00 GMT", now: now, strikes: 1) == 60)
        precondition(SmartNetworkPolicy.retryAfter(nil, now: now, strikes: 2) == 30)
        precondition(SmartNetworkPolicy.retryAfter("nan", now: now, strikes: 1) == 15)
        precondition(SmartNetworkPolicy.spacing(strikes: 2, background: false, api: true) >
                     SmartNetworkPolicy.spacing(strikes: 0, background: false, api: true))
        let cfg = URLSessionConfiguration.ephemeral
        cfg.protocolClasses = [StubHTTP.self]
        let session = URLSession(configuration: cfg)
        let engine = SmartNetworkEngine()
        func request(_ host: String, _ path: String) -> URLRequest {
            URLRequest(url: URL(string: "https://\(host)\(path)")!)
        }
        let same = request("api.cdnlibs.org", "/same")
        async let a = engine.data(for: same, session: session, coalesce: true)
        async let b = engine.data(for: same, session: session, coalesce: true)
        _ = try await (a, b)
        precondition(StubHTTP.count("/same") == 1)
        var one = request("api.cdnlibs.org", "/account")
        one.setValue("Bearer A", forHTTPHeaderField: "Authorization")
        var two = one
        two.setValue("Bearer B", forHTTPHeaderField: "Authorization")
        let first = one, second = two
        async let x = engine.data(for: first, session: session, coalesce: true)
        async let y = engine.data(for: second, session: session, coalesce: true)
        _ = try await (x, y)
        precondition(StubHTTP.count("/account") == 2)
        var manga = request("api.cdnlibs.org", "/api/manga")
        manga.setValue("1", forHTTPHeaderField: "Site-Id")
        var ranobe = manga
        ranobe.setValue("3", forHTTPHeaderField: "Site-Id")
        _ = try await engine.data(for: manga, session: session, coalesce: true, cacheMetadata: true)
        _ = try await engine.data(for: manga, session: session, coalesce: true, cacheMetadata: true)
        precondition(StubHTTP.count("/api/manga") == 1)
        _ = try await engine.data(for: ranobe, session: session, coalesce: true, cacheMetadata: true)
        precondition(StubHTTP.count("/api/manga") == 2)
        _ = try await engine.data(for: manga, session: session, coalesce: true, cacheMetadata: true, refresh: true)
        precondition(StubHTTP.count("/api/manga") == 3)
        var signedIn = manga
        signedIn.setValue("Bearer another-account", forHTTPHeaderField: "Authorization")
        _ = try await engine.data(for: signedIn, session: session, coalesce: true, cacheMetadata: true)
        precondition(StubHTTP.count("/api/manga") == 4)
        let noStore = URLRequest(url: URL(string: "https://api.cdnlibs.org/api/constants?no-store")!)
        _ = try await engine.data(for: noStore, session: session, coalesce: true, cacheMetadata: true)
        _ = try await engine.data(for: noStore, session: session, coalesce: true, cacheMetadata: true)
        precondition(StubHTTP.count("/api/constants") == 2)
        let stats = await engine.snapshot()
        precondition(stats.cacheHits == 1 && stats.cacheEntries == 3)
        await engine.clearMetadataCache()
        let emptied = await engine.snapshot()
        precondition(emptied.cacheEntries == 0)
        // Explicit cookie-bearing GETs must not be joined or memoized.
        var cookie = request("api.cdnlibs.org", "/api/manga?cookie")
        cookie.setValue("test=value", forHTTPHeaderField: "Cookie")
        let cookieRequest = cookie
        let beforeCookies = StubHTTP.count("/api/manga")
        async let cookieA = engine.data(for: cookieRequest, session: session, coalesce: true, cacheMetadata: true)
        async let cookieB = engine.data(for: cookieRequest, session: session, coalesce: true, cacheMetadata: true)
        _ = try await (cookieA, cookieB)
        precondition(StubHTTP.count("/api/manga") == beforeCookies + 2)
        let cookieStats = await engine.snapshot()
        precondition(cookieStats.cacheEntries == 0)
        let limited = request("api.cdnlibs.org", "/limited")
        let pending = Task { try await engine.data(for: limited, session: session) }
        while StubHTTP.count("/limited") == 0 { try await Task.sleep(nanoseconds: 20_000_000) }
        try await Task.sleep(nanoseconds: 200_000_000)
        let other = try await engine.data(for: request("other.example", "/independent"), session: session)
        precondition((other.1 as? HTTPURLResponse)?.statusCode == 200)
        precondition(StubHTTP.count("/limited") == 1)
        let cancelled = Task { try await engine.data(for: request("api.cdnlibs.org", "/cancel"), session: session) }
        cancelled.cancel()
        do { _ = try await cancelled.value; preconditionFailure("cancelled request completed") }
        catch is CancellationError {}
        let resumed = try await pending.value
        precondition((resumed.1 as? HTTPURLResponse)?.statusCode == 200)
        precondition(StubHTTP.count("/limited") == 2 && StubHTTP.count("/cancel") == 0)
        var write = request("other.example", "/write")
        write.httpMethod = "POST"
        let result = try await engine.data(for: write, session: session, coalesce: true)
        precondition((result.1 as? HTTPURLResponse)?.statusCode == 429)
        precondition(StubHTTP.count("/write") == 1)
        print("Smart network tests passed")
    }
}
