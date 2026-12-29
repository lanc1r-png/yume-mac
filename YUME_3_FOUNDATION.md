# Yume 3.0 — stages 00–02 (foundation)
## 00 — audited base
- iOS: library2/08-backup-final @ d4a1344ab9406c124c89f60af3a39062531ad467; push CI 52263187920 success. This is a fast-forward of stabilization/08-release by 40 commits and includes Design 2, Settings 2.1, Reader Comments, Library & Discovery 2 and its backup changes. Do not start from the older stabilization base.
- Mac: mac2/12-release @ fcbb12b11e0e334ce37da71b6c47045dddcd4545; push CI 51591689102 build cancelled, not a compile failure diagnosis. Physical acceptance pending.
- Android deferred. Original bundle IDs, preference keys, source-specific library keys, downloaded media, manifests and existing backup formats remain unchanged.
## 01 — targeted stability
- Chapter-wide comment pagination no longer marks the list exhausted on a transient error. Keep previous comments, stop automatic batch loops on error or cancellation, allow explicit retry. Existing source-page cache, waiter and chapter generations retained.
- Video progress: retain earlier completion during rewatch, clamp position to known duration, avoid overflow/NaN time labels, preserve older positions, block overwrites on unreadable progress until explicit history reset. Existing iOS revision-gated background encoding retained.
- Offline integrity, smart downloads and backup archive fixes are inherited from the verified latest iOS base, not reimplemented. Widget entitlement, real provider responses, exact reproduction of residual download/comment and launch issues require device validation.
## 02 — first shared module
- Root Swift package YumeCore, Foundation-only, portable WatchProgress model and update/time policy. Mac pins the same repository commit via XcodeGen; iOS consumes local package. Existing progress.v1 JSON remains readable (optional everFinished); no migration or remote transfer.
- Scope intentionally limited to progress; network, reader, library and other shared modules are follow-up work. CloudKit/Handoff not enabled or assumed supported.
## Acceptance
- Existing iOS regression runner plus SwiftPM XCTest; new cases for legacy JSON, rewatch, invalid numbers and corrupt storage. Check XcodeGen and full build on CI. No local Swift/Xcode available.
- On actual iPhone/Mac, use independent backups; test rewatch, backward seeks, old resume, comments first/later batch under network failure and retry, offline files and restore. Verify widgets with actual signing profiles. Never remove working installations to test.
- No production merge or release. Next: Stage 03 storage after owner accepts this increment.

## Mac integration
- The package is pinned at d39112908676aafa84de2996780462b50f5a1b66. No dependency on a moving branch. This is the same WatchProgress model that iOS builds locally. XcodeGen resolves the public package; package-level tests live in iOS CI. The existing Mac core suites and existing release smoke workflow remain active.
- Mac maintains its prior synchronous progress flush and restore guard. The original ad-hoc signing and bundle ID are unchanged. Mac build is not confirmed until the new workflow completes.
