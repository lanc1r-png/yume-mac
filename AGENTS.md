# Yume Mac — ecosystem 3.0 handoff

Keep native macOS design and bundle ID; do not merge to main or delete user data without owner approval. Do not claim green CI or real-device acceptance without evidence. Current branch ecosystem3/00-02-foundation, based on mac2/12-release @ fcbb12b11e0e334ce37da71b6c47045dddcd4545. On 2026-12-29 integrated shared YumeCore (iOS commit ce42bffa2bb334b405ddfb0ca6d255f1e86c1b89) into Yume/Player/Progress.swift and project.yml, retained local storage, stopped historical progress pruning and protected undecodable progress. See YUME_3_FOUNDATION.md. Base workflow 51591689102 build cancelled; new workflow/device acceptance pending. Next stage 03 after owner approval. Local build: bash ci/build-local.sh (use --open only when desired).

- Extracted shared SmartNetworkPolicy unchanged; standalone regression runner checks source blob integrity before compiling. No changes to transport or rate-limit behavior. CI pending.

- 2026-12-29: ecosystem3/03-05-continuity pins shared YumeCore at e9055f4f8cf144d8fe8da03d607ae26c00d00243. Manual, explicitly confirmed progress exchange, legacy storage protection and local checkpoint, existing dashboard continuation, rewatch semantics. See YUME_3_CONTINUITY.md for limitations and QA. No merge or final release. CI pending.

- 2026-12-29: ecosystem3/06-08-auto-library-continuity adds opt-in persistent-folder active sync, typed shared library ledger, explicit deletions, chapter-open set, Home resume and source-image/text anchor improvements. CloudKit not configured, actual signed preflight documented; CI/device acceptance pending. See YUME_3_ECOSYSTEM.md. No merge/final release.

- Shared package revision for this branch: 12ed7322e9979ccece9a9ab36468008d6e7ef8e2.

- 2026-12-29: ecosystem3/09-11-intelligence-offline-engines uses shared discovery, offline-work and media-continuity policies. Native Home discovery shelf, bounded persistent local chapter queue (explicit restart resume, source and account scoped), quota pause without automatic deletion, shared player/reader rules. No file migration or remote media sync. CI/device validation pending; no merge or release.

- Shared package revision for this branch: 805c2e13ca45beec186410c82dd4e5199d1ed119.

- 2026-12-29: ecosystem3/12-design: shared semantic tokens from iOS revision bad34ed3fd36a66094f62e146a68747e6f38372b. Native split navigation retained; responsive discovery grid, unified neutral content surfaces, readable selected Settings rows, catalog/profile refinements and native macOS 26 media glass with opaque fallback. No reader geometry, media logic, data, merge or release changes. CI/visual acceptance pending. See YUME_3_DESIGN.md.

- 2026-12-29 · ecosystem3/13-connect: separate opt-in Connect publisher, validated and confirmed local resume routes. Shared contract pinned to Stage 13 iOS commit; Nino reads a limited folder projection. No server, auto push, remote library writes, signing changes or final merge. See YUME_3_CONNECT.md; device and CI verification pending.

- Stage 13 shared package revision: 22794f98445f0f14eb7194cfb4d6f943f1cc3a46.

- 2026-12-29 · ecosystem3/14-hub: new searchable native Ecosystem Hub, common observed status and device-file metadata, diagnostics and local Documents fallback. Existing native sync/backup formats and signing retained. Shared package pin Stage 14; see YUME_3_HUB.md. No live bridge deployment, merge or final release. Stage 13 Mac CI passed; Stage 14 CI/device QA pending.

- Stage 14 shared package pin: 7ce151e592a732e5213129845a8a69264d40c218.

- 2026-12-29 · Stage 15 ecosystem3/15-beta based on #16. Pin project.yml to c23e9a689c5051d1c6da97ed8767ab921abaa1fb with Connect quiet refresh and device cap. Version 3.0 build 300 checked in ci/package-mac.sh and matching workflow artifact names. Native build, launch smoke and device handoff to verify. No main merge.
