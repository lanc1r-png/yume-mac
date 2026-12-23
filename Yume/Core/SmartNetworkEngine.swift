import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif

/// One scheduler for native HTTP requests. All platforms sharing an API host
/// also share its cooldown. Other hosts retain independent capacity.
enum SmartNetworkPolicy {
    static func retryAfter(_ header: String?, now: Date, strikes: Int) -> TimeInterval {
        let fallback = min(120, 15 * pow(2, Double(max(0, min(3, strikes - 1)))))
        guard let value = header?.trimmingCharacters(in: .whitespacesAndNewlines) else { return fallback }
        if let seconds = Double(value), seconds.isFinite, seconds >= 0 { return max(1, seconds) }
        let format = DateFormatter()
        format.locale = Locale(identifier: "en_US_POSIX")
        format.timeZone = TimeZone(secondsFromGMT: 0)
        format.dateFormat = "EEE, dd MMM yyyy HH:mm:ss zzz"
        if let date = format.date(from: value) { return max(1, date.timeIntervalSince(now)) }
        return fallback
    }

    static func safeRead(_ request: URLRequest) -> Bool {
        (request.httpMethod ?? "GET").uppercased() == "GET" && request.httpBody == nil && request.httpBodyStream == nil
    }

    static func metadataTTL(_ request: URLRequest) -> TimeInterval? {
        guard safeRead(request), request.url?.host?.lowercased() == "api.cdnlibs.org",
              request.cachePolicy == .useProtocolCachePolicy,
              request.value(forHTTPHeaderField: "Cache-Control") == nil,
              request.value(forHTTPHeaderField: "Cookie") == nil,
              let path = request.url?.path else { return nil }
        switch path {
        case "/api/constants": return 300
        case "/api/anime", "/api/manga":
            let components = request.url.flatMap { URLComponents(url: $0, resolvingAgainstBaseURL: false) }
            let sort = components?.queryItems?.first(where: { $0.name == "sort_by" })?.value
            return ["rate_avg", "rating", "rate"].contains(sort ?? "") ? 120 : 20
        case "/api/people": return 20
        default: return nil
        }
    }

    /// Private, in-memory memoization only. Never override server no-store,
    /// no-cache, revalidation requirements, cookie changes or unknown Vary.
    static func freshness(_ response: HTTPURLResponse, limit: TimeInterval, now: Date) -> TimeInterval? {
        guard response.statusCode == 200,
              response.value(forHTTPHeaderField: "Set-Cookie") == nil,
              response.value(forHTTPHeaderField: "Content-Type")?.lowercased().contains("json") == true else { return nil }
        let control = (response.value(forHTTPHeaderField: "Cache-Control") ?? "").lowercased()
        let directives = control.split(separator: ",").map { $0.trimmingCharacters(in: .whitespaces) }
        let names = directives.map { $0.split(separator: "=", maxSplits: 1).first.map { $0.trimmingCharacters(in: .whitespaces) } ?? "" }
        guard !names.contains(where: { ["no-store", "no-cache", "must-revalidate", "proxy-revalidate"].contains($0) }),
              response.value(forHTTPHeaderField: "Pragma")?.lowercased().contains("no-cache") != true else { return nil }
        let supportedVary = Set(["accept", "authorization", "origin", "referer", "site-id", "accept-encoding"])
        let vary = (response.value(forHTTPHeaderField: "Vary") ?? "").lowercased().split(separator: ",")
            .map { $0.trimmingCharacters(in: .whitespaces) }
        guard vary.allSatisfy({ supportedVary.contains($0) }) else { return nil }
        let age = response.value(forHTTPHeaderField: "Age").flatMap(Double.init) ?? 0
        guard age.isFinite, age >= 0 else { return nil }
        let fmt = DateFormatter()
        fmt.locale = Locale(identifier: "en_US_POSIX")
        fmt.timeZone = TimeZone(secondsFromGMT: 0)
        fmt.dateFormat = "EEE, dd MMM yyyy HH:mm:ss zzz"
        let apparentAge = response.value(forHTTPHeaderField: "Date").flatMap { fmt.date(from: $0) }
            .map { max(0, now.timeIntervalSince($0)) } ?? 0
        if let directive = directives.first(where: { $0.split(separator: "=", maxSplits: 1).first?.trimmingCharacters(in: .whitespaces) == "max-age" }) {
            guard let seconds = directive.split(separator: "=", maxSplits: 1).last.flatMap { Double($0.trimmingCharacters(in: CharacterSet(charactersIn: "\" "))) },
                  seconds.isFinite else { return nil }
            let remaining = min(limit, seconds - max(age, apparentAge))
            return remaining > 0 ? remaining : nil
        }
        if let expires = response.value(forHTTPHeaderField: "Expires") {
            guard let date = fmt.date(from: expires) else { return nil }
            let remaining = min(limit, date.timeIntervalSince(now) - age)
            return remaining > 0 ? remaining : nil
        }
        // Only a short local TTL when no explicit freshness prohibition exists.
        return age == 0 ? limit : nil
    }

