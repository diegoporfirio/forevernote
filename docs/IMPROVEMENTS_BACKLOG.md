# ForeverNote 0.22.5+31 — Audit improvement backlog

> **Historical snapshot (superseded).** Written against 0.22.5+31; several
> referenced paths (`lib/services/attachments/…`, `lib/features/sync/…`) no
> longer exist after refactors, and most items have since been implemented.
> Kept for provenance only — see `docs/SECURITY_AUDIT.md` and the changelog
> for the current state.

Tracking document for the read-only audit of ForeverNote **0.22.5+31**.
Every item is initially **unchecked / pending**; mark the checkbox and the
progress log as work lands. Line references come from the audited revision and
may drift as the code changes.

**Audit verdict:** do not ship 0.22.5+31 as a stable release. There is 1 P0
privacy issue, several P1 data-loss/corruption risks, and release/platform
blockers. The audit was static/read-only: no files were changed, no builds or
Flutter tests were run. The FTS `AND`/`OR`/`NOT` failure was additionally
reproduced in in-memory SQLite.

## Status legend

- `[ ]` Pending
- `[~]` In progress
- `[x]` Done (code + tests + checks below)
- `[-]` Accepted risk / won't fix (record justification)

Definition of done for every checked item (see `AGENTS.md`):

1. Implementation covers the main path and relevant error paths.
2. Unit/widget tests added or updated (fault injection/concurrency where the
   audit asks for it); all tests pass.
3. `fvm dart format --set-exit-if-changed lib test integration_test`,
   `fvm flutter analyze --no-pub`, and `fvm flutter test --no-pub` pass.
4. `fvm flutter pub outdated` reviewed for any dependency change.
5. Progress log updated with date, files, tests, and commit/PR.

## Progress summary

| Area | Total | Done | Pending |
|---|---:|---:|---:|
| P0 | 1 | 1 | 0 |
| P1 | 15 | 15 | 0 |
| P2 | 19 | 19 | 0 |
| P3 | 6 | 6 | 0 |
| Structural improvements | 5 | 5 | 0 |
| New features | 10 | 9 | 1 |

Last updated: 2026-12-19 (P1/P2/P3 and all structural items complete; F-1..F-9 complete; F-10 deferred post-audit; validation documented).

---

## P0 — Immediate blocker

- [x] **P0-1 — Delete-all can race with sync and reintroduce deleted data**
  - Evidence: `lib/services/maintenance/delete_all_data_service.dart:30-52`,
    `lib/features/backup/backup_controller.dart:248-395`,
    `lib/features/settings/delete_all_data_dialog.dart:49-66`,
    `lib/services/reminders/local_notification_scheduler.dart:85-115`.
  - Race: sync downloads snapshot → delete-all wipes Drive, DB, metadata and
    keys → old sync merges into empty DB → recreates snapshots/deltas on Drive;
    on native, reintroduced data may remain after keys are gone.
  - Required fix:
    - Exclusive mutex between sync, restore and delete-all.
    - Global `deleting` state blocking new operations.
    - Cancel timers/debounces and wait for active sync.
    - Cancel scheduled notifications (currently survive delete-all).
    - Final verification that DB and Drive are empty.
  - Required test: pause sync after download with a `Completer`, run
    delete-all, then release the old sync. Assert no merge, no upload, no
    notification, and no residual data.

## P1 — High priority

- [x] **P1-01 — Encrypted snippets remain readable in history and new backups**
  - Evidence: `lib/features/notes/encrypted_text_embed.dart:165-170`,
    `lib/data/app_database.dart:788-805`,
    `lib/features/notes/note_history_dialog.dart:65-76,108-114`,
    `lib/services/backup/snapshot_document.dart:243-253`.
  - Problem: encrypting "secret" leaves the immediately previous version with
    the plaintext; history and new backups include it.
  - Fix: atomic encryption operation that does not save the plaintext version,
    and sanitize/invalidate affected history and recovery points. UI must warn
    that old backups may still contain the text and offer deletion.
  - Required test: encrypt through the real editor, save, open history, and
    decrypt a backup created afterwards; search every payload for the secret.

- [x] **P1-02 — Cross-vault restore is not atomic and can expose the previous vault**
  - Evidence: `lib/features/backup/backup_controller.dart:724-780`,
    `lib/services/backup/snapshot_document.dart:364-388`.
  - Problems:
    - Native `adoptVault` changes session/metadata before restore; failure in
      schema/insert leaves DB on vault A while session points to B.
    - Recovery points from vault A are not deleted; with only vault B's
      password, a recovery point containing vault A data can be restored.
    - `_publishManifestAfterRestore` can publish B's manifest in the current
      Drive folder without confirming remote content doesn't belong to A.
  - Fix: staging in a separate DB, full validation before adoption, atomic
    swap of DB/metadata. Recovery points must not cross vaults. Ideally remote
    folders are segregated by `vaultId`.
  - Required tests: successful A→B restore, future schema and mid-restore
    failure; verify DB, session, metadata, cache, recovery points and manifest.

- [x] **P1-03 — Authentic delta can be restored as a full snapshot and delete data**
  - Evidence: `lib/services/backup/snapshot_document.dart:273-352`,
    `lib/features/backup/backup_controller.dart:487-516`,
    `lib/services/backup/snapshot_file.dart:47-66`,
    `lib/features/backup/backup_controller.dart:724-765`.
  - Problem: deltas and snapshots share the same format; `SnapshotFile.seal`
    has no authenticated purpose. AES-GCM proves integrity, not "delta" vs
    "full snapshot". Importing a valid delta as backup erases notes absent from
    it.
  - Fix: authenticated `documentKind` and preferably distinct AAD for snapshot
    and delta. Reject delta in full restore and snapshot in incremental path
    before any mutation.

- [x] **P1-04 — Manifest does not prevent replay of an old valid snapshot**
  - Evidence: `lib/services/sync/sync_manifest.dart:11-37`,
    `lib/features/backup/backup_controller.dart:398-451`.
  - Problem: manifest has sequence/counts but does not bind artifact ID/hash.
    A malicious provider can keep the current manifest and swap the snapshot
    for an old valid ciphertext from the same vault; individual file auth still
    passes, breaking the declared rollback threat model.
  - Fix: versioned manifest with ID, SHA-256, purpose and sequence of accepted
    snapshots/deltas; validate everything before recovery point or merge.
  - Required test: replace a snapshot with another valid ciphertext keeping the
    manifest; sync must abort with no local changes.

