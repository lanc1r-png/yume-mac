# Yume Mac 2.0 — Stage 12 / Release candidate

This is the stabilization of stages 01–08, not a feature-complete 12-stage release.
The old main branch, existing data paths and bundle ID are preserved. No iOS changes.

## Deferred at the owner's request

- **09** — redesigned download manager, persistent queue, granular delete, reliable offline reader and storage relocation to a user-selected volume (e.g. Lanc1r external SSD).
- **10** — calendar, discovery/recommendation refinements and Mac widgets.
- **11** — Yume Sync between iPhone and Mac; Supabase Free is the preferred design, not configured or implemented.

Existing offline features remain legacy and must not be presented as the completed Stage 09.

## Stabilization

- Keep macOS 14+ and com.example.yume.mac. Build 2.0 (200) is marked release candidate, given deferred features and device-specific QA.
- Bound shared decoded image cache to 256 MiB and animated cache to 64 MiB (NSCache targets, not a process RAM cap). Limit large screen-page and animated decode work; originals for save/export are untouched. Stop animated view timers when inactive and honor Reduce Motion. Scope image cache keys by provider referer. Shared image requests cancel when their last consumer disappears.
- Flush dirty reading, watch and activity progress on normal close/background/quit. Remove forced process exit timer on ordinary quit. Flush current state before a backup checkpoint; avoid overwriting imported defaults with dirty pre-import state. Debounce automatic backup attempts.
- Add pure performance-regression coverage to all previous suites.
- CI builds Release, verifies bundle metadata, arm64 and ad-hoc signature, then checks three real RootView launch routes (anime settings, manga collections, ranobe statistics) and normal quit in a disposable runner account. Only after these steps succeed does it upload the app ZIP and SHA-256 with the exact commit/build information. Published main builds use commit-based prerelease tags and do not delete the previous release before creating a new one.

## RC2 — two-page manga reader (user-requested stage 03 first)

- Four reading modes: automatic, single page, two-page spread, vertical strip. Choose in reader settings, lower toolbar mode menu, or general manga settings.
- Default spread order is right-to-left (pages 1 on the right, 2 on the left; then 3 on the right, 4 on the left). Direction changes presentation only; right arrow advances and left arrow goes back.
- Configurable gutter and optional first page on its own. Known wide/very tall images take one slot; unknown dimensions use portrait fallback. Last unpaired page is centered.
- Preserve real page IDs and positions, even when changing layout. Choose the active page through the lower range menu before using Reader Vision, comments or image export. Reader Vision continues working on one full-resolution page at a time.
- Global reading settings and title overrides are independently scoped, with backward-compatible decoding of existing custom preferences. Older mirrored per-title mode values are only used by titles with their custom settings enabled.
- New regression cases cover ordering, cover/odd pages, existing wide spreads, end card, and decoding old settings. Real two-page appearance, zooming, switching modes and restoring exact position require local Mac QA.
- Other RC2 follow-ups (window/dialog chrome, manhwa loading, player, home/title layout, full settings redesign) remain open; this is not a verified final release.

## RC2 — native window and dialog controls (stage 01)

- Stop mapping mobile navigation-toolbar hiding into hidden Mac window toolbars on root routes. Main WindowGroup restores actual AppKit close/minimize/zoom controls in windowed mode; no imitation traffic lights.
- Hosted reader/player/title windows preserve native titlebar spacing, support ordinary fullscreen, and autosave role-specific frames with display-boundary recovery. The reader's custom content no longer occupies the native titlebar.
- Route app sheets through a shared bounded-size presenter. Native attached sheets intentionally do not get fake traffic lights. Small comment and note editors have fixed title and action bars, pinned Cancel/Send/Save; prevent duplicate sends and closing mid-request. Profile crop/reset/Done, comment sorting/composition, chapter search, diagnostics and profile appearance actions are in actual content, not dependent on a window toolbar.
- Preserve explicit custom cancellation (including restoring an unsaved novel theme); Escape/Command-W use the visible cancel action on the attached sheet, not the underlying reader or player. System alerts retain their native actions. The fullscreen player behavior itself is a separate RC2 follow-up.
- Extend the existing isolated startup smoke check to require the three visible native window controls on launch routes. Manual acceptance on the Mac must still check key equivalents, nested sheets, profile crop, comments and window placement after switching displays.