    static func spacing(strikes: Int, background: Bool, api: Bool) -> TimeInterval {
        let baseline = api ? (background ? 0.65 : 0.32) : (background ? 0.24 : 0.10)
        return baseline * pow(2, Double(min(3, max(0, strikes))))
    }
}

actor SmartNetworkEngine {
    typealias Response = (Data, URLResponse)
    struct Snapshot {
        struct HostStatus: Identifiable {
            let id: String
            let active: Int
            let queued: Int
            let until: Date?
        }
        let hosts: [HostStatus]
        let sent: Int
        let joined: Int
        let cacheHits: Int
        let rateLimits: Int
        let cacheBytes: Int
        let cacheEntries: Int
    }
    private struct Cached {
        let response: Response
        let expires: Date
        let session: URLSession // identity cannot be reused while cached
        var accessed: Date
    }
    private struct Key: Hashable {
        let session: ObjectIdentifier
        let request: URLRequest
        let headers: [String]
        let cellular: Bool
        let expensive: Bool
        let constrained: Bool
        let cookiesEnabled: Bool
        let generation: UInt64
        let cachePolicy: UInt
        let timeout: TimeInterval
        let retries: Int
        let metadata: Bool
    }
    private struct Waiter {
        let background: Bool
        let continuation: CheckedContinuation<Response, Error>
    }
    private struct Job {
        let id: UUID
        let host: String
        let sequence: UInt64
        let key: Key?
        let request: URLRequest
        let session: URLSession
        let maxRetries: Int
        let cacheGeneration: UInt64
        var attempts = 0
        var waiters: [UUID: Waiter]
        var background: Bool { waiters.values.allSatisfy(\.background) }
    }
    private struct Running {
        let host: String
        let background: Bool
        let mutation: Bool
        let task: Task<Void, Never>
    }
    private struct Host {
        var cooldown = Date.distantPast
        var nextStart = Date.distantPast
        var strikes = 0
        var successes = 0
    }

    private var jobs: [UUID: Job] = [:]
    private var keys: [Key: UUID] = [:]
    private var running: [UUID: Running] = [:]
    private var hosts: [String: Host] = [:]
    private var sequence: UInt64 = 0
    private var cache: [Key: Cached] = [:]
    private var cacheGeneration: UInt64 = 0
    private var sent = 0
    private var joined = 0
    private var cacheHits = 0
    private var rateLimits = 0

    func clearMetadataCache() {
        cache.removeAll()
        cacheGeneration &+= 1
    }

    private func pruneCache(now: Date) {
        cache = cache.filter { $0.value.expires > now }
        var bytes = cache.values.reduce(0) { $0 + $1.response.0.count }
        for item in cache.sorted(by: { $0.value.accessed < $1.value.accessed }) {
            if cache.count <= 128 && bytes <= 12 * 1024 * 1024 { break }
            bytes -= item.value.response.0.count
            cache.removeValue(forKey: item.key)
        }
    }

    func snapshot() -> Snapshot {
        let now = Date()
        pruneCache(now: now)
        let allHosts = Set(hosts.keys).union(jobs.values.map(\.host))
        let rows = allHosts.sorted().compactMap { host -> Snapshot.HostStatus? in
            let active = running.values.filter { $0.host == host }.count
            let queued = jobs.values.filter { $0.host == host && running[$0.id] == nil }.count
            let until = hosts[host].flatMap { $0.cooldown > now ? $0.cooldown : nil }
            guard active > 0 || queued > 0 || until != nil else { return nil }
            return .init(id: host, active: active, queued: queued, until: until)
        }
        return .init(hosts: rows, sent: sent, joined: joined, cacheHits: cacheHits, rateLimits: rateLimits,
                     cacheBytes: cache.values.reduce(0) { $0 + $1.response.0.count }, cacheEntries: cache.count)
    }
    private var wake: Task<Void, Never>?
    private var wakeID = UUID()
    private let onLimit: @Sendable (String, Date) -> Void

    init(onLimit: @escaping @Sendable (String, Date) -> Void = { _, _ in }) {
        self.onLimit = onLimit
    }

    func data(for request: URLRequest, session: URLSession, background: Bool = false,
              retries: Int = 1, coalesce: Bool = false, cacheMetadata: Bool = false, refresh: Bool = false) async throws -> Response {
        try Task.checkCancellation()
        // Existing image sessions explicitly allow cached bytes even when offline.
        // Never extend this exception to API sessions or a reload policy.
        let configuration = session.configuration
        let storedCookies = request.url.flatMap { configuration.httpCookieStorage?.cookies(for: $0) }?.isEmpty == false
        let configCookies = configuration.httpAdditionalHeaders?.keys.contains(where: {
            String(describing: $0).caseInsensitiveCompare("Cookie") == .orderedSame
        }) == true
        if SmartNetworkPolicy.safeRead(request),
           request.value(forHTTPHeaderField: "Authorization") == nil,
           request.value(forHTTPHeaderField: "Cookie") == nil,
           request.value(forHTTPHeaderField: "Range") == nil, !storedCookies, !configCookies,
           (request.cachePolicy == .returnCacheDataElseLoad ||
            (request.cachePolicy == .useProtocolCachePolicy && configuration.requestCachePolicy == .returnCacheDataElseLoad)),
           let cached = configuration.urlCache?.cachedResponse(for: request),
           let http = cached.response as? HTTPURLResponse, (200..<300).contains(http.statusCode) {
            cacheHits += 1
            return (cached.data, cached.response)
        }
        guard let host = request.url?.host?.lowercased() else { return try await session.data(for: request) }
        let maxRetries = SmartNetworkPolicy.safeRead(request) ? max(0, min(1, retries)) : 0
        // Never join writes, different accounts, headers, sessions or Wi-Fi-only requests.
        // Cookie-bearing requests are deliberately not coalesced (session state can change).
        let hasCookies = request.value(forHTTPHeaderField: "Cookie") != nil || configCookies || storedCookies
        #if canImport(Darwin)
        let expensive = request.allowsExpensiveNetworkAccess
        let constrained = request.allowsConstrainedNetworkAccess
        #else
        let expensive = true
        let constrained = true
        #endif
        let key: Key? = coalesce && SmartNetworkPolicy.safeRead(request) && !hasCookies
            ? Key(session: ObjectIdentifier(session), request: request, headers: (request.allHTTPHeaderFields ?? [:]).sorted { $0.key < $1.key }.flatMap { [$0.key, $0.value] },
                  cellular: request.allowsCellularAccess, expensive: expensive,
                  constrained: constrained, cookiesEnabled: request.httpShouldHandleCookies,
                  generation: cacheMetadata ? cacheGeneration : 0,
                  cachePolicy: request.cachePolicy.rawValue, timeout: request.timeoutInterval, retries: maxRetries, metadata: cacheMetadata) : nil
        let now = Date()
        pruneCache(now: now)
        let mutationPending = running.values.contains { $0.host == host && $0.mutation } ||
            jobs.values.contains { $0.host == host && !SmartNetworkPolicy.safeRead($0.request) }
        if !refresh, cacheMetadata, !mutationPending,
           let key, var existing = cache[key], existing.session === session,
           existing.expires > now {
            cacheHits += 1
            existing.accessed = now
            cache[key] = existing
            return existing.response
        }
        // Writes may affect metadata. Do not retain earlier snapshots or cache
        // responses from older in-flight reads after a write has been queued.
        if !SmartNetworkPolicy.safeRead(request) && host == "api.cdnlibs.org" { clearMetadataCache() }
        let waiterID = UUID()
        let result = try await withTaskCancellationHandler(operation: {
            try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Response, Error>) in
                guard !Task.isCancelled else { continuation.resume(throwing: CancellationError()); return }
                let waiter = Waiter(background: background, continuation: continuation)
                if let key, let id = keys[key], var job = jobs[id] {
                    joined += 1
                    job.waiters[waiterID] = waiter
                    jobs[id] = job
                } else {
                    sequence &+= 1
                    let id = UUID()
                    jobs[id] = Job(id: id, host: host, sequence: sequence, key: key, request: request,
                                   session: session, maxRetries: maxRetries, cacheGeneration: cacheGeneration, waiters: [waiterID: waiter])
                    if let key { keys[key] = id }
                }
                schedule()
            }
        }, onCancel: { Task { await self.cancel(waiterID) } })
        try Task.checkCancellation()
        return result
    }

    private func remove(_ job: Job) {
        jobs.removeValue(forKey: job.id)
        if let key = job.key, keys[key] == job.id { keys.removeValue(forKey: key) }
    }

    private func cancel(_ waiterID: UUID) {
        guard let id = jobs.first(where: { $0.value.waiters[waiterID] != nil })?.key,
              var job = jobs[id], let waiter = job.waiters.removeValue(forKey: waiterID) else { return }
        waiter.continuation.resume(throwing: CancellationError())
        if job.waiters.isEmpty {
            remove(job)
            running[id]?.task.cancel()
        } else { jobs[id] = job }
        schedule()
    }

    private func schedule() {
        wake?.cancel()
        wake = nil
        wakeID = UUID()
        let now = Date()
        var nextWake: Date?
        let queued = jobs.values.filter { running[$0.id] == nil }.sorted {
            if $0.background != $1.background { return !$0.background }
            return $0.sequence < $1.sequence
        }
        for job in queued {
            var state = hosts[job.host] ?? Host()
            let active = running.values.filter { $0.host == job.host }
            let api = job.host == "api.cdnlibs.org"
            let limit = state.strikes > 0 ? 1 : (api ? 2 : 4)
            guard active.count < limit, !job.background || !active.contains(where: \.background) else { continue }
            // Foreground work reserves the first available slot for this host.
            if job.background && queued.contains(where: { $0.host == job.host && !$0.background }) { continue }
            let ready = max(state.cooldown, state.nextStart)
            if ready > now {
                nextWake = min(nextWake ?? ready, ready)
                continue
            }
            state.nextStart = now.addingTimeInterval(SmartNetworkPolicy.spacing(strikes: state.strikes, background: job.background, api: api))
            hosts[job.host] = state
            sent += 1
            let task = Task.detached(priority: job.background ? .utility : .userInitiated) {
                let result: Result<Response, Error>
                do {
                    try Task.checkCancellation()
                    result = .success(try await job.session.data(for: job.request))
                } catch { result = .failure(error) }
                await self.finish(job.id, host: job.host, result: result)
            }
            running[job.id] = Running(host: job.host, background: job.background, mutation: !SmartNetworkPolicy.safeRead(job.request), task: task)
        }
        if let nextWake {
            let id = wakeID
            let delay = max(0.01, min(60, nextWake.timeIntervalSinceNow))
            wake = Task {
                do { try await Task.sleep(nanoseconds: UInt64(delay * 1_000_000_000)) } catch { return }
                guard !Task.isCancelled else { return }
                self.timer(id)
            }
        }
    }

    private func timer(_ id: UUID) {
        guard id == wakeID else { return }
        schedule()
    }

    private func finish(_ id: UUID, host: String, result: Result<Response, Error>) {
        // Apply the cooldown *before* freeing the slot or rescheduling.
        var state = hosts[host] ?? Host()
        var limited = false
        if case .success(let response) = result, let http = response.1 as? HTTPURLResponse {
            if http.statusCode == 429 {
                limited = true
                rateLimits += 1
                let now = Date()
                if state.cooldown <= now { state.strikes = min(4, state.strikes + 1) }
                state.successes = 0
                let delay = SmartNetworkPolicy.retryAfter(http.value(forHTTPHeaderField: "Retry-After"), now: now, strikes: state.strikes)
                state.cooldown = max(state.cooldown, now.addingTimeInterval(delay))
                onLimit(host, state.cooldown)
            } else if (200..<300).contains(http.statusCode), state.cooldown <= Date() {
                state.successes += 1
                if state.successes >= 8 { state.strikes = max(0, state.strikes - 1); state.successes = 0 }
            }
        }
        hosts[host] = state
        let completed = running.removeValue(forKey: id)
        if completed?.mutation == true && host == "api.cdnlibs.org" { clearMetadataCache() }
        if var job = jobs[id] {
            if limited && job.attempts < job.maxRetries {
                job.attempts += 1
                jobs[id] = job
            } else {
                if let key = job.key, key.metadata, job.cacheGeneration == cacheGeneration,
                   !jobs.values.contains(where: { $0.host == host && !SmartNetworkPolicy.safeRead($0.request) }),
                   !running.values.contains(where: { $0.host == host && $0.mutation }),
                   let ttl = SmartNetworkPolicy.metadataTTL(job.request),
                   case .success(let response) = result, let http = response.1 as? HTTPURLResponse,
                   let freshness = SmartNetworkPolicy.freshness(http, limit: ttl, now: Date()),
                   !response.0.isEmpty, response.0.count <= 1024 * 1024 {
                    let now = Date()
                    cache[key] = Cached(response: response, expires: now.addingTimeInterval(freshness),
                                        session: job.session, accessed: now)
                    pruneCache(now: now)
                } else if let key = job.key, key.metadata, job.cacheGeneration == cacheGeneration { cache.removeValue(forKey: key) }
                remove(job)
                for waiter in job.waiters.values { waiter.continuation.resume(with: result) }
            }
        }
        schedule()
    }
}
