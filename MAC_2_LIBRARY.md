# Mac 2.0 — 05. Local library, profile and activity

Stacked on `mac2/04-discovery`. Ported the iOS library rule and personal-record schema from `hehe-ios@eafcfdc`. New key `fav.library.v2` uses the existing backup allowlist (`fav.`); no existing favorite, history, status or account keys are dropped.

## Changes
- Native sidebar destinations Collections (Cmd+6) and Statistics (Cmd+7), accessible as a guest. Stable IDs 0–5 unchanged.
- Favorites: text/tag filtering, grid/list toggle, pinned controls, explicit "Без статуса" category, refresh, result context menu and correct handling of repeated profile filter requests.
- Local collections: manual folders with permanent membership IDs and smart filters for title, genres/tags, personal tags, status, release years, rating, offline/new/repeat. Five presets (offline and near-end for books). Known metadata only; missing information is not fabricated.
- Native selection via Cmd/Shift-click in the collection manager; batch local status, tag additions and membership changes. Delete collection leaves favorites, progress and personal data intact. Removing a favorite does not erase its private metadata/membership ID; if favorite is added again, manual collection membership returns.
- Personal editor on title pages and in library: rating 1–10, custom tags, repeat flag and recommendation opt-out. Selecting a manual collection explicitly also adds the title to local favorites. Main page daily/popular/top recommendations respect opt-out; updates/catalog/favorites do not hide the title. Universal Search includes tags in local index.
- Collection storage is site-qualified, atomic at snapshot level and refuses to overwrite malformed stored data. Manga/Hentai read keys differ; old shared download manifest matches require explicit unambiguous site IDs or known non-conflicting slug and a non-empty chapter file.
- Favorites refresh uses explicit site context; a partial/duplicated/truncated site list cannot remove existing favorites, and account identity is checked before applying. Manual collection members survive remote list removals. Local statuses do not imply upload to remote site.
- Profile: neutral background, compact art/header, reduced motion and local library access with/without login. Stats: Swift Charts 7/30/90 days, selected day, accessible bars, distinct cumulative manga/Hentai/ranobe totals; preserves old activity keys and honest semantics (no new time tracking).
- Existing separate hosted detail windows retain global site limitations, and live synchronization across devices is a later stage.

## Validation
Ported and expanded policy tests: smart rules, presets, missing fields, platform-scoped keys, read-key separation, bounded name/tags, safe legacy offline ownership and Codable roundtrip. Shell syntax check only on Linux; Mac SwiftUI compilation, Swift tests and actual API behavior need CI/Xcode. Manual QA: create/edit/remove ordinary and smart collections; cancel draft; multi-select across filters; title personal edit from a book and anime; hide recommendation; duplicate IDs across platforms; offline manifest ambiguity; guest profile; chart periods; backup and restore, and ensure manual collection stars/ratings survive a restart and an incomplete server response. Verify large libraries and external disk handling in later stages.