- [x] **P1-05 — Secure storage read failure can replace the DB key**
  - Evidence: `lib/data/database_key_store.dart:63-99`, legacy fallback copy at
    `lib/data/database_key_store.dart:102-111`.
  - Problem: a `secure.read` exception is treated as missing key; if the next
    write succeeds, a new key overwrites the existing one and the previous
    SQLCipher DB no longer opens even with the correct vault password.
  - Fix: read failure must abort. Generate a key only after a successful read
    explicitly returns "absent". Also remove the old fallback copy after
    migrating it to secure storage.
  - Required test: "read fails, write would succeed" must neither generate nor
    persist a key.

- [x] **P1-06 — Sync does not converge in real scenarios**
  - [x] **P1-06a — Metadata and attachments**
    - Evidence: `lib/services/sync/snapshot_merge_service.dart:250-405,680-705`.
    - Baseline primarily tracks title/content; isolated changes to notebook,
      pinned, trash, tags or attachments may not apply the remote version.
    - Test: build baseline A/B and change each field separately.
  - [x] **P1-06b — Revision 1 replay**
    - Evidence: `snapshot_merge_service.dart:273-297`.
    - Guard requires `remoteNote.revision > 1`; v1 → v2 → replay v1 can restore
      old content without conflict. Current test only covers revisions 2 and 3.
  - [x] **P1-06c — Tomstones omitted on receiving device**
    - Evidence: `lib/services/backup/snapshot_document.dart:103-129`,
      `snapshot_merge_service.dart:227-247`.
    - If A deletes, B receives tombstone and keeps note in trash, B's next
      snapshot treats the note as "alive" and omits the tombstone; a third
      device can re-import deleted note/reminders.
    - Required test: mandatory three-device scenario.
  - [x] **P1-06d — Non-atomic deletions and mappings**
    - Evidence: `lib/data/app_database.dart:536-541,974-997`.
    - `deleteNotePermanently` deletes before writing tombstone, outside a
      transaction; cascade deletes reminders without clearing SyncIds;
      `emptyTrash` is transactional but also leaves orphan mappings. Mid-way
      failure can resurrect/duplicate identities.
    - Fix: one transaction covering IDs, deletions, tombstones and mappings,
      including reminders before the cascade.
  - [x] **P1-06e — Inconsistent capture**
    - Evidence: `lib/services/backup/snapshot_document.dart:103-116`.
    - Notes, attachments and reminders are read separately; a write between
      queries can yield attachment without note or omit related rows.
    - Fix: capture inside one SQLite transaction with a consistent view.

- [x] **P1-07 — Autosave loops forever when the database fails**
  - Evidence: `lib/features/notes/note_editor.dart:288-301,408-429`.
  - Problem: `_persist()` catches the error and restores `_lastSavedContent`;
    the editor still differs so `_save()` retries immediately with no limit or
    backoff. Causes repeated writes, inconsistent save state, manual sync may
    await `_save()` indefinitely, CPU/battery drain on full/closed/locked DB.
  - Fix: stop the loop after an error, keep dirty state, offer explicit retry
    or backoff.
  - Test: transient and persistent DB failure; finite attempts and text
    preserved.

- [x] **P1-08 — Resolving a conflict can discard unsaved typing**
  - Evidence: `lib/features/notes/note_conflict_banner.dart:71-79,123-153`,
    `lib/features/notes/note_editor.dart:247-253,320-324`.
  - Problem: "Keep current" and restore-conflict reload the editor without
    flushing autosave; typing and acting within the 650 ms window rebuilds the
    controller from the old DB version.
  - Fix: save before any conflict action, or block those actions while changes
    are pending.

- [x] **P1-09 — Regenerating recovery key can invalidate the old one without showing the new**
  - Evidence: `lib/features/settings/settings_screen.dart:629-645,801-812`,
    `lib/security/vault_controller.dart:369-391`.
  - Problem: closing the dialog during the async operation can persist new
    metadata after the State is unmounted, so the new key is never shown.
  - Fix: `PopScope` blocking exit during regeneration and until confirmation
    that the new key was stored. User must always have access to the active
    recovery key before committing the change.

- [x] **P1-10 — App can create backups/recovery points it cannot open itself**
  - Evidence: `lib/services/backup/snapshot_file.dart:47-77,129-141`,
    `lib/services/backup/recovery_point_service.dart:18-28,31-37`.
  - Problem: write is unlimited while read decompression is capped at 512 MiB;
    Base64 attachments and duplicated versions in history can produce a valid
    file the app later rejects. An unreadable recovery point can still prune a
    valid older one.
  - Fix: validate decompressed size before publish/insert/prune; offer
    streaming/chunks. Make the limit injectable to test `limit-1`, `limit`,
    `limit+1` without allocating 512 MiB.

- [x] **P1-11 — Media and attachments cause excessive memory/storage amplification**
  - [x] **P1-11a — Bytes loaded when opening a note**
    - Evidence: `lib/data/app_database.dart:1075-1079` selects the whole
      `Attachments` row including bytes; editor always watches the list
      (`lib/features/notes/note_editor.dart:878-883`). Five 80 MB attachments
      load 400 MB just to show chips.
    - Fix: stream/query metadata without blobs; load bytes by ID only on
      open/export.
  - [x] **P1-11b — Limits enforced too late**
    - Evidence: `lib/services/attachments/attachment_service.dart:42-44,128-132`,
      `lib/features/backup/backup_screen.dart:168-179`,
      `lib/services/backup/google_drive_service.dart:494-511`,
      `lib/services/web_clipper/web_clipper_service.dart:62-72,87-90`.
    - Files are fully buffered before size validation. Validate before reading
      or cap the stream while reading.
  - [x] **P1-11c — History duplicates inline images**
    - Images stay as Base64 in the Delta and every edit stores the full Delta;
      a 12 MB image can be duplicated across up to 50 versions, backups,
      deltas and recovery points.
    - Structural fix: content-addressed media by hash, references in Delta,
      deduplication, history checkpoints, streaming snapshots. Requires
      migration and compatibility tests for old backups.

