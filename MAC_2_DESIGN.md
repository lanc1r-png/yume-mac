# Mac 2.0 — 03. Design system & navigation

Stacked on `mac2/02-network`. Existing application identifier and library keys are retained.

- Native split view, resizable sidebar, four supported platforms, per-site Quick Access, direct access to downloaded books. Cmd+1–5 sections; Cmd+Option+1–4 platforms.
- Legacy movie platform is retired from navigation and preferences; old data/source code are not deleted. Stored unsupported platform values fall back to AnimeLib.
- Keep the split view alive across accent changes and platform switches; site/route identity still isolates view models using the global current site. Pending title opens after the anime platform is active.
- Toolbar search sends a catalog request even when the catalog was already visible.
- Neutral light and graphite canvas, restrained accent, no full-window noise texture. Opaque primary accent fills choose black or white contrast.
- Shared floating glass controls on macOS 26+; earlier macOS uses standard material. Increased contrast and reduced transparency use an opaque surface. Reduced motion is respected by shared hover, press, toast and horizontal-rail animations.
- Main, Settings and AppKit-hosted windows use the same appearance preferences. Actual per-screen visual refinement and reader-specific controls are later stages.

## Validation

Foundation policy tests cover supported routes, legacy platform migration (including retention of unrelated legacy data), and foreground contrast.
Recommended manual checks via Xcode: change accent while catalog/settings open; resize/collapse the sidebar; search twice while catalog selected; choose book downloads and return to anime; open an anime adaptation from manga; inspect light/dark mode, Increase Contrast, Reduce Transparency, Reduce Motion, keyboard navigation and external display. Check separate hosted windows. Verify download opening with real files in stage 09.
Existing singleton `LibSite.current` remains a limitation for independent windows showing different sites; full site-bound window isolation is outside this stage. No claim of visual or macOS build validation until CI/local Xcode verification.