## RC2 — reader follow-up from MacBook testing

- Single-page and spread modes advance directly to the next chapter on the next page turn, with no synthetic end screen. If there is no next chapter, retain the final page or spread and briefly show a notice. Vertical scroll retains its separate chapter footer and optional auto-advance.
- Save the actual final page when advancing beyond it, including an even-length final spread. The chapter transition uses the existing chapter-loading path.
- Compact matte, high-contrast reader header and footer replace image-distorting glass, retaining toolbar actions and the accent slider. Quick spread menu adds gap presets (0/4/8/16/24 pt); the existing default and per-title preference are unchanged.
- Click an unavailable page or background to reveal controls; page and chapter loading/error placeholders offer explicit menu recovery. Retry is available after failure or eight seconds of waiting, and chapter loading also offers Close. F, H (show menus) and Escape remain usable during loading; image retries respect existing request coalescing.
- Added deterministic tests for page-turn boundaries, including first/final pairs, odd chapter lengths, one-page chapters and absent next chapters. Actual build, gestures, visual contrast and network interruption recovery need Mac verification.

## RC2 — optional book binding and desktop title detail (stage 06)

- Add an optional neutral book-spine gradient for actual two-page spreads only. It occupies the gutter rather than overlaying page images, never changes their aspect ratio, and uses the shorter visible page height. Ordinary spacing is unchanged when disabled; enabling binding uses at least 6 pt and respects the selected larger gap. Default off.
- Toggle in general manga settings, in the reader's global or per-title settings (live preview), or in the quick reading-mode menu. The new optional per-title field preserves old preferences and global inheritance.
- Shared anime/manga/ranobe title detail header uses proportional posters, compact text and metadata, a content-sized primary action, and a subtle cover tint limited to the header. Main content is capped at 1120 pt, with a neutral background. Long title text wraps without overlapping actions.
- Description and tag sections use two columns when space permits, collapsing to one on narrower windows. Genre and tag links remain functional, with a reveal action for additional tags and an expand action for descriptions that actually exceed the collapsed height.
- Chapters grouped by volume and episodes adapt to one or two compact columns. Existing resume, player/reader, comments, related titles, bookmark, favorite, quick access, downloads and chapter sorting actions remain routed as before. Loading errors expose retry.
- Tests cover gutter clamping, binding's minimum width and missing old preferences. Verify the actual Swift build and UI on macOS, especially narrow/large windows, long descriptions/titles, sorting and downloads, unequal-height pages, toggle scoping, and setting persistence.

## RC2 — anime player fullscreen and controls (stage 04)

- Native fullscreen is driven by the actual player host window, including changes from the green window button. The player view remains in the same position in the SwiftUI tree and uses the existing AVPlayer or WKWebView. Native aspect-fit video has no forced stretch; web iframe remains 16:9. In fullscreen, hide the window toolbar, source footer and sidebar, then restore them on exit. Episode/quality/source selection and the comments/episodes sheet remain accessible through the fullscreen header.
- Default direct-stream playback uses a compact high-contrast bottom panel rather than AVKit's persistent floating scrubber: timeline with elapsed/total time, play/pause, ±10 seconds, volume, mute, speed and fullscreen. The timeline samples only while the panel is present, and completed scrubs use the existing progress persistence. Native AVKit controls remain selectable from the gear menu for system features such as PiP/AirPlay (subject to stream and OS support).
- Hide the app's overlay after three seconds of inactivity during direct playback; restore with pointer activity, click, H or playback keyboard commands. Keep controls available during pause, loading, buffering, network errors, slider drag and active hover over the controls. Provider web playback keeps its own controls; only the Yume fullscreen header auto-hides. No attempt is made to modify third-party controls or simulate progress.
- F toggles actual native fullscreen, Escape exits fullscreen before closing the ordinary player, Space toggles direct playback, arrows seek ±10 s or adjust volume, M mutes, H reveals menus, and double-click on the custom direct-video surface toggles fullscreen. Recovery panel includes retry, fullscreen and close actions. Existing source selection, chapter-equivalent episode progression, history, remote commands and progress storage remain in place.
- Added deterministic tests for hide timing, interaction and invalid time/duration. Actual interaction, fullscreen animation, PiP/AirPlay eligibility and provider controls require local macOS verification.

