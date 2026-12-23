# Mac 2.0 — 04: Home, catalog & Universal Search

Stacked on `mac2/03-design`, porting the iOS policies from `hehe-ios@eafcfdc`.

## Desktop experience
- Home: adaptive two-column resume/daily cards, responsive popular grid, neutral canvas and refresh control. Retain the current progress, recommendations and rails.
- Catalog: sticky header, separate title query, sorting, card size, random title and filter controls. One debounced filter request; generation and explicit site guards; bounded lazy grid and an explicit page-load button.
- Filters: editable draft with Apply/Cancel, single year or inclusive range, open-ended range, recent years, validation, active count and reset. Actual query uses year_min/year_max. Out-of-range known results indicate unsupported source filtering; unknown years are not silently included. No live endpoint validation yet.
- Universal Search: toolbar action and Cmd+K, titles / authors / library / notes, scope selection. All primary sites (AnimeLib, MangaLib, RanobeLib) searched separately; HentaiLib explicit scope as in iOS. Each source publishes asynchronously, has its own error/retry and pagination. One conservative fallback query; ranking includes keyboard layout, transliteration and bounded edit distance. Notes and library-only searches stay local; no global persistent remote-result cache is added.
- Local index uses favorites, history, pinned titles and identifiable offline titles; older shared manga/Hentai manifests are not guessed by numeric ID. Notes search covers bookmark/highlight snippets and notes. If a title cannot be resolved locally, its text is still readable. Selecting a result routes to main catalog detail under the correct platform rather than creating an unscoped host window. Existing independent host windows still share global site state.
- Explicit referer for cross-site cover images. Remote titles and catalog records are filtered by site IDs when supplied by the source.

## Verification
Tests imported from the iOS branch for normalized search, keyboard layout, fuzzy matching, compound identity and year validation/query/site scope. Shell syntax can be checked locally; no Swift compiler or macOS SDK on the available Linux executor. CI and live API/UI checks remain required.

Manual QA: Cmd+K; repeated queries and wrong layout; local library and notes offline; author selection; one source error and retry; changing scope mid-request; cross-site hit when catalog already open; range / invalid years / reset / cancel; narrow and full-size window; verify actual source year filtering and search endpoints. Verify older shared download directory during stage 09.