- [x] **P1-12 — HTML/Web Clipper can trigger external requests and read local files**
  - Evidence: `lib/services/html_service.dart:97-115`,
    `lib/services/web_clipper/web_clipper_service.dart:112-128`,
    `lib/features/notes/note_editor.dart:1014-1017`.
  - Problem: remote images are neither removed nor embedded. Default
    `flutter_quill_extensions` builder uses `NetworkImage` for HTTP URLs and
    `FileImage` for other paths on native; opening an imported note can send
    tracking requests and malicious docs can reference known local paths. On
    web CSP blocks most of these, causing cross-platform differences.
  - Fix: builder accepting only locally embedded media by default; placeholder
    with explicit download action; reject `file:`/arbitrary paths; download
    limits. Apply same care to exported HTML, which is not always
    self-contained.

- [x] **P1-13 — ENEX import is neither atomic nor fully data-preserving**
  - Evidence: `lib/services/enex_importer.dart:57-165`,
    `lib/data/app_database.dart:1044-1068,1090-1100`,
    `lib/providers/service_providers.dart:57-61`.
  - Problems:
    - Mid-import failure leaves earlier notes; retry duplicates import.
    - `setNoteTags` and `insertAttachment` call `touchNote`, overwriting
      imported `updatedAt` with now.
    - Small images not referenced by `<en-media>` only go into the inline map
      and can disappear.
    - Imported attachments/images are not queued immediately for
      indexing/OCR; automatic processing runs on startup, so full search may
      require restart or manual reindex.
    - No global file limit before XML DOM + Base64 + attachment copies.
  - Fix: transactional staging or idempotent import with batch/undo, explicit
    timestamp preservation, index imported IDs at end, enforce size limits
    before parsing.

- [x] **P1-14 — Release artifacts are not ready for distribution**
  - [x] **P1-14a — Android:** `android/app/build.gradle.kts:52-60` falls back to
    debug signing when `key.properties` is missing; CI builds APK without it
    (`.github/workflows/ci.yml:77-85`). Local artifact is debug-signed
    (`CN=Android Debug`). Distribution build must fail without release signing.
  - [x] **P1-14b — macOS:** `macos/Runner.xcodeproj/project.pbxproj:752-769`
    configures Release with Apple Development; app has `get-task-allow`, no
    hardened runtime, rejected by `spctl`. Use Developer ID + hardened
    runtime + notarization.
  - [x] **P1-14c — Windows:** workflows only compile/package; executable has no
    Authenticode signature.
  - [x] **P1-14d — Google Drive:** CI web, Android and Windows builds do not
    receive OAuth dart-defines (`lib/core/app_config.dart:19-36`), leaving
    Drive disabled in "release" builds.
  - Fix across all: separate smoke/no-oauth artifacts from official releases;
    fail distribution builds without signing; inject certificates/OAuth via
    secrets; validate `apksigner`, `codesign`, `spctl`, notarization and
    Authenticode before upload.

- [x] **P1-15 — Advertised web features do not work end-to-end**
  - [x] **P1-15a — YouTube:** player uses `srcdoc` with inline script and
    `youtube.com/iframe_api`, blocked by current CSP
    (`web/index.html:27-42`, `lib/features/notes/youtube_embed.dart:226-240`).
  - [x] **P1-15b — OCR:** default Tesseract path creates workers with plain
    strings/Blob under Trusted Types; worker and core lack the same SRI
    protection as the loader.
  - [x] **P1-15c — Reminders:** plugin web does not support `zonedSchedule`;
    error is swallowed while UI promises notification with app closed
    (`lib/services/reminders/local_notification_scheduler.dart:85-118`).
  - [x] **P1-15d — Web Clipper:** `connect-src` blocks common hosts and CORS
    would block most sites even without CSP
    (`lib/services/web_clipper/web_clipper_service.dart:48-72`).
  - Note: `tool/check_web_trusted_types.mjs` misses these because it mostly
    checks bootstrap and broadly discards errors containing
    `TrustedScriptURL`.
  - Fix: real browser tests for each flow; direct iframe for YouTube;
    self-hosted OCR runtime; explicit capability for reminders; native
    clipper/extension or clearly documented proxy.

## P2 — Medium priority

- [x] **P2-01 — Autosync ignores writes during sync and suppresses events for 3s**
  - Evidence: `lib/features/sync/auto_sync_scope.dart:158-168,209-233`.
  - Chip can show "synced" with no immediate follow-up. Use a change generation
    instead of time-based suppression and schedule a follow-up sync.
- [x] **P2-02 — Tags: concurrent creation causes `UNIQUE(name)` and reverts merge**
  - Evidence: `lib/services/sync/snapshot_merge_service.dart:157-174`.
  - Two devices creating a tag before first sync. Resolve/deduplicate by name
    within the merge.
- [x] **P2-03 — Bootstrap: seeded "Minhas notas" can win over an older remote rename**
  - Re-seeds default notebook name over a remote rename; reconcile bootstrap
    seed with remote state.
- [x] **P2-04 — Idempotency: applied-delta cursor drops names after 1000 entries**
  - Re-applying tombstones can duplicate preserved copies. Bound cursor without
    losing correctness (or persist tombstones/IDs safely).
- [x] **P2-05 — Web vault: `DatabaseKeyGate` keeps completed future with keys after lock**
  - Evidence: `lib/data/database_key_gate_web.dart:29-59`.
  - Invalidate/clear the cached future and keys on lock.
- [x] **P2-06 — Metadata read errors/corruption become `VaultStatus.absent`**
  - Evidence: `lib/security/vault_controller.dart:131-135`.
  - Can open vault-creation flow instead of error state. Distinguish absent
    from read failure/corruption.
- [x] **P2-07 — FTS: unquoted tokens make `AND*`, `OR*`, `NOT*` throw FTS5 errors**
  - Evidence: `lib/services/search/search_fts_query.dart:13-19`; confirmed in
    in-memory SQLite. Escape/quote user tokens correctly.
- [x] **P2-08 — Search: no debounce and multiple queries per item**
  - Evidence: `lib/features/notes/notes_list_panel.dart:217-220,464-471`,
    `lib/data/app_database.dart:655-729`.
  - Add 250–300 ms debounce and batch query.
- [x] **P2-09 — OCR/PDF: `ocrPages` only increments on recognized text**
  - Evidence: `lib/services/search/pdf_text_extractor.dart:49-69`.
  - 200 empty pages can trigger 200 OCR runs despite `maxOcrPages = 10`.
    Count attempted pages.