## RC2 — Mac home dashboard (stage 05)

- The actual available detail pane determines the layout; the page caps at 1320 pt on wide displays. Paired, equal-height resume / daily-pick cards become a vertical stack on smaller windows. A calm neutral surface, localized accent and proportional real cover images replace the large saturated blurred backgrounds. Native sidebar and existing platform routing remain unchanged.
- Resume shows real episode time, chapter/page position or reading percentage, with per-site history and the current position refreshed when the Mac window regains focus. Other history items use compact one-to-three-column cards with individual removal, a Show All action (up to the existing store limit), and confirmed clear-history in the header menu. No history or saved progress is migrated or removed.
- Fresh releases and new titles use aligned responsive poster rows (up to seven columns) with a direct route to their full catalog. Popular and highest-rated sections use compact five-item ranking lists, side-by-side on wide windows and stacked on narrow ones. All catalog links, title navigation, context menu actions, favorites indicators, hidden-from-recommendation exclusions and the existing daily-pick logic remain intact.
- Align speculative cover sizes with displayed cards and limit prefetch to the initial visible row / rankings. Only visible fresh cards request additional chapter/episode metadata, using the captured platform. Partial feed failures retain loaded data and offer retry; no full-screen blocking loader when one feed arrives.
- The pure layout policy tests narrow/wide/capped widths, no horizontal overflow, and progress/page clamping. Actual visual inspection and window resizing on macOS, especially very long titles and restoring positions after reader/player closure, remain manual checks.

## RC2 — Vertical webtoon reader (stage 02)
 
- Vertical mode has a separate full-source quality decode/cache path; no artificial upscaling or Lanczos sharpening. Long strips preserve up to 32768 pixels on the long side within a 96 MiB decoded-image budget and a 4096-pixel width ceiling. Very large or low-resolution originals still have unavoidable limitations. Render decoded strips as contiguous 2048-pixel-high slices to avoid giant single display textures; keep speculative high-quality decoding to two pages.
- A centered adjustable reading column defaults to 760 points, with width controls, presets and a trackpad magnification gesture. Changes keep the current page and attempt to preserve the reading line. The selected width is stored globally, separate from the manga spread preferences.
- Up/Down, Space/Shift-Space, PageUp/PageDown and visible vertical buttons move by 88% of a viewport, including inside tall images. At the real bottom, another forward action opens the next chapter, or shows a final-chapter notice; no extra interstitial card. Ordinary single and double pages retain their horizontal navigation.
- Tests cover sizing, decode limits, overlap, chapter boundaries and zoom anchoring. Verify actual scroll/trackpad handling, rendering clarity, memory and position on MacBook with real webtoons; CI smoke does not exercise these interactions.

## RC2 — Settings and true player fullscreen (stage 07 + stage 04 follow-up)

- The player window no longer hosts a NavigationStack or a SwiftUI toolbar. In native fullscreen the same AVPlayerView/WKWebView stays in place, the video surface extends across container safe areas, and ordinary inspector/source rows are removed. A small transient tools capsule instead of a title ribbon gives access to episodes, sources, quality, comments and exit. Native chrome is captured for this window only and restored after leaving fullscreen. Video retains its aspect ratio; black letterboxing on a mismatched display is intentional.
- Settings now use nine independently accessible categories with search, compact category navigation for narrow widths, neutral grouped rows and platform-appropriate native controls. Both the main-window settings and Cmd+, use the same view. All original storage keys and actions remain; manga spreads/gutter/counter, webtoon width and speed, novel column/font/spacing and player AVKit/hide-delay use their actual persisted reader/player preferences. Global settings stay available even when browsing another platform, title-level manga preferences still take precedence. Existing anime.player preferences are included in backup allowlist. Restoring a backup requires confirmation.
- Tests exercise fullscreen layout during transitions, control-hide timing, category search and narrow layout. No manual screen playback or visual validation is claimed before on-device acceptance. Backups and downloads retain existing storage and are not migrated by this update.

