# Yume Mac 2.0 — Stage 01 / Foundation

Baseline: macOS main @ 6eeffb1. iOS reference: network/smart-engine-2 @ eafcfdc (not yet confirmed by successful IPA build); reader/continuous-vision @ f3fb209 was a successful IPA workflow. No iOS changes in this branch.

## Compatibility and migration contract

- Keep macOS 14+ and the existing com.example.yume.mac bundle identifier and defaults keys.
- Do not move or delete Offline, OfflineManga, ProfileLook, session.json or Documents/Yume-backup.plist in this stage. Existing downloads, profile media, favorites, login and progress keep their legacy locations. No full sync with iOS yet.
- Existing Yume backup v1 (including legacy unversioned envelopes) is still accepted; unsupported versions/corruption/path traversal are rejected. External backups require user confirmation instead of silently restoring on startup.
- Before an import, preserve the current supported settings/library snapshot at ~/Library/Application Support/Yume/Backups/Before-restore-*.plist. This is not a full copy of downloads, tokens or all profile videos. A failed checkpoint prevents restoration. Autosave must not overwrite an unknown external file. Quick-access preferences are included in new backups.
- Downloads publish a new manifest only after successful chapter and manifest writes. Missing/empty chapter files do not count as downloaded. Existing nonempty images must have an image source before reuse; failed writes or missing new ranobe illustrations cause a retryable failure, not a saved badge. A corrupt manifest is preserved instead of rebuilt silently. Full old-page integrity scan, persistent queue and storage relocation are later stages.
- CI: regression tests, Xcode/macOS build and ad-hoc package with diagnostics as Actions artifacts. Pushing ci-logs no longer re-runs build. Optional process launch check is not full UI validation.

## Acceptance checklist
1. Run bash Tests/run-foundation-tests.sh and build the branch with XcodeGen / Xcode.
2. On a real Mac, quit old Yume and copy the app data before testing. Open the new build: existing login, favorites, quick access, downloads, reader position and profile remain.
3. Put a v1 backup in Documents and launch. Confirm restore or decline; no automatic restore. Verify a checkpoint exists before restored settings are applied. Test a malformed/future backup and an unwritable checkpoint directory.
4. Save manga and ranobe, close/reopen, read offline. Simulate a disk-write failure (test directory, not actual user data); no saved badge for a failed download. Re-download a missing chapter file without deleting other entries.
5. Check successful build and basic startup in a real window. Headless launch is a limited optional smoke check.

## Next
Stage 02: integrate the current iOS SmartNetworkEngine and its regression tests into Mac, then isolate platform-dependent adapters. Retain the old port and package until branch device checks pass. No merge or release until owner verifies.