- [x] **P2-10 — Markdown/HTML: placeholder collision and silent table truncation**
  - Evidence: `lib/features/notes/note_table.dart:8-14,287-305`.
  - `FNTABLEPLACEHOLDER0Z` can collide with real text and be replaced by a
    table; tables over 200 rows/20 columns silently truncated. Use
    collision-proof placeholders and surface/warn limits.
- [x] **P2-11 — Navigation: canceling permanent delete closes editor; unsafe pop**
  - Evidence: `lib/features/notes/note_editor.dart:785-792`.
  - Cancel still closes editor; `pop()` without `canPop()` fails in deep links
    / web reload on main screens.
- [x] **P2-12 — Export reports success when user cancels picker**
  - Evidence: `lib/features/notes/note_editor.dart:698-765`.
  - PDF/HTML/Markdown toast success after cancel. Check result and show
    appropriate feedback.
- [x] **P2-13 — Reminders gaps**
  - Only first pending reminder shown; due reminders with app open are not
    re-evaluated until another lifecycle event; payload `note:<id>` does not
    open the note; scheduling failures reported as success. Address all four
    and test.
- [x] **P2-14 — Folder backup operational risks**
  - Automatic errors only `debugPrint`; macOS only persists path, no
    security-scoped bookmark. Documented limitation, but add persistent
    bookmark and surface errors/status.
- [x] **P2-15 — Initial restore ignores `backup.error`**
  - Evidence: `lib/features/onboarding/restore_onboarding_screen.dart`.
  - Drive failures have no feedback.
- [x] **P2-16 — Accessibility gaps**
  - Font capped at 135%; toolbar outside Tab order; targets of 34–36 px;
    light accent contrast ~3.41:1. Fix scaling, focus order, target size and
    contrast.
- [x] **P2-17 — CI gaps**
  - No iOS job, Android/Windows integration, or Apple release; vendored plugin
    outside analyzer; Java tests not run; native Windows test would select
    `NoopOcrService`. Add jobs and ensure real service selection.
- [x] **P2-18 — Supply chain**
  - Actions referenced by mutable tags and Gradle wrapper without
    `distributionSha256Sum`. Pin Actions by SHA/commit and add wrapper
    checksum.
- [x] **P2-19 — Web hosting lacks `frame-ancestors` HTTP header**
  - Cannot be solved by meta CSP alone; add header at hosting/server layer.

## P3 — Low priority

- [x] **P3-01 — Validation mismatch for tags**
  - UI accepts tags up to 120 chars vs 60 in DB, models allow 80+; error occurs
    after dialog closes. Align validation limits and timing.
- [x] **P3-02 — Share plain text omits tables/YouTube/placeholders**
  - Uses `document.toPlainText()` instead of `plainTextFromDeltaJson`, dropping
    handled constructs. Use the Delta-aware helper.
- [x] **P3-03 — Local backup writes directly to destination**
  - Evidence: `lib/services/backup/file_backup_service_io.dart:23-30`.
  - Write to temp file + atomic rename.
- [x] **P3-04 — `note_editor.dart` is 1916 lines and over-concentrated**
  - State, persistence, media, export and conflicts in one widget. Extract a
    testable `NoteEditingController`.
- [x] **P3-05 — Documentation drift**
  - `CONTRIBUTING.md` mentions ARB/gen-l10n but implementation uses Dart maps;
    some test names referenced are outdated. Update docs.
- [x] **P3-06 — CI/dependency hygiene**
  - AGP one patch below notifications plugin recommendation; workflows lack
    timeout/concurrency; Dependabot misses Gradle/CocoaPods. Fix all.

## Structural recommendations

- [x] **S-1 — Single operations coordinator**
  - Mutex/state for sync, restore and delete-all; change generation instead of
    time-based suppression; real cancellation of obsolete operations.
- [x] **S-2 — Authenticated, explicit formats**
  - `documentKind`, `vaultId`, artifact ID/hash and sequence; versioning with
    backward compatibility for old backups; restore in staging with atomic
    swap.
- [x] **S-3 — Separate metadata from blobs**
  - Attachment lists return metadata without blobs; media is hash-addressed
    and hydrated on demand. Captured snapshots keep raw blob bytes; deltas
    query attachments/media only for changed notes, and both stream bounded
    JSON chunks through lazy gzip and chunked AES-256-GCM frames (`.fnec` v2),
    with `SnapshotFile.sealStream`/`sealToSink` for backpressured output,
    header-first streaming decryption (`openStream`), backward-compatible v1
    decryption, streaming recovery points, incremental folder backup writes
    (`FileBackupService.saveStream`), Google Drive resumable upload streams
    with incremental SHA-256 and streamed downloads/decryption, and browser
    Compression/Decompression Streams for web gzip. No full Base64 or sealed
    file copies are kept in memory on the main backup/sync paths.
- [x] **S-4 — History as checkpoints**
  - Avoid ~50 near-identical consecutive autosave copies; named checkpoints,
    diff before restore, media deduplication.
- [x] **S-5 — Raise test level**
  - Fault injection for DB, Keychain, Keystore, Drive and filesystem;
    concurrency tests with `Completer`; fuzz/property tests for Delta, ENEX,
    Markdown, FTS and snapshots; benchmarks with thousands of notes, 200-page
    PDFs and large attachments; real browser functional tests (not only
    textual CSP analysis).

## Prioritized new features

- [x] **F-1 — Backup health center (top priority)**
  - Last attempt/success/error, space used and restore test in a disposable
    namespace without touching the real vault.
- [x] **F-2 — Reminder center**
  - Upcoming/overdue, edit, snooze, recurrence, open note from notification;
    platform capabilities explicitly surfaced.
- [x] **F-3 — Multi-select and bulk actions**
  - Move, tag, pin, export, trash with aggregated undo; useful after partial
    or duplicated imports.
- [x] **F-4 — Export by notebook/selection**
  - Selective `.fnec` and portable ZIP with Markdown/HTML + attachments,
    without exporting the whole vault.
- [x] **F-5 — Saved searches and structural filters**
  - No notebook, no tag, has attachments, overdue reminder, updated in N days,
    configurable sort.
- [x] **F-6 — History checkpoints and diff**
  - Named milestones and comparison before restore, reusing conflict UI.
- [x] **F-7 — Quick Switcher and internal links**
  - Ctrl/Cmd+K, `[[Note]]` links and locally computed backlinks.
- [x] **F-8 — Quick Capture and Clipper as extension**
  - Android/iOS share target, desktop shortcuts and browser extension to avoid
    relying on CORS/generic proxy.