## Install after the required CI checks succeed

Download the **Yume-Mac-2.0-RC** Actions artifact on this branch. Unzip the artifact, verify the SHA-256 if desired, then extract Yume-Mac-2.0-RC.zip. Quit the old Yume before launching/testing the new app. Keep a copy of the previous app and independent copies of application data (including Downloads, backup, profile media, and login/session data as applicable) before replacing it. The RC keeps the original bundle ID to avoid splitting existing settings; it is ad-hoc signed, not Developer ID signed or notarized. macOS may require explicit approval for an app obtained outside the App Store; do not disable Gatekeeper globally.

## Manual acceptance on MacBook Air (not covered by the smoke test)

- Startup from fresh install and upgrade without loss of library, login, bookmarks, downloads or position.
- Sidebar, all platform switches, catalog filters, universal search, collections, profile, keyboard shortcuts, dark/light and Reduce Motion.
- Manga vertical and horizontal modes; last position & chapter transitions; comments; magnifier/panel/bubble vision and image export; close/reopen.
- Novel selection and highlights, page changes on resize, scroll/paged position, chapter switch and reopen.
- Anime direct/web playback, quality switch, resume, network recovery, fullscreen, PiP/AirPlay eligibility and multiwindow close.
- Existing downloaded chapters and backup restore from a copy of test data; never test destructive flows with sole copy of user data.
- Real-world memory/CPU/energy profiling on user's Mac (no performance benchmark is claimed).
- Gatekeeper, clean quit, no crash logs. Do not mark the RC production-validated until these checks pass.

CI smoke tests do not exercise external services, streaming, real-user data migration or actual desktop interaction. This branch is a draft PR; main is not merged or published by this work.

## RC2 — final hardening and acceptance (stage 08)

- Webtoon chapter end now requires the visible, decoded final source image, not just the temporary estimated scroll-document bottom. Auto-scroll readiness follows mounted pages as well as the cache. Forward scrolling uses normalized top-origin coordinates; the last page is persisted before completion. Speculative prefetch builds only a bounded window, not the entire chapter.
- Reader regression tests cover incomplete final images, nonvisible frames, native scroll orientation and short documents. Isolated launch QA additionally opens the actual playback, manga, novel and appearance settings sections, checks an in-memory 20,000-pixel-tall synthetic image and tests player native-window chrome hide/restore. These are not real fullscreen Space, streaming or live webtoon interaction tests.
- Local release build: quit the previous app, update this branch with a fast-forward pull, then run `bash ci/build-local.sh --open`. The script runs foundation suites, generates the project, compiles Release, validates and ad-hoc signs the app before launching. It does not overwrite the installed app or clear data. Omit `--open` to build without launching.
- Final manual gate: test manga spreads in both directions and chapter boundaries; test a slow/missing last page and recovery; verify native-resolution webtoon zoom, down/up keys and resume; enter and exit video fullscreen with F/Escape and the green window button without resetting playback; check settings persistence after relaunch and main-window resizing. Preserve real account data and test destructive actions only on copies.
- Deferred: cross-device synchronization (Supabase or another selected provider), additional download/storage improvements, widgets and any follow-up performance profiling. Not part of this stabilization gate. No production publication or merge into main until manual approval.

## Startup and backup responsiveness hotfix

- Startup checks a possible external backup once per process, after first render, off the main actor. Lifecycle flags never acquire the backup I/O lock. Declining restoration archives the original external file before allowing subsequent automatic updates; if archival fails, the external source remains protected.
- Restore confirmation and manual backup/share prepare asynchronously. Restore flushes current models, archives both current data and incoming bytes before importing, shows progress, and prevents normal quit during the import. Existing format and storage locations remain. CI launch smoke still uses an isolated environment and bypasses real user backups; foundation tests cover the lifecycle gate and checkpoint preservation.
- Manually test a normal cold launch, a large/externally copied plist, decline, relaunch, and restore only from test copies. No actual user backup is modified during development; the macOS hang is not considered reproduced until on-device verification.
