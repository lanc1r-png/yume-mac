# Yume Mac 2.0 — Stage 02 / Smart Network

Reference: iOS `network/smart-engine-2` at eafcfdc. Stage 01 is the parent, still unverified in macOS CI when work began. No changes to iOS or main.

## Port and behavior

- Foundation-only SmartNetworkEngine, based on the iOS implementation, placed in Core as a future YumeCore component. A single actor is used by Lib JSON, native cover/static/animated images, manga page/mirror probes and offline jobs. WebKit, Kodik, AVPlayer and legacy Kino transport are not routed.
- Shared Lib API host has up to two requests, one background; independent CDN hosts up to four, one background. Foreground before background, FIFO within priority. After HTTP 429, per-host cooldown with Retry-After (seconds/date), no bypass, one retry for safe API GET. No automatic replay for mutation requests. For transient 502/503/504 a safe GET may retry once; no write replay. Already queued requests resume naturally. No forced whole-screen reload when cooldown ends.
- Duplicate safe reads coalesce for matching session, URL, headers, request policy and retry options. Explicit/session cookies excluded. Account/site headers and metadata generation isolate cache entries; mutations and auth transitions invalidate metadata. Avoid API URLCache reusing JSON across Site-Id.
- Private RAM metadata cache: 128 entries, maximum 12 MiB, per response maximum 1 MiB, 20–300s bounded by server freshness. Respect no-store/no-cache/must-revalidate and unsupported Vary. Manual refresh bypasses cached metadata; a simultaneous identical in-flight read may still be shared. Old persisted day-long Home rating snapshots are ignored (not deleted).
- Rating scan up to six sequential pages; limited fallback author probes only for compatible 4xx responses. Catalog and Home capture site for their requests. Manga reader captures site at opening, page requests carry captured referer. Existing global UI, progress and offline schema remain; full independent per-window platform state is future work.
- Offline downloads remain on disk. Failed image requests keep Stage 01 write validation; 429 does not trigger immediate mirror rotation. Other already queued jobs respect host cooldown. The native URLSession redirect target is not independently gated.
- Network diagnostics in Settings → Data → Network and requests: per host active/queue/cooldown and counters; clear API RAM cache separately from downloaded chapters. No full paths, tokens, request contents, or query text.
- Scheduler handles cancellation of awaiting callers, removes queued jobs with no subscribers and cancels unneeded active transports. Existing image decode/prefetch Task wrappers may outlive individual view lifetimes; full reader cancellation rewiring is deferred.

## Verification

Run bash Tests/run-foundation-tests.sh on macOS, then workflow build. URLProtocol tests use mock hosts; verify Retry-After, isolated accounts/sites, cache refresh/reset/no-store, duplicate GETs, cookie exclusion, queued cancellation, unrelated host during cooldown, no replay of POST. CI and device startup must pass before merge.

Manual: open Home/Catalog on different platforms, rapidly search/change tabs; no stale results or duplicate bursts. Read manga online while downloading; check 429 queue and other CDN hosts. Test refresh with old items retained; sign in/out; play video and access saved chapters offline; verify settings diagnostics. Full per-window route/progress isolation, prefetch cancellation and download queue redesign remain separate stages.