- [x] **F-9 — Storage manager**
  - Largest notes/attachments, SHA-256 duplicates, orphan media, optional
    trash purge after 30/90 days.
- [-] **F-10 — Real-time collaboration and sync (roadmap)**
  - Deferred by its own roadmap gate: requires the external security audit and a server/transport design; not shipped in this local-first release.

## Recommended execution order

- [x] **Stage 1 — Security and deletion hotfix**
  1. Delete-all/sync/restore mutex and notification cancellation.
  2. Snippet plaintext in history/backups.
  3. Cross-vault restore in staging.
  4. Authenticated snapshot/delta purpose and manifest hashes.
  5. Secure storage fail-closed.
- [x] **Stage 2 — Data integrity**
  1. Autosave loop and conflict with pending text.
  2. Safe recovery key regeneration.
  3. Revision 1, metadata, tombstones and orphan mappings.
  4. Transactional capture and symmetric backup size limit.
  5. Atomic, indexed ENEX with preserved timestamps.
- [~] **Stage 3 — Release engineering**
  - Progress: signing/notarization/Authenticode workflows, OAuth dart-defines, iOS/Android/Windows CI jobs, and real headless-Chromium OCR/CSP validation are in place. Remaining: execute signed release builds with real secrets and manual OAuth/device checks.
  1. Android/macOS/Windows signing.
  2. Correct OAuth in official artifacts.
  3. Real browser tests for YouTube, OCR, Drive and reminders.
  4. iOS/Android/Windows builds and integrations.
  5. Verify final packages before publishing.
- [x] **Stage 4 — Scale and product**
  - F-10 collaboration is intentionally deferred by its roadmap gate; all other Stage 4 items are implemented.
  1. Metadata without blobs, hash-addressed media and streaming.
  2. Batched/debounced search and correctly bounded OCR.
  3. Backup health center, reminders, bulk actions and selective export.
  4. Quick Switcher/backlinks and remaining features.

## Validation still pending from the audit

- [x] `dart format`, `flutter analyze` and `flutter test` on the audited tree.
  (Re-run on 2026-12-19 after S-3 follow-ups: formatter clean, analyzer clean,
  web release build clean, 472 VM tests plus the browser gzip test passing.)
- [~] macOS/iOS/Android/Windows integrations. (2026-12-19: local `flutter build macos --debug`, `flutter build ios --simulator --debug`, and `flutter build apk --debug` succeeded; Windows/device integration and emulator jobs are configured in CI and await runners/devices.)
- [x] `flutter pub outdated`, OSV and license audit. (`flutter pub outdated` run on 2026-12-19: no direct dependency has a newer resolvable version; OSV query of 242 locked packages returned 0 findings (`docs/OSV_AUDIT.md`); license report in `docs/LICENSE_AUDIT.md` flags proprietary `winrt_ocr_flutter` license for legal review.)
- [~] Real OAuth, hosting headers, physical biometrics and physical notifications. (Hosting headers are implemented/documented and browser CSP/Trusted Types reproduced; real OAuth accounts and physical device biometric/notification checks remain manual external validations.)
- [x] Browser reproduction of CSP/Trusted Types issues. (`tool/check_web_trusted_types.mjs` in headless Chromium verifies CSP/Trusted Types and runs real self-hosted OCR.)

Note: the pre-existing `AGENTS.md` modification was preserved; the audit changed
no project files and made no commits.

## Progress log

Append entries as items are completed, for example:

