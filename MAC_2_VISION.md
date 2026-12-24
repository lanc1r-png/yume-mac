# Mac 2.0 — Reader Vision (07)

Base: mac2/06-reader, including the follow-up fix for DesktopReaderPolicy's CI compilation error. iOS reference: hehe-ios eafcfdcaa8f83d21cfe370109dca79a072c6e087.

## Native workspace
The reader toolbar's Reader Vision menu opens one continuous chapter-local workspace (not one modal sheet per page), with a native adaptive source canvas and an independent enlarged preview. Wide windows place them side by side; narrow windows stack them. Escape returns to the reader and restores the actual source page. Moving between pages updates the saved reading position; underlying keyboard commands and auto-scroll are disabled while Vision is open.

- **Magnifier:** the sample follows mouse/trackpad hover in the actual image frame. Scrolling changes the frame, so the preview follows the image under the stationary pointer. Zoom 1.5–5×. The enlarged image is rendered in a separate clipped preview, avoiding a displaced lens obscuring the source.
- **Smart Bubble 2.0:** Apple Vision locally detects text rectangles; the existing iOS bounded contour search tries to isolate the selected speech balloon. An exact manual drag-box remains available for dark/irregular speech bubbles or missed contours. No dimming overlay, no OCR strings, no external upload, no translation. Arrow keys/pages move without closing the mode.
- **Panel reading:** existing iOS grayscale gutter/continuity algorithm, numbered source rectangles and an enlarged crop. Manga defaults right-to-left, strip layouts left-to-right, with an explicit switch. Right arrow always advances through the numbered order; crossing a page selects the first/last frame as appropriate. Manual add/delete/merge/reset corrections are retained for the chapter-local session. Heuristic fallback is labeled; detection on arbitrary art is not guaranteed.
- **Source export:** the toolbar or Vision save button retrieves actual local-file/CDN bytes in preferred server order, validates image metadata, and passes the original compressed resource to the Mac file exporter. No screenshot, JPEG conversion, sharpening or downsampling. If a preferred original mirror is unavailable the next available source may already be compressed; no claim that all CDN mirrors serve identical quality.

## Performance and safety
Original-page requests share the existing RequestGate/session cache. A 96 MiB compressed-resource limit and a bounded detail decode (up to 8 Mpx/8192 on a side) constrain memory. Analysis and balloon flood fill run off the UI thread, only the current additional Vision preview remains decoded, and revision/cancellation checks drop stale results. A cached rendered page can serve as a labeled fallback when original bytes are unavailable. The crop is only a preview; saved exports are always full original resource bytes. The pointer preview does not attempt automated semantic text snapping in magnifier mode.

## Tests
Ported the iOS Vision and magnifier policy regression suites and added Mac viewport/crop and original-byte validation tests to Tests/run-foundation-tests.sh. Local Linux host lacks Swift and macOS SDK; GitHub Actions must compile and exercise the code. Step-by-step Mac acceptance: hover while scrolling a long strip; click a bubble near an edge, manually correct a missed one and move across pages; test RTL overlapping frames and corrections; verify fast A→B→A navigation; close Vision and reopen the same page; export PNG/JPEG/WebP if served, open the exact file; try offline and rate limiting; test window resizing and VoiceOver, Reduce Motion, keyboard and trackpad. Do not merge before CI and runtime verification.

Next: stage 08, native anime/player and novel reader.
