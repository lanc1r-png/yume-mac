# Yume Mac 2.0 — Stage 08: anime and novels

## Anime
- One AVPlayerView in the episode window, native volume/scrubber/media-selection controls and PiP eligibility. Fullscreen is the actual macOS window (F), not a second player.
- The iOS AnimePlaybackPolicy is reused for distinct public URLs first, then compatibility header fallbacks; this is favorable to receiver compatibility but AirPlay is not verified on Mac. Source/quality selection prefers a previous quality when available; otherwise highest resolution up to 1080p. A failed native source can retry alternative servers; Kodik direct failure returns to the provider's WebKit view.
- Resume after item readiness; guard time/status/end/network callbacks by active item/episode, cancel replaced resolver tasks, stop on window close. Completed status remains sticky on rewatch. Speed, mute, ±10s, media keys, episode navigation, and a responsive episode/comments inspector.
- Web providers retain own controls; update progress only from reported finite video time, not merely time spent on the screen. Short embedded clips are ignored; providers may not expose reliable video position and automatic web resume/next is not promised. AVKit offers embedded audio/subtitle tracks; external subtitle ingestion is not implemented.

## Novels
- Debounced, cancellable TextKit pagination and UTF-16 source offsets preserve reading location across window/font changes; image pages carry their original block IDs. Existing position records decode with the optional new field. Scroll mode uses actual visible block geometry and can exchange position with page mode.
- Native selectable NSTextView in paged mode: select text, right-click for highlight/note; native copy. Scroll text selectable. Configurable column width, three desktop page transitions with Reduce Motion, keyboard page navigation, F fullscreen, C reader chrome.
- Lock API/site, history and bookmarks to the reader's initial site; cancel stale chapter results. Flush reading position on chapter change/close.

## Verification
Tests/run-foundation-tests.sh adds the iOS AnimePlaybackPolicyTests, DesktopPlaybackPolicyTests and DesktopNovelPolicyTests. Manual Mac QA: play/pause, source switch during initial buffering, seek/quality switch, end/next, disconnected network, resize/fullscreen/PiP; test long chapter + image, vary font and width, switch layout, open saved position, select and highlight, close/reopen; check Reduce Motion and keyboard focus. Actual AVKit stream compatibility and performance depend on provider/device.