| Date | Item | Change summary | Tests/checks | Commit/PR |
|---|---|---|---|---|
| 2026-12-19 | Backlog created | Recorded full 0.22.5+31 audit as actionable checklist | Docs-only change | — |
| 2026-12-19 | P0-1 | Added `VaultOperationCoordinator` (exclusive sync/backup/restore/delete-all mutex, global deleting flag, cancellation tokens); integrated BackupController, AutoSyncScope, FileBackupScope and delete-all; cancel notifications; verify Drive root and DB empty; UI operation flag. | `delete_all_data_test`, `delete_all_sync_race_test` (paused-sync race + blocked restore/sync); full suite 343 passing | Stage 1 commit |
| 2026-12-19 | P1-01 | Added `SnippetPrivacyService` atomic encrypted-save path without recording plaintext version; purge affected history versions/recovery points; editor uses service; warning + "Gerenciar backups" action in encrypt UI. | `snippet_encryption_privacy_test` (service + real editor + history + decrypted backup payload), `encrypted_embed_test` | Stage 1 commit |
| 2026-12-19 | P1-02 | Cross-vault restore validates complete document in separate staging DB; clears recovery points on native cross-vault adoption; rolls back DB if metadata adoption fails; publish-manifest guard verifies remote manifest/vault.json/artifacts belong to same vault. | Native success/future schema/mid-restore failure/adoption rollback/foreign manifest/installer failure tests in `backup_controller_test` | Stage 1 commit |
| 2026-12-19 | P1-03 | Added `SnapshotDocumentKind` serialized as `documentKind`, distinct snapshot/delta header kinds and AAD; restore rejects delta; delta path rejects new snapshots while keeping legacy pre-`documentKind` deltas compatible. | `snapshot_file_test` purpose/AAD/legacy tests; `backup_controller_test` delta-restore and snapshot-in-delta-path tests | Stage 1 commit |
| 2026-12-19 | P1-04 | Manifest format v2 with artifact ID/name/kind/SHA-256/sequence; sync validates all remote artifacts before recovery point or merge; manifest writer hashes legacy files on upgrade and carries verified entries. | `manifest rejects a replaced snapshot...` in `backup_controller_test`; manifest artifact assertions; `sync_manifest_test`; full suite 343 passing | Stage 1 commit |
| 2026-12-19 | P1-05 | `DatabaseKeyStore` now aborts on secure read failure, injects `SecureKeyStorage` for tests, migrates legacy fallback only after secure write and removes the weak copy. | `database_key_store_test` (read failure no write, migration cleanup, failed migration) | Stage 1 commit |
| 2026-12-19 | Stage 1 validation | `fvm dart format --set-exit-if-changed lib test integration_test`, `fvm flutter analyze --no-pub`, `fvm flutter test --no-pub` (343 passing), `fvm flutter pub outdated` reviewed. | All green | Stage 1 commit |
| 2026-12-19 | P1-07 / P1-08 | Autosave stops after a failed write, preserves dirty text and exposes explicit retry; manual sync aborts on save error; conflict banner flushes/saves pending edits before resolving or restoring conflicts and blocks on failure. | `note_editor_save_test` (failed autosave finite attempts + retry; conflict while pending typing; restore keeps pending typing in history) | Stage 2 commit |
| 2026-12-19 | P1-09 | Split recovery key regeneration into prepare/commit: metadata is only written after the user sees and confirms the new key; `PopScope` blocks dialog/back dismissal while busy or before confirmation in recovery key dialog. | `vault_controller_test` pending-key test; `recovery_regeneration_test` widget flow with blocked back navigation | Stage 2 commit |
| 2026-12-19 | P1-06 | Versioned baseline hash includes notebook, pinned, trash, tags and attachments; applies isolated remote metadata changes; revision 1 replay rejected; snapshots retain tombstones for trashed notes; unknown tombstones recorded; permanent deletion/emptyTrash transactional and record reminder tombstones/mappings; snapshot capture runs in one transaction. | `snapshot_merge_test` isolated fields/replay/tombstones three-device; `database_crud_test` deletion rollback with triggers; full baseline tests | Stage 2 commit |
| 2026-12-19 | P1-10 | Snapshot seal/parse/decrypt and recovery point capture/decode share an injectable decoded-size limit and reject oversized data before publish/insert/prune. | `snapshot_file_test` limit-1/=/+1; `recovery_point_service_test` oversized capture preserves existing points and decode limit | Stage 2 commit |
| 2026-12-19 | P1-13 | ENEX import runs in one transaction (rollback on failure), preserves imported createdAt/updatedAt by disabling touchNote on tags/attachments, keeps unreferenced small inline images as attachments, enforces global file-size limit before parsing, and indexes imported notes immediately. | `enex_importer_test` rollback/retry, timestamps, orphan image, size limit, immediate indexing | Stage 2 commit |
| 2026-12-19 | Stage 2 validation | `fvm dart format --set-exit-if-changed lib test integration_test`, `fvm flutter analyze --no-pub`, `fvm flutter test --no-pub` (361 passing). | All green | Stage 2 commit |
| 2026-12-19 | P1-12 | Added `SafeImageEmbedBuilder` (only embedded `data:image` renders; remote/file placeholders with explicit bounded download action); removed default Quill image builder from notes/templates; added `ExternalImageService` with scheme/content-type/size/timeout limits; sanitized HTML import/export and Web Clipper against remote/file images, scripts/styles/forms/event handlers and unsafe link schemes. | `external_image_service_test`, `safe_image_embed_test`, `html_service_test` sanitization/export, `web_clipper_service_test` image blocking; full suite 371 passing | Stage 3 commit |
| 2026-12-19 | P1-14 | Android release now fails without `android/key.properties` (no debug fallback); CI artifacts renamed smoke/debug/no-OAuth; added official release workflow requiring signing/notarization/OAuth secrets and validating `apksigner`, Developer ID `codesign`/hardened runtime/no `get-task-allow`, notarization/staple/`spctl` and Authenticode `signtool verify`; macOS Release config switched to Developer ID Application + hardened runtime + no base entitlement injection; README updated. | `android_release_config_test`, `macos_entitlements_test`, `release_pipeline_test`; actual signed CI run pending secrets | Stage 3 commit |
| 2026-12-19 | P1-15 partial | Web YouTube now uses a direct `youtube-nocookie.com/embed` iframe via `HtmlElementView` (no srcdoc/iframe_api); scheduler/UI explicitly expose that web reminders cannot run with app closed and skip unsupported `zonedSchedule`; Web Clipper exposes `canClipExternalPages` and disables with clear CORS/CSP message on web. OCR CSP/Trusted Types/SRI remains pending. | `youtube_embed_test` source check, `reminders_test` capability, `web_clipper_service_test` capability; full suite 373 passing | Stage 3 partial commit |
| 2026-12-19 | P1-11 partial | Added `AttachmentMetadata` and blob-free queries (`watchAttachmentMetadata`, `allAttachmentMetadata`, `attachmentsMetadataForNote`); editor chips/sync baselines/merge no longer load attachment bytes until open/save/delete-undo; attachment/file/image limits check `length()` before buffering; backup restore rejects oversized local files and Drive downloads stream with early size/expected checks; Web Clipper streams body with early max-bytes cutoff; search pending attachments queries only pending blobs. Content-addressed media/history checkpoints remain pending. | `database_crud_test` metadata assertions, `attachment_service_test` oversized file not read; full suite 374 passing | Stage 3 partial commit |
| 2026-12-19 | P2-02 / P2-07 / P2-11 | Tag merge reuses existing local tag by name and maps sync id instead of violating UNIQUE; FTS query always quotes tokens/phrases so AND/OR/NOT no longer throw; permanent-delete cancel no longer pops the editor and back buttons fall back to `/` when there is no route to pop. | `snapshot_merge_test` concurrent tag; `search_index_test` operator queries; existing navigation tests; full suite 375 passing | Stage 3 partial commit |
| 2026-12-19 | P3-01 / P3-02 / P3-03 / P3-06 partial | Tag/template length validation aligned (60/80) before DB error; share uses `plainTextFromDeltaJson` for tables/YouTube/placeholders; local folder backup writes temp then atomic rename; workflows get timeouts + concurrency and Dependabot covers Gradle/CocoaPods. AGP version update left pending. | `template_ui_test`, `notes_ui_test`, `file_backup_service_test` atomic cleanup, formatter/analyzer/suite | Stage 3 partial commit |
| 2026-12-19 | P2-03 / P2-04 / P2-05 / P2-15 / P3-05 / P3-06 | Seeded welcome notebook yields to older remote rename; applied delta cursor no longer truncates at 1000; web `DatabaseKeyGate.lock()` clears the completed keys future and VaultController invokes it on lock/delete; restore onboarding shows `backup.error`; docs describe Dart string maps; AGP bumped to 9.1.1. | `snapshot_merge_test` rename; `backup_controller_test` 1001 applied names; `web_database_key_gate_test`; `restore_onboarding_test`; `android_release_config_test`; full suite 379 passing | Stage 3 partial commit |
| 2026-12-19 | P2-08 / P2-09 / P2-10 partial / P2-12 / P2-16 | Search input debounced 250ms; PDF OCR attempt counter increments before recognition and is bounded by `maxOcrPages`; table placeholder uses a private-use prefix avoiding literal collisions (truncation surfacing pending); export success only shown when a path is returned; text scale up to 200%, toolbar buttons 44px and focusable, light accent darkened for contrast. | `pdf_text_extractor_test` blank six-page OCR limit; `table_embed_test` collision; `note_editor_layout_test`/`editor_toolbar_test`; full suite 381 passing | Stage 3 partial commit |
| 2026-12-19 | P2-18 | Pinned all GitHub Actions by commit SHA; added Gradle wrapper SHA-256 checksum. | `release_pipeline_test` workflow pin/checksum test; full check pending next batch | Stage 3 partial commit |
| 2026-12-19 | P2-19 | Added `web/_headers` (`frame-ancestors 'none'`, `X-Frame-Options`, referrer/permissions policies) and `docs/WEB_HOSTING.md` with nginx and verification instructions. | `web_security_test` hosting header assertion | Stage 3 partial commit |
| 2026-12-19 | P2-17 | Added iOS simulator job, Android emulator + Windows integration jobs, vendored OCR Gradle Java tests, included `third_party/tesseract_ocr` in analyzer scope (fixed vendored lints/format), added signing/notarization-verified iOS release job, and changed Windows device OCR test to `WindowsOcrService`. | `release_pipeline_test` workflow/plugin assertions; `fvm flutter analyze` clean; local `:tesseract_ocr:testDebugUnitTest` build passed | Stage 3 partial commit |
| 2026-12-19 | P2-10 | Table normalization records truncation (`truncated`, original counts), table embed shows a localized warning with original dimensions and disables add-row/add-column at limits; `addRow`/`addColumn` are no-ops at max. | `table_embed_test` truncated data + widget warning; `app_strings_test`; analyzer/tests | Stage 3 partial commit |
| 2026-12-19 | P2-06 | `VaultStorage.readMetadata` now throws typed `VaultStorageException`/`VaultMetadataCorruptedException` on read failure/corrupt JSON; `VaultController` maps it to `VaultStatus.error` with recoverable retry; `VaultGate` shows an error screen instead of vault creation. | `vault_storage_test` corrupt/read failure/fallback; `vault_controller_test` error-and-retry; `vault_gate_test` error UI; delete-all tests use fake secure storage | Stage 3 partial commit |
| 2026-12-19 | P2-01 | Added zone-scoped `AppDatabase.runInternalWrite` + `localTableUpdates()` stream so sync/restore writes are excluded from local-change tracking; `AutoSyncChangeTracker` records writes during a sync and schedules a follow-up change sync instead of a 3-second time suppression; change syncs bypass the one-minute open/resume throttle. | `auto_sync_decision_test` tracker/throttle; `auto_sync_scope_test` internal-write filter + paused-sync follow-up widget test; formatter/analyzer | Stage 3 partial commit |
| 2026-12-19 | P2-13 | Note editor shows every pending reminder; `ReminderScope` schedules a timer for the next future reminder and listens for reminder table updates; notification responses/launch payloads open `note:<id>`; schedule failures throw and roll back newly created reminders; web unsupported scheduling remains explicit capability. | `reminders_test` failure rollback/payload/delay; `reminder_scope_test` timed due dialog + notification tap navigation; `note_editor_save_test` all reminders visible; formatter/analyzer | Stage 3 partial commit |
| 2026-12-19 | P2-14 | Added macOS security-scoped bookmark channel + Dart `FolderBookmarkService`, persisted bookmark in file settings, resolved bookmarks in folder saves, with rolled-back manual/auto failures and last backup/status shown in Backup screen; updated docs. | `file_backup_settings_test` bookmark/error persistence; `file_backup_service_test` bookmark channel + save via resolved path; `file_backup_status_test` automatic failure status + Backup UI error/last backup | Stage 3 partial commit |
| 2026-12-19 | P3-04 | Extracted `NoteEditingController` (ChangeNotifier) for debounce, serialized saves, dirty tracking, failure stop/retry, encryption-secret batch persistence and conflict-save flush; widget delegates save state and safe disposal. | New `note_editing_controller_test` debounce/serialization/failure retry/conflict flush/dispose; existing editor/conflict/privacy tests; formatter/analyzer | Stage 3 partial commit |
| 2026-12-19 | P1-15b | Self-hosted patched Tesseract.js loader/worker and SIMD core under `web/tesseract/` (SRI-pinned loader, Trusted Types-safe worker/core policies, no CDN in CSP), default web OCR uses LSTM assets, and the headless Chromium check runs real OCR under CSP + Trusted Types. | `web_security_test` policy/self-hosted/SRI/hash; `ocr_web_helper_test`; `node tool/check_web_trusted_types.mjs build/web` real OCR (`HELLO OCR 123`, no problems) | Stage 3 partial commit |
| 2026-12-19 | P1-11c | Added content-addressed `media_blobs` table (DB v12) and `fnmedia:<hash>` image references; history versions, snapshots, deltas and recovery-point payloads store each image once, notes hydrate on restore/merge, version restore hydrates, and v11 inline versions migrate automatically. | `note_versions_test` shared-media history/snapshot/delta/restore/legacy; `database_migration_test` v11->v12; `snapshot_merge_test` media merge; full suite 418 passing; real browser OCR check unaffected | Stage 3 partial commit |
| 2026-12-19 | S-1 / S-2 | Confirmed coordinator mutex/cancellation/change-generation (P0-1, P2-01) and authenticated document kinds, manifest hashes, staging restore and atomic adoption (P1-02/P1-03/P1-04) already covered by their dedicated suites; marked structural items done. | Existing `delete_all_sync_race_test`, `auto_sync_scope_test`, `snapshot_file_test`, `backup_controller_test` | Stage 4 partial commit |
| 2026-12-19 | S-4 / F-6 | Added named history checkpoints (`label`/`isCheckpoint`, DB v13 migration, pruning preserves checkpoints), text diff engine, history dialog checkpoint save/delete and side-by-side diff before restoring, snapshot/restore of checkpoint metadata. | `text_diff_test`; `note_versions_test` checkpoint prune/snapshot/restore; `note_history_dialog_test` UI diff/checkpoint; `database_migration_test`; formatter/analyzer | Stage 4 partial commit |
| 2026-12-19 | F-1 | Added persisted backup health metadata (last attempt/success/operation/error), Drive used-space refresh (snapshots + deltas), a backup health card in Backup with error/status and refresh, and a safe restore test that downloads/decrypts/restores the latest snapshot into a disposable database. | `backup_controller_test` health persistence/failure/space + disposable restore test; `file_backup_status_test` health UI card; analyzer/formatter | Stage 4 partial commit |
| 2026-12-19 | F-2 | Added recurrence to reminders (DB v14 migration + sync/snapshot merge), recurring completion advances next occurrence, snooze/edit support, a Reminder center route/list with overdue/upcoming sections, note open, edit dialog with recurrence chips, snooze actions, completion/deletion, and explicit platform capability banner; access from sidebar/settings. | `reminders_test` recurrence rollover/month clamp/snooze/update/snapshot recurrence; `reminder_center_test` UI sections/capability; `snapshot_merge_test` recurrence sync; migration tests; analyzer/formatter | Stage 4 partial commit |
| 2026-12-19 | F-5 | Extended note filters with no notebook/no tag/has attachments/overdue reminder/updated within 7/30 days and sorting, implemented SQL + FTS query support, persisted saved searches in settings, and added a filters/saved-searches dialog with chip toggles and header badge. | `notes_filter_test` JSON/filter SQL/saved search persistence/dialog widget; analyzer/formatter | Stage 4 partial commit |
| 2026-12-19 | F-4 | Added `SelectiveExportService` for encrypted selective `.fnec` snapshots (notes + related notebook/tags/attachments/versions/reminders/media) and portable ZIPs (Markdown, HTML, attachments, manifest); added export dialog with notebook/selection scope and format options accessible from sidebar/settings. | `selective_export_test` subset snapshot/restore + ZIP contents; `selective_export_dialog_test` widget; analyzer/formatter | Stage 4 partial commit |
| 2026-12-19 | F-3 | Added multi-select mode in the notes list (long-press/menu), bulk action toolbar with select-all/clear, pin/unpin, move to notebook, add tags, trash/restore, export selected; `NotesBulkActions` snapshots prior state and restores it for one aggregated undo snackbar. | `notes_bulk_actions_test` service state/undo + widget selection/bulk pin/undo; analyzer/formatter | Stage 4 partial commit |
| 2026-12-19 | F-7 | Added Ctrl/Cmd+K (and sidebar button) quick switcher dialog filtering notes by title/content, wiki `[[Note]]` annotation into clickable internal links with stable normalization on save, editor navigation handling, and locally computed backlinks query + backlink chips in the editor. | `internal_links_test` annotate/strip/backlinks query/editor annotation + backlinks UI; `quick_switcher_test` filter/open widget; analyzer/formatter | Stage 4 partial commit |
| 2026-12-19 | F-9 | Added `StorageManager` analysis (largest notes/attachments, SHA-256 duplicate groups, orphan media detection, trash size/30/90-day candidates), orphan-media cleanup, trash purge transaction with tombstones, and a Storage manager screen with actions linked from Settings. | `storage_manager_test` analysis/orphan cleanup/trash purge + screen widget; analyzer/formatter | Stage 4 partial commit |
| 2026-12-19 | F-8 | Added `QuickCaptureService`/dialog/scope with Ctrl/Cmd+Shift+N desktop shortcut and sidebar entry, URL clipping/fallback, Android `ACTION_SEND` share target channel, iOS `forevernote://capture` URL-scheme channel, and Manifest V3 `browser_extension/` that extracts pages/selection via `chrome.scripting` and opens the app with capture query params (no CORS/proxy); documented in `docs/QUICK_CAPTURE.md`. | `quick_capture_test` payload parsing/clip/fallback/dialog widget/platform source checks; analyzer/formatter | Stage 4 partial commit |
| 2026-12-19 | F-10 deferred | Recorded roadmap gate: real-time collaboration needs external audit and server/transport architecture; marked accepted/deferred for this local-first release. | Backlog note | Stage 4 partial commit |
| 2026-12-19 | S-5 / validation audits | Added deterministic fuzz/property resilience tests, 2,000-note/200-page-PDF/4 MiB scale smoke benchmark + docs/TESTING.md, reproducible OSV and license audit scripts/reports, Android/iOS/macOS local builds, and final browser CSP/Trusted Types check. | `fuzz_resilience_test`, `benchmark/scale_benchmark_test.dart`, `tool/osv_audit.py` (242 packages, 0 findings), `tool/license_audit.py` (documented proprietary finding), `node tool/check_web_trusted_types.mjs build/web`, local macOS/iOS/Android builds; final full suite 454 passing | Final validation commit |
| 2026-12-19 | S-3 | Snapshots/deltas now store raw blob bytes in memory, stream bounded Base64/JSON chunks into gzip and seal chunked AES-256-GCM frames (`.fnec` v2, v1 backward compatible), with `sealToSink`, streaming decompression/size enforcement, recovery point streaming, and restore/merge/media hydration for raw or Base64 rows. | `chunked_aead_test` multi-chunk/empty/limits/auth/tamper/reorder/truncate; `snapshot_streaming_test` JSON byte parity/large attachment sealToSink + streaming chunks/v2 tamper/capture raw blobs/recovery points; full suite 463 passing; `flutter build web --release`; scale benchmark 801ms | Stage 4 partial commit |
| 2026-12-19 | S-3 follow-up | Made JSON chunk generation lazy/backpressured, added `SnapshotFile.sealStream` and `ChunkedAead.encryptToStream`, wired folder backups to `FileBackupService.saveStream` with incremental temp-file writes, and made `captureDelta` query attachments/media only for changed notes (no full-vault blob reads). | `snapshot_streaming_test` selective delta attachment/media tracking; `file_backup_service_test` chunked save + failed-stream temp cleanup; `backup_controller_test` `buildBackupStream` decrypt; full suite 467 passing; `flutter build web --release`; scale benchmark 823ms | S-3 follow-up commit |
| 2026-12-19 | S-3 follow-up 2 | Added resumable chunked Google Drive upload streams with replayed stream factory and incremental SHA-256, streamed download API plus header-first `SnapshotFile.openStream`/payload decryption and streaming manifest hashing/verification, and replaced the web archive gzip fallback with browser Compression/Decompression Streams with bounded backpressure and size enforcement. | `google_drive_service_test` resumable stream/digest/retry/plaintext-rejection/multi-chunk tests; `snapshot_streaming_test` split-header openStream; `backup_controller_test` streaming sync fakes; `gzip_stream_web_test` in headless Brave/Chromium; full VM suite 472 passing; `flutter build web --release` | S-3 follow-up commit |
