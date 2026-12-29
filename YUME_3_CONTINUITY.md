# Yume 3.0 • 03–05 • Local data, sync and continuity

Implemented opt-in manual transfer on iOS and macOS: Settings › Backup › Yume · Между устройствами. This is the first continuity transport, not native Handoff or automatic background sync.

- YumeCore v1 typed envelope: anime episode and playback time, manga chapter and source-page/ordinal/fraction, novel chapter and logical anchor. Max 120 recent records / 512 KiB, explicit source namespace and validated single-segment slug; no credentials, download data, full provider metadata, private-source history or URL fields. Historical completion is distinct from current playback completion.
- Preserve existing defaults keys and old payload decoding. Do not silently replace unreadable stores. Before applying remote updates, flush stores and save one local atomically replaced checkpoint under Application Support/YumeContinuity/Last-before-sync.plist. This is a local recovery artifact, not a second cloud backup or an automatic rollback. Existing backup workflow is unchanged.
- Choose one file for manual export/import or a user-selected private shared folder, e.g. iCloud Drive. Use a separate device file (random UUID); coordinate access to selected files and write atomically. No new server, signing entitlement, or background task. Files are plaintext and intentionally user-controlled; never put them in a public folder. Scope hash detects different signed-in accounts but is not authentication/encryption. Legacy local history is device-wide; consent is mandatory and first exchange binds this installation to one account scope (guest included). No automatic account migration or unlink UI.
- Preview changes before explicit confirmation; re-read remote and recompute local merge on confirmation. Newer actual activity wins over greater page/time; equal timestamp divergent data is left untouched. Skip newer orphan reader positions. Import adds resume history without incrementing activity statistics. No history deletion propagation, no full library, no all-episode archive.
- After import, use Open Continue to switch to the correct source and use the native Home continue action. macOS keeps imported portable fraction/anchor metadata but existing desktop manga restore uses ordinal; precise vertical fraction and cross-layout novel anchor still need device QA/reader enhancement.

## Acceptance checklist
1. Existing backup restore and sign-in; open same account on both platforms. Close reader/player before exchange.
2. On iPhone read manga chapter; export JSON and import on Mac; inspect title/chapter and open via Home. Repeat Mac→iOS. Validate exact ordinal, iOS source-page/fraction, and fallback when layout differs.
3. Anime rewatch after completion: later rewind wins, completed flag preserved, resume current episode. Verify novel text/block/illustration anchors.
4. Choose same private folder through system pickers, publish each device, change progress, preview and confirm. Check separate device files, provider propagation, cancellation, stale preview, conflicting account, offline errors, malformed and oversized input. Verify no private titles, file paths or login data in JSON.
5. Confirm local checkpoint exists after import, previous defaults decode and existing downloads / collections / backup untouched. No release IPA/merge until later stages.

## Validation scope
SwiftPM XCTest cases cover roundtrip, size/slug/schema/scope rejection, stale updates, rewind, deterministic conflicts, rewatch and coordinated local folder writes. Apple compilation/CI and actual signed iPhone ↔ Mac test are required; this executor has no Xcode. Previous Mac foundation CI passed; iOS foundation job was cancelled before steps ran. 
