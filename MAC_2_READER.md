# Mac 2.0 — Desktop Reader Engine 2.1 (06)

Base: mac2/05-library. iOS reference: hehe-ios eafcfdcaa8f83d21cfe370109dca79a072c6e087 (reading position, image fetch, gesture and resource policies). The SwiftUI/AppKit implementation is native to Mac; no UIKit page controllers.

## Changes
- Track the visible page using geometry in the strip viewport, not LazyVStack realization. Restore by source ID/number/path, falling back to a clamped legacy index. A terminal card is never saved as a page. Strip restoration is page-level (not intra-image offset).
- Reset chapter state on navigation, ignore obsolete network results, and mark history/read only after successful page-list loading. Preserve legacy ReadPos JSON with an optional ID field.
- Pass the original site through history, progress, comments and view tracking, with independent per-site title preferences. Old unscoped title settings are left intact; new scoped settings start with global defaults to avoid applying one platform's settings to another.
- Show a single comments button in the compact lower toolbar, load comments on demand, and retain an optional Liquid Glass page counter when chrome is hidden.
- Native page transitions: slide, fade, 3D leaf rotation (book-style, not a physical curl), including width-fit mode. Reduced Motion bypasses page transitions. Arrow keys, Space/Shift+Space, PageUp/PageDown, Home/End, Cmd+arrows, F/Escape; horizontal trackpad gesture only when unzoomed in fit-to-window image view. Cmd+wheel and double-click zoom remain separate.
- Per-window target image width, quantized on resize, cache keys scoped by referer/width. Current + three forward + one back decode window, bounded speculative disk warming, smaller window on expensive connections. Stop blocking Range probes and repeated full CDN rounds. Release long-strip view-held images after disappearance. Do not autoscroll over missing pages or inactive windows.
- Offline use retains existing storage format and validates the title/site metadata before reuse; legacy Hentai entries without site identity cannot be safely matched. Full download migration is stage 09.

## Validation
Added pure policy regression tests to Tests/run-foundation-tests.sh. Local Linux workspace lacks Swift/Xcode/macOS SDK: verify Swift compilation, tests and runtime behavior in macOS CI / on the Mac before merging.

Manual acceptance: switch manga/manhwa/Hentai windows; restore a mid-chapter page and move to next chapter (slider starts at 1); scroll a long strip and seek via the slider; toggle fit/width and transitions; test pinch, Cmd+wheel, click, trackpad and keys; drag-resize and switch displays; slow/offline CDN including Hentai 404 and 429; block auto-scroll on a failed page; sheet and Fullscreen behavior; check memory and request rates. No measured improvement or live Hentai CDN resolution claimed.

Stage 07: Reader Vision (smart magnifier, bubbles, panels, original-quality current-page export).
