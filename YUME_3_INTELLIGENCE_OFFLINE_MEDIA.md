# Yume 3.0 · 09–11

- Intelligence: on-device, source-scoped ranking, existing feedback, balance / familiar / exploration modes. Neutral catalog entries are labelled as such; no AI claims. Balanced ranks prefer positive evidence and vary repeated genres; no external AI or service keys.
- Offline: common work identity, recoverable running state, disk reserve (64 MiB free before starting a chapter), bounded retry for transient server/network failures; 429 and cancellation are not retried by this policy. The iOS queue and original image files remain unchanged. Disk reserve is a preflight, not a guarantee of final chapter size.
- Reader/player: common source-page ordinal, sanitized fractional position and playback checkpoint validation; native page layouts, AVPlayer and legacy stores retained. No media-file sync or new playback providers.
- QA: run SwiftPM and existing regression runners; verify positive/neutral/hidden recommendations and genre diversification, device restart/network loss/quota and existing downloads, change iPhone/Mac width and restore source page; verify player switching, completed replay and invalid timestamps. Real device and release acceptance remain pending.

## macOS specifics
- Recommendations use metadata already available in loaded feeds and local favorites/history; no extra catalog calls. The private source is excluded from the new shelf. Feedback updates the existing personal library; hidden entries can be restored.
- Queue snapshot is local Application Support, not transported by continuity. Interrupted jobs restore queued; owner explicitly resumes after restart. Network interruption retains work, one chapter at a time; failed entries retry manually. A 32 MiB/4000-job snapshot bound prevents runaway growth; corrupt snapshots and ambiguous legacy folders remain intact. Folder ownership markers protect manga/private source collisions. Existing files are not moved or converted. Auto-eviction based merely on opening a chapter is disabled.
- Test real restart, switch site/account, change Wi-Fi/limit, retry and cancel, and verify offline data and legacy folder handling. Disk check is only a preflight; partial image files remain for retry. No final release requested.

- Pause and continue act on all of the current account's queued work; cancel and retry are source-scoped. An ambiguous legacy shared folder is not reassigned or removed; verify its ownership before further downloads. Legacy entries without a site ID retain the historical Manga default.
