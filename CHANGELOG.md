# Changelog

All notable changes to this project are documented here. The format is based on
[Keep a Changelog](https://keepachangelog.com/en/1.1.0/) and this project
adheres to [Semantic Versioning](https://semver.org/spec/v2.0.0.html).

## [0.23.3] - 2026-12-30

### Added

- Word `.docx` attachments open in a read-only rich viewer (headings, inline
  formatting, links, lists, quotes, code blocks, tables and images) and their
  text is indexed for full-text search.
- Word `.docx` import on the Import screen, creating a rich note in the chosen
  notebook.
- "Exportar como Word (.docx)" in the note menu, with headings, inline
  formatting, safe links, lists, quotes, code blocks, tables and embedded
  images (other image formats are converted to PNG). Invalid or oversized
  files fail with a clear message.

### Changed

- Version bumped to `0.23.3+72`.

### Fixed

- Attachment MIME detection now recognizes `.docx`, `.doc`, `.csv`, `.tsv`,
  `.xml`, `.html`, `.yaml`/`.yml` and `.log`, and treats an empty picker MIME
  as unknown instead of storing an empty string.
- Text attachment previews and search indexing now decode UTF-16 with BOM,
  fall back to Latin-1 instead of rendering replacement characters, and cap
  the rendered preview of very large files.

## [0.23.2] - 2026-12-28

### Changed

- Version bumped to `0.23.2+71`.

### Fixed

- Habits synced or restored from another device now show on the home page (and
  in Settings) even when this device never toggled the optional habits
  feature; an explicit local “off” choice still hides the card.

## [0.23.1] - 2026-12-27

### Added

- Weekly quota goals for habits: each habit keeps fixed weekdays by default
  or can aim for “X times per week” (1–7). Quota habits can be checked on any
  day of the Monday–Sunday week; once the goal is met the remaining days
  become rest days and the habit leaves today’s list (unless checked that
  day). Streaks and best streaks count consecutive met weeks, 30-day
  consistency weighs met/eligible weeks (partial creation and in-progress
  weeks only count once met), and an end-of-week nudge warns when every
  remaining day is needed.
- Habit editor frequency selector (fixed days vs weekly goal), optional
  reminder days for weekly habits, quota progress (`2/3 this week`) on the
  home card and detail sheet, editable rest days for backfilling, and weekly
  review numbers for quota habits.
- `habits.weekly_target` column (DB schema 19 → 20) carried through snapshots,
  streaming restore and last-write-wins sync merge; older backups without the
  field restore as fixed-day habits.

### Changed

- Version bumped to `0.23.1+70`.

### Fixed

- Web `index.html` cache-busting query strings now match the app version.

## [0.23.0] - 2026-12-27

### Added

- Optional **Habits** feature (Settings → Habits). Disabled by default;
  enabling creates or adopts the “Hábitos” notebook and disabling keeps the
  notebook and history. Includes a management screen and an explanation of the
  method.
- Habit editor with build/quit types, optional weekdays, anchor (“after…”),
  minimum version, motivation, if-then plan for quitting, optional daily
  reminder time, and a two-layer form (“More options”). The empty home card
  offers starter suggestions that prefill the editor.
- Home **“Hábitos de hoje”** card at the top with daily check-ins, progress,
  7-day dots, current/best streak, 30-day consistency, overall consistency and
  a gentle “never miss twice” nudge.
- Habit detail with the last 30 days editable for backfilling, metrics,
  edit/archive; archived habits can be reactivated. The habits notebook shows
  today’s checklist and creates **reflection notes** and **weekly reviews**
  (with each habit’s week numbers) inside the notebook.
- Daily habit reminders through local notifications with privacy-respecting
  generic text by default (habit name only when “Mostrar texto dos lembretes”
  is enabled), tapping opens the home page, and re-scheduling note reminders no
  longer cancels habit reminders.
- Habit definitions and check-ins are stored in new `habits`/`habit_entries`
  tables (DB schema 18 → 19) and travel through full snapshots, deltas,
  streaming restore and last-write-wins sync merge. Snapshot format bumped to
  schema 9; older backups without habits still restore. “Delete all data”
  removes habits too.

### Changed

- Updated direct dependencies `archive` (4.8.3), `image` (4.15.1) and
  `file_saver` (0.9.1); added `flutter_timezone` (5.1.1).
- Version bumped to `0.23.0+69`.

## [0.22.42] - 2026-12-24

### Added

- New home dashboard shown on every fresh app launch: quick-note composer
  (only on home, `Ctrl/Cmd + Enter` to save), active note count, Drive backup
  size/last backup, sync status, open checklist tasks aggregated from notes,
  upcoming/overdue reminders when present, and recent notes. Returning from
  the background or unlocking the vault keeps the currently open note instead
  of showing home again. A new “Início” sidebar entry and the app logo return
  to home on demand.

### Changed

- Version bumped to `0.22.42+68`.

## [0.22.41] - 2026-12-23

### Fixed

- Restoring a vault on a new device or browser (onboarding) now treats the
  cloud snapshot as a bootstrap point: deltas already covered by the snapshot
  are marked applied and deltas captured afterwards are merged on the first
  sync instead of being blocked by the restore rollback watermark.
- Cloud bootstrap restores seed note sync baselines from the restored snapshot
  and trigger an immediate sync after the web reload, bypassing the one-minute
  open/resume interval when a sync is pending.
- Streaming backup restore now reads `coversDeltaIds`, so snapshots with covered
  deltas restore correctly instead of failing on the string array elements.

### Changed

- Updated direct dependencies `archive` to `4.8.0` and `image` to `4.14.0`.
- Version bumped to `0.22.41+67`.

## [0.22.40] - 2026-12-22

### Fixed

- Restoring a backup no longer fails with a Drift “connection was closed”
  error when the vault locks or suspends the database during the operation.
  Auto-lock now defers closing the database while restore/sync/backup/delete is
  running, and backup restore aborts cleanly if the vault locks while a file
  picker or dialog is open.
- Native onboarding restore reopens a suspended bootstrap database before
  writing the restored vault and surfaces restore errors cleanly.
- Version bumped to `0.22.40+66`.

## [0.22.39] - 2026-12-22

### Added

- Duplicate notes: use “Duplicar” in a note’s menu, “Duplicar nota” in the
  editor menu, or “Duplicar selecionadas” in the bulk actions menu. The copy
  keeps the title with a localized “(cópia)/(copy)” suffix, body content,
  notebook, pinned state, tags, attachments with fresh IDs and remapped inline
  attachment/PDF embeds, extracted attachment text, and inline-image OCR rows.
  Reminders and version history are not copied, and trashed notes are hidden
  from the duplicate actions.
- Version bumped to `0.22.39+65`.

## [0.22.38] - 2026-12-22

### Fixed

- Biometric quick unlock no longer gets stuck on “Desbloqueando…” after
  backgrounding and resuming the app. Native biometric reads and the database
  reopen now have a 20-second timeout, late results after the timeout are
  ignored, and the auto-prompt waits longer for the returning window to settle.
- If a database reopen completes after a timed-out biometric attempt, the
  database is suspended again so the locked vault never keeps an open database
  handle.

### Changed

- Backup and sync progress is now byte-accurate: blob uploads report real
  sealed bytes, snapshot/delta uploads report JSON chunks as they are sealed and
  sent, and long JSON strings are streamed in bounded chunks without changing
  the encoded output.
- Progress checkpoints were redistributed across backup/sync phases and tiny
  updates are coalesced to keep the percentage smooth.
- Version bumped to `0.22.38+64`.

## [0.22.37] - 2026-12-22

### Added

- On-demand sync blobs: attachments, embedded images and note-version contents
  are stored once as encrypted content-addressed blobs in Google Drive's
  `ForeverNote/blobs/` folder and downloaded only when opened/restored. The
  local cache has a configurable LRU limit (`Settings → Data → Local attachment
  cache`, default 1 GB) that evicts only blobs confirmed on Drive.
- Extracted attachment text and inline-image OCR text sync independently so
  full-text search still covers notes, PDFs and images before their original
  blobs are downloaded.

### Fixed

- Sync skips downloading a newer full snapshot when the manifest proves all
  deltas it covers are already applied or pending in the current sync.
- Only one shared full snapshot is uploaded per 24 hours across devices
  (based on the newest remote snapshot instead of each device's own timer).
- Editing a note no longer re-uploads unchanged attachments/images: deltas
  reference content-addressed blobs and upload only missing hashes.
- Recovery points no longer embed already-synced heavy blobs; they keep local
  unsynced bytes and reference synced blobs lazily.
- Search indexing no longer downloads lazy attachments/images in the
  background; it waits for cached blobs or synced extracted text.
- Conflict copies are reused/updated instead of creating one copy per pending
  delta (preserving user-edited copies).
- Restoring a recovery point marks the restored state as the sync truth.

### Changed

- Sync manifest format is now v3 (lazy blobs) and snapshots are schema v8.
  Every device sharing a vault must be updated before syncing again; older
  builds reject the manifest with an unsupported-format error. Local `.fnec`
  backups remain self-contained, and old v1/v2 backups remain restorable.
- Version bumped to `0.22.37+63`.

## [0.22.36] - 2026-12-22

### Fixed

- Sync no longer piles up one copy per remote delta when a note diverged
  from the cloud: pending deltas for the same note reuse and update a single
  conflict copy (latest remote version) instead of creating a new
  `(conflito remoto ...)` / `(conflito local ...)` note for every revision.
  A conflict copy edited by the user is left untouched and a new copy is
  created instead.
- Restoring a recovery point (and adopting another vault on the web) now
  marks the restored state as the new sync truth (`syncRestoreWatermarkAt`,
  `lastSyncAt`, forced snapshot upload), matching backup restore. Previously
  the next sync after reconnecting Google Drive replayed pre-restore cloud
  snapshots and deltas over the restored data, producing a storm of conflict
  copies.
- Sync baselines remembered from uploaded/captured documents now hash the
  hydrated note content (inline images as data URIs), so notes with embedded
  images no longer false-conflict on every remote edit.
- `lastSyncAt` in the backup state is refreshed right after a restore.
- Version bumped to `0.22.36+62`.

## [0.22.35] - 2026-12-22

### Changed

- Android and web are generated from the same release again: Android
  artifacts had last been built at 0.22.21 while web had advanced through
  0.22.34, leaving the two installs on different app versions. The Android
  profile APK is now built from the same 0.22.35+61 code as the web release.
- Locked packages refreshed with `flutter pub upgrade`
  (`file_selector_android` 0.5.2+13). All direct `pubspec.yaml` dependencies
  are at the latest versions compatible with the pinned Flutter 3.47.9 /
  Dart 3.13.7 SDK; `pdfrx` 3.8.2 and `xml` 7.2.0 require Dart 3.14 /
  Flutter 3.50 and remain on their latest compatible 3.0.0 / 7.1.0 releases.
- Version bumped to `0.22.35+61`.

## [0.22.34] - 2026-12-22

### Fixed

- PDF attachments and embedded PDF previews now open in the browser through
  the browser's native PDF viewer (a blob URL loaded in an iframe) instead of
  PDFium via pdfrx, whose script injection was blocked by the app's Trusted
  Types CSP. The CSP `frame-src` allowlist now includes `blob:` for this
  self-contained viewer.
- Image attachments and images embedded in notes open in a zoomable viewer
  when clicked; inline note images are now tappable too.
- Google Drive stays connected longer on the web: the short-lived access token
  (persisted in browser secure storage until expiry) is reused across page
  reloads and renewed automatically from the next click/key interaction before
  or after expiry, restoring the connected state. Explicit Disconnect still
  clears the token and disables automatic renewal.
- Version bumped to `0.22.34+60`.

## [0.22.33] - 2026-12-22

### Added

- Attach multiple documents at once: the attach action opens a multi-file
  picker and attaches every selected file to the current note, inserting
  each attachment or PDF embed. Invalid or oversized files are reported
  individually without discarding the valid attachments selected alongside
  them.
- Drag and drop documents onto the open note in the browser to attach them.
  Files dragged from the operating system or another browser window show a
  drop hint over the editor and can be dropped as a batch; dropped files use
  the same validation, attachment, embed and save flow as the file picker.
- Version bumped to `0.22.33+59`.

## [0.22.32] - 2026-12-22

### Added

- Sync and cloud backup now report determinate progress from 0% to 100%
  across their stages (listing remote files, downloading/validating deltas
  and snapshots, merging, uploading changes, writing the manifest and
  pruning). The progress is shown as a determinate bar with percentage on
  the Backup screen and in the compact sync status chip while an operation
  is running, then cleared when it finishes or fails.
- Version bumped to `0.22.32+58`.

## [0.22.31] - 2026-12-22

### Fixed

- Google Drive on the web no longer reuses an expired GIS access token from
  memory: each check reads the plugin's expiry-aware token, so an hour-old
  token is no longer sent until the API rejects it with `invalid_token`.
  Reconnecting (or clicking Conectar) requests a fresh token.
- A rejected Drive token (`AccessDeniedException` / HTTP 401, including
  `www-authenticate: ... error="invalid_token"`) now clears the cached token
  in the Google Sign-In plugin and shows “A sessão do Google expirou. Entre
  novamente.”, returning the backup screen to the disconnected state instead
  of repeating the raw Drive error banner.
- Version bumped to `0.22.31+57`.

## [0.22.30] - 2026-12-22

### Fixed

- Web vaults created before the SQLCipher codec parameters were pinned
  (0.22.9 and earlier) can be unlocked again. Opening an existing database
  now tries the pinned SQLCipher 4 parameters first and then falls back to
  SQLite3MultipleCiphers' legacy compile-time defaults, instead of failing
  with “file is not a database” after locking or reloading. New databases
  keep the pinned parameters; legacy-key migration and adopted-restore paths
  also open old databases.
- Version bumped to `0.22.30+56`.

## [0.22.29] - 2026-12-22

### Fixed

- Table cells are editable on the web again: Quill's raw editor requests
  keyboard focus on every controller notification, so after the first
  keystroke in a cell focus jumped back to the note editor and the remaining
  characters were typed outside the table. Embed updates now suppress that
  request (`skipRequestKeyboard`) while still rebuilding the editor so the
  embed receives its new document node/offset.
- Table editing UX: cells fill the available width (no empty strip on the
  right), the focused cell gets a visible outline, rows keep a 44dp touch
  height, and Tab / Enter (`TextInputAction.next`) move focus between cells
  inside the table (Enter moves down a row and wraps) instead of escaping to
  the toolbar or leaving the note editor take focus.
- Version bumped to `0.22.29+55`.

## [0.22.28] - 2026-12-22

### Fixed

- Google Drive sign-in on web no longer has its Google Identity Services
  client blocked by the app's CSP: the Trusted Types allowlist now includes
  the policy GIS creates (`goog#html`) and `style-src` allows
  `https://accounts.google.com` for the stylesheet GIS injects
  (`/gsi/style`). Without these, the console logged
  `Creating a TrustedTypePolicy named 'goog#html' violates ...` and
  `Loading the stylesheet 'https://accounts.google.com/gsi/style' violates
  ...`, and Drive could not connect.
- Version bumped to `0.22.28+54`.

## [0.22.27] - 2026-12-22

### Fixed

- Deploys no longer run a stale `main.dart.js`: a custom
  `web/flutter_bootstrap.js` appends the build version from `version.json` to
  the entrypoint URL (`main.dart.js?v=0.22.27+53`) and never registers a
  service worker. Previously a new `index.html` (with the CSP fix that lets
  “Escolher .fnec” work) could load an old cached `main.dart.js` whose restore
  path still deadlocked on the suspended web database, leaving “Restaurando…”
  spinning forever.
- `sw_cleanup.js` also clears the old Flutter service-worker Cache Storage.
- `index.html` cache-busts `sw_cleanup.js` and `flutter_bootstrap.js` with the
  app version.
- Password key derivation (Argon2id) yields every 4096 blocks instead of the
  package default 500: identical output, about half the wall-clock time on
  web (4.0s → 2.0s in a desktop browser benchmark) and far fewer timer waits
  when the tab is backgrounded.
- Version bumped to `0.22.27+53`.

## [0.22.26] - 2026-12-22

### Fixed

- Web page reload loop after deploying a new build: browsers that still had
  a service worker registered by older Flutter builds kept being
  force-navigated on every load when the worker activated. `sw_cleanup.js`
  now runs before the Flutter bootstrap, unregisters any leftover
  root-scope service worker, and hides `getRegistration()` so the bootstrap
  never re-registers one (the app does not use a service worker for its own
  assets; sub-path registrations such as notifications are untouched).
- Web local `.fnec` file picker (“Escolher .fnec”) now works: the CSP
  `connect-src` allows `blob:`, which the file picker needs to read the
  picked file back in the same origin.
- Version bumped to `0.22.26+52`.

## [0.22.25] - 2026-12-22

### Fixed

- Web first-run restore (“Traga seu cofre de volta”) no longer spins forever:
  while no vault exists the current database is suspended and its lazy opener
  waits for the vault key that only adoption can supply, so the previous code
  deadlocked trying to capture/restore through it before adopting. Adopted
  restores on the web now always install into the restored vault’s own scoped
  database, and the backup controller also routes closed-database adopted
  restores through the separate installer when the platform supports it.
- Silent Google authorization lookups are bounded (30s): a GIS token request
  that never answers now surfaces as “no saved session” instead of leaving
  startup/refresh/download spinning forever.
- Version bumped to `0.22.25+51`.

## [0.22.24] - 2026-12-22

### Fixed

- Onboarding/locked sessions no longer touch the suspended database for
  backup health bookkeeping (the previous web write hung before auth could
  start, leaving “Conectar” spinning forever). The Google auth SDK is now
  initialized while the page loads even without an open vault, so the connect
  button opens the OAuth popup inside the user gesture.
- `AppDatabase` exposes `isClosed` so best-effort bookkeeping can skip closed
  executors safely after vault suspension/absence.
- Version bumped to `0.22.24+50`.

## [0.22.23] - 2026-12-22

### Fixed

- Web Google login has a bounded initialization timeout: if the GIS script is
  blocked or fails to load, the connect action now surfaces a clear error
  instead of leaving the backup screen processing forever.
- The Google OAuth consent popup has a timeout so a closed/blocked popup cannot
  keep the operation busy indefinitely.
- Version bumped to `0.22.23+49`.

## [0.22.22] - 2026-12-22

### Fixed

- Web Google Drive connection now uses the GIS OAuth token client directly
  (`authorizationClient.authorizeScopes`) from a single “Conectar Google Drive”
  button, opening login/consent in one popup instead of requiring a separate
  Google Identity button sign-in first. Saved-session checks on web validate the
  cached/silent Drive authorization.
- Removed the web-only split button/instruction UI that left users clicking an
  “Autorizar Drive” action that could not complete without a prior web sign-in.
- Backup health bookkeeping is best-effort and cannot leave operations stuck in
  the busy state if a settings write fails.
- Version bumped to `0.22.22+48`.

## [0.22.21] - 2026-12-22

### Reliability

- Vault adoption treats clearing the previous cached key/biometric flag as
  best-effort cleanup after the new metadata is committed, preventing a
  secure-storage hiccup from rolling back the database while metadata points at
  the new vault.
- `deleteVault` publishes the absent state immediately after zeroizing the key
  and locking the database key gate, even if secure-storage cleanup fails.
- Choosing/creating the backup folder reports errors instead of throwing.
- Version bumped to `0.22.21+47`.

## [0.22.20] - 2026-12-22

### Reliability

- Sync manifest parsing validates JSON value types and rejects empty vault IDs
  with `FormatException` instead of leaking `TypeError` from untrusted manifests.
- Restoring a corrupted recovery point now fails before creating another
  recovery point.
- The delete-all-data dialog blocks dismissal while deletion is in progress.
- Version bumped to `0.22.20+46`.

## [0.22.19] - 2026-12-22

### Performance

- Incremental sync delta capture queries only notes updated since the last
  sync (plus explicit extra IDs) instead of loading every note body, and uses a
  tiny id/trash projection for sync-mapping/tombstone filtering.
- Delta merges load full local note content only for the notes present in the
  remote delta/tombstones/aliases; untouched notes use a metadata/preview
  projection, so a one-note delta no longer reads the whole vault.
- Full snapshot merges still use the single-query path to avoid extra reads.
- Version bumped to `0.22.19+45`.

## [0.22.18] - 2026-12-22

### Fixed

- Share sheets now receive an anchor rect from the editor (required for the
  iPad popover) and export file names use the shared safe-file-name policy.
- Rapid biometric quick-unlock toggles are serialized so an enable finishing
  after a disable can no longer leave the flag enabled without a cached key.
- Preference loads no longer overwrite a setting changed while the initial
  value was still loading.
- Decrypted encrypted-snippet buffers are zeroized after decoding and both
  encrypt/decrypt dialogs guard against duplicate submissions.
- Note table embeds decode malformed/untrusted payloads defensively (bounded
  rows/columns, safe metadata types) and never throw during rendering.
- Sidebar notebook/tag create/delete, conflict resolution, reminder
  completion/deletion, recovery-key copy/save and history actions report errors
  instead of leaking unhandled async exceptions.
- Generic confirm dialogs scroll long messages; sync ignores remote deltas
  without a timestamp after a restore watermark.
- Version bumped to `0.22.18+44`.

## [0.22.17] - 2026-12-21

### Reliability

- Tag and notebook first-use creation is serialized, so concurrent callers can
  no longer trip the tag UNIQUE constraint or create duplicate notebooks.
- App preferences (theme, locale, auto-lock, privacy, sync settings) and backup
  bookkeeping are written as internal operations: toggling a setting or saving
  a backup no longer marks pending sync/local changes. Failed preference writes
  roll back their optimistic UI state.
- Saved searches now wait for the initial load before saving/removing (preventing
  stored searches from being overwritten on startup), tolerate malformed setting
  rows, and report write failures instead of throwing.
- Backup restore onboarding rejects oversized local/Drive backups earlier,
  guards re-entry and disables credential fields while restoring.
- Vault metadata parsing converts malformed JSON value types into a
  `FormatException` instead of leaking `TypeError` from untrusted backup headers.
- Reminder edit dialog shows the edit title/error, and tag picker/reminder/
  history deletion failures are reported without unhandled async errors.

### Fixed

- Link insertion validates against the shared URL policy (blocked schemes such
  as `tel:`/`javascript:` are no longer stored as broken links), and invalid
  stored YouTube video IDs are rejected before opening the player; insertion
  index/length are clamped to the document.
- Attachment names are sanitized on file/bytes ingest, attachment save, and
  sync merge; extracted attachment text truncation is surrogate-safe.
- Version bumped to `0.22.17+43`.

## [0.22.16] - 2026-12-21

### Fixed

- Search snippets and source offsets now map folded text back to the original
  string, so highlighted ranges stay aligned with decomposed accents (NFD) and
  length-changing case folds (also fixes PDF page lookups for those texts).
- Selective `.fnec` exports include tag `updatedAt`, preserving last-write-wins
  metadata on restore.
- Restore onboarding rejects oversized local/Drive backups before downloading,
  guards against concurrent restores, disables credential fields while busy, and
  tolerates short vault IDs in the preview.
- The PDF theme future is cleared after a failed asset load so a later export
  can retry instead of failing for the rest of the session.

### Performance

- Note history lists project summary metadata and load a version's content only
  when restoring; internal-link resolution queries only note titles/ids.
- Snapshot/streaming restore creates pending attachment-text rows from metadata
  instead of loading every attachment blob; Evernote import deduplicates using
  only title/createdAt/plainText projections.
- Storage analysis scans note/version content in bounded chunks and counts
  trashed notes in SQL instead of loading every trashed row.

### Accessibility

- Compact editor header controls, attachment action menus, sidebar add button,
  save retry and tag controls now meet a 44 px touch target while keeping the
  compact header within its height budget.
- Version bumped to `0.22.16+42`.

## [0.22.15] - 2026-12-21

### Performance

- Database hot read paths project only the columns they need instead of loading
  full note content: active-note lists, backlink lookup, search matches, sync
  id backfill, inline-image scanning, and pending attachment IDs. Note version
  snapshots compare/prune metadata without loading historical blobs.
- Added schema v17 indexes for hot filters/sorts (notes list/trash/notebook/
  updated/title, note tags, attachment metadata/status, note versions, reminders,
  conflicts, recovery points, sync ids) and enabled SQLCipher WAL mode on native.
- `allActiveNotesProvider` is now `autoDispose`, and the note editor subscribes
  to Quill document changes instead of rebuilding on every cursor move.
- Local streaming backup restore no longer downloads the whole file first;
  the streaming JSON parser keeps an incremental scan cursor so large values
  are not rescanned on every chunk; snapshot metadata lookups use sets instead
  of quadratic list scans.
- Search startup scans only notes that actually embed inline images and loads
  pending attachment blobs one at a time; inline image embeds decode once per
  source and keep a stable `Uint8List` for Flutter's image cache.
- Image resizing/encoding moves to `compute`; PDF page rendering uses a single
  scale factor preserving aspect ratio; date formatters are cached; note
  previews bound input before regex work; quick switcher lowercases note bodies
  lazily; truncation is surrogate-safe.
- Version bumped to `0.22.15+41`.

## [0.22.14] - 2026-12-21

### Security and privacy

- `UrlPolicy` parses IPv4 (decimal/octal/hex/shortened) and full IPv6 literals
  (expanded loopback, IPv4-mapped, zone IDs) so private/reserved targets can no
  longer bypass the https/loopback policy via non-canonical spellings.
- Vault storage cleans up orphaned cached-key generations, checks marker
  writes, separates metadata write/fallback cleanup, and propagates secure
  metadata delete failures in release builds. `DatabaseKeyStore` distinguishes
  storage read errors from an absent key, and a failed web key-gate unlock no
  longer poisons later unlock attempts.
- Vault creation and password changes reject concurrent submissions and disable
  their fields while busy; the recovery-key dialog clears the clipboard on close.
- Auto-lock now dismisses root-navigator overlays/dialogs so they cannot remain
  above the unlock screen.
- Recovery point restore uses the operation coordinator and busy guards; point
  deletion requires confirmation and listing no longer loads snapshot blobs.

### Reliability

- Backup/export actions share a combined busy gate; local/folder exports and
  automatic folder backups run through the operation coordinator with the
  operation-in-progress flag set.
- Drive requests retry transient network exceptions (connection/timeout/
  `ClientException`) with backoff; desktop OAuth keeps refresh tokens on
  transient failures and only clears them on rejected grants; failed Google
  Sign-In initialization can retry.
- Reminder updates roll back the database row if rescheduling fails; recurrence
  uses calendar-day arithmetic (DST-safe), supports far-past reminders, and
  ignores unknown recurrence values.
- Tag/template tombstones respect newer local edits and allow newer remote edits
  to resurrect locally deleted items; deletion tombstones cover clock-skewed
  future updates.
- Trash failure no longer pops the note page; creating notes clears hiding
  structural filters and honors “No notebook”.
- Web clip/quick capture/reminder dialogs block dismissal while busy and guard
  against duplicate submission.
- Markdown tables round-trip backslashes/escaped pipes, table truncation
  metadata survives encode/decode, and import placeholder tokens use a
  collision-free per-import nonce.
- Search indexing is single-flight (no concurrent duplicate OCR/PDF drains),
  reports attachment failures without uncaught async errors, decodes inline
  image JSON once per note, and supports non-Latin text/decomposed accents.
  Editor saves no longer re-run image indexing for text-only notes.
- Time-relative note filters refresh while active.
- Version bumped to `0.22.14+40`.

## [0.22.13] - 2026-12-21

### Fixed

- Restoring an older backup is no longer undone by the next sync: the restore
  now records a restore watermark, resets the cloud snapshot timer so a fresh
  snapshot is uploaded, and skips pre-restore remote snapshots/deltas. A failed
  vault adoption rolls back metadata/key-gate state to the previous vault.
- Inline image media hashes are canonical (data-URI whitespace/base64 variants
  normalize before hashing, with a v16 migration re-keying legacy blobs and
  version references), so a backup created on one device validates on restore.
- Editor disposal flushes the latest edits even when a save is in flight, and
  internal-link annotations no longer make the editor look permanently dirty
  (conflict resolution/sync reload work on notes containing `[[links]]`).
- Sync manifest publishing stays within the readable size limit (coverage is
  consolidated onto the newest snapshot and oversized old delta entries are
  dropped), and `publishAfterRestore` preserves/advances the remote sequence
  instead of resetting it to 1.
- Note versions restored from backups are validated and link-sanitized, and
  plain text previews are recomputed instead of trusted from the backup.
- Encrypted-snippet scrubbing also removes affected note conflicts and
  detects secrets with quotes/backslashes inside recovery points.
- Version bumped to `0.22.13+39`.

## [0.22.12] - 2026-12-21

### Fixed

- Biometric auto-prompt no longer fires while the Android activity is still
  inactive during the return from background. The unlock screen waits a beat
  for the resumed lifecycle state before prompting, retries once after a
  transient failure, prompts again after a real background/foreground cycle
  without looping after system dialogs, and ignores stale prompt results from
  an attempt abandoned by backgrounding.
- Only permanent biometric errors (biometrics removed, hardware absent,
  permanently invalidated/missing protected key) clear the cached key. Android
  `ERROR_NOT_AVAILABLE` (14), temporary hardware unavailability, iOS
  interaction-not-allowed errors and unknown plugin failures keep quick unlock
  available instead of removing the fingerprint option.
- The password, recovery-key and biometric paths no longer block each other:
  password unlock works while an OS biometric prompt is still pending, and a
  late biometric result cannot override a successful password unlock.

### Changed

- Recorded in `AGENTS.md`, `README.md`, and docs that Android test/device
  builds must always be `fvm flutter build apk --profile
  --dart-define-from-file=dart_defines.json` (profile AOT, never debug JIT,
  and never without the OAuth dart-defines), with the APK copied to
  `build/dist/` and `~/Desktop/`.
- Version bumped to `0.22.12+38`.

## [0.22.11] - 2026-12-21

### Fixed

- Biometric quick unlock no longer prompts forever on Android: the
  bootstrap recreated the whole provider scope on every database
  reopen after a successful unlock, disposing the vault controller,
  which re-locked the vault and auto-prompted for the fingerprint
  again (neither fingerprint nor password unlock could stick). The
  bootstrap now keeps one stable scope and swaps the database
  instance through a notifier, and the one-shot database readers
  (theme, locale, saved searches, backup session/file settings) now
  watch the database provider so they reload after unlock instead
  of racing the lock-time close.
- Version bumped to `0.22.11+37`.

## [0.22.10] - 2026-12-20

### Fixed

- Adopted-restore cancellation no longer destroys the previous vault:
  cancelling between restoring the new snapshot contents and adopting the
  vault metadata now rolls back to the previous contents (the streaming
  restore path already behaved this way).
- A missing local database key no longer masquerades as corruption:
  opening an existing encrypted database without a stored key now fails
  with the real cause and tells the user to restore a backup, and native
  open verifies the database is readable immediately.
- Sync manifests (`.fnmn` v2) bind the vaultId into the sealed header and
  AAD; legacy v1 manifests remain readable. Manifest sequences are now a
  pure counter, so a device clock set far in the future can no longer
  inflate the sequence and make legitimate remotes look like rollbacks.
- External image downloads now follow the web clipper's URL policy
  (https-only outside loopback, every redirect hop revalidated,
  private/reserved IP literals rejected) and derive the MIME type from
  the payload's magic bytes instead of trusting response headers.
- ENEX import applies the per-attachment size cap to every resource, and
  attachment names from backups, imports and sync are sanitized at
  ingest before they can reach a file saver or the share sheet.
- Best-effort failures (search indexing, OCR, reminder scheduling,
  post-restore steps) are counted and shown in Settings instead of
  failing silently.
- On web, an adopted restore whose target database only opens with the
  legacy stored key now rekeys that database in place instead of
  deleting it.
- Locking the vault now actually closes the local database connection
  (reopened on unlock), instead of only hiding the UI; a background
  operation no longer leaves the vault unlocked until the grace cap
  expires once it finishes.
- Credential revocation can no longer be rolled back through an old
  `vault.json` copy: vault metadata carries a monotonic version bumped on
  every rewrap, the sealed sync manifest records its hash + version, and
  devices refuse syncs against older, newer or mismatched metadata.
- New recovery keys carry a checksum character so transcription typos are
  detected locally; legacy 52-character keys still work.
- Fixed dialog overflows when an inline error appears (reminder, template
  editor, web clipper, change-password and regenerate-recovery dialogs
  are now scrollable). Face ID/Touch ID permission text is localized
  (en/pt-BR `InfoPlist.strings`).

### Changed

- Removed the `winrt_ocr_flutter` dependency: its "All Rights Reserved"
  license does not permit redistribution. Windows OCR is currently
  unsupported (graceful no-op) until a permissively licensed binding
  replaces it.
- Release workflow hardening: Google secrets scoped per job behind the
  `release` environment, `persist-credentials: false` on all checkouts,
  no pub cache in signing jobs, pinned Chocolatey unzip, HTTPS timestamp
  service, a web release job, Android AAB alongside the APK, per-artifact
  SHA-256 checksums, and a release gate that also builds web and runs
  the Trusted Types check.
- Internal structure: the backup controller's sync-manifest cluster moved
  to `SyncManifestService`, note-editor widgets split into their own
  files, three `AppDatabase` sections became part-file extensions, the
  provider barrel now re-exports every provider file, and the analyzer
  enforces `avoid_print` + `unawaited_futures`.
- Version bumped to `0.22.10+36`.

### Security

- Unreadable sync manifests now fail closed. Previously, a corrupt
  manifest silently skipped the credential-rollback check in
  `assertRemoteVaultMatches`; now a well-formed manifest that fails to
  open is always refused, and a structurally corrupt file is only
  repairable by a backup when the remote `vault.json` is exactly this
  device's metadata (same version and hash).
- Artifacts are only blessed into a first (or legacy) sync manifest
  after proving they belong to this vault: sealed-header `vaultId`
  check plus full payload authentication under the master key while
  streaming. Previously they were blessed by SHA-256 alone, and
  `publishAfterRestore` discarded ciphertext without authenticating it.
- `vault.json` and sync-manifest downloads are capped at 1 MiB while
  streaming instead of buffering arbitrarily large remote files.
- SQLCipher and SQLite3MultipleCiphers codec parameters are pinned in
  code (compatibility 4, 4096-byte pages, 256,000 KDF iterations,
  HMAC/PBKDF2-SHA512) and applied before the key on native and web, so
  library upgrades cannot silently change the parameters existing
  databases were created with.
- Imported KDF parameters now have downgrade floors: below 16 MiB of
  memory, below 2 iterations, or a derived length other than 32 bytes
  is rejected as malformed metadata (vaults and snippets this app
  writes always use 64 MiB / 3 iterations). Ceilings were tightened.
- New passwords (vault creation/change, encrypted snippets) face a
  256-character maximum and a denylist of extremely common passwords,
  on top of the 12-character minimum.
- Unlock attempts are serialized and throttled: after 5 consecutive
  password/recovery failures, attempts are refused for a cool-down
  starting at 10 seconds and doubling per failure (capped at 5
  minutes). Biometric unlock is exempt (the OS throttles it).
- Key hygiene: derived `SecretKey`s are destroyed after use in vault
  wrapping/unwrapping, sealing, and snippet encryption; vault sessions
  hand out copies of the master key so locking (which zeroizes the
  controller's bytes) can no longer corrupt an in-flight backup/sync.
- `databaseProvider` no longer defaults to a plaintext database: it
  fails closed until the encrypted bootstrap database is installed in
  `main()`, so a forgotten override cannot run unencrypted silently.
- Vault-wide master-key rotation and wrapping the native SQLCipher key
  under the master key remain planned migrations (design recorded in
  `docs/SECURITY.md`); new vaults and backups are unaffected.

## [0.22.9] - 2026-12-19

### Fixed

- Sync no longer gets stuck when a remote delta or snapshot is missing from the
  authenticated sync manifest. The manifest is re-read before writing,
  verified after upload with retries that merge concurrent updates from another
  device, and local uploads stay recorded until the manifest commits so a
  failed sync does not leave orphan artifacts.
- Unlisted remote artifacts are never applied, but they no longer block the
  sync with "remote file is not listed in the sync manifest": they are skipped
  until the device that uploaded them republishes its own applied delta or
  matching snapshot into a new manifest.

### Changed

- Version bumped to `0.22.9+35`.

## [0.22.8] - 2026-12-19

### Added

- Inline attachment embeds for all file types in notes: images render inline,
  text files show a content preview, PDFs keep their rendered preview, and
  other formats show a file card that opens in the attachment viewer.
- Attaching any file now inserts its embed automatically at the cursor, and
  existing attachments of any type can be inserted from the attachment menu.
  Legacy `pdf_attachment` embeds remain compatible.
- Text, HTML, Markdown and PDF exports use an `[anexo]` placeholder for generic
  attachment embeds.

### Fixed

- Attachments no longer appear only as bottom-bar chips; image, PDF, text and
  other attached files are visible in the note body.

### Changed

- Version bumped to `0.22.8+34`.

## [0.22.7] - 2026-12-19

### Added

- Inline PDF attachments in notes: attaching a PDF inserts a rendered preview
  at the cursor, existing PDF attachments can be inserted from the attachment
  menu, and full-screen viewing remains available.
- PDF embeds render in template editing, and text/HTML/Markdown/PDF exports use
  a readable `[PDF anexado]` placeholder.

### Fixed

- Embedded inline images in HEIC/HEIF, BMP, AVIF, TIFF and ICO formats, plus
  image data URIs with MIME parameters, render again instead of being blocked.
- Image attachments infer `.heif` MIME types correctly and normalize supplied
  image MIME types.
- The note attachments bar stays in a single compact horizontally scrollable
  row instead of stacking vertically on narrow screens.

### Changed

- Version bumped to `0.22.7+33`.

## [0.22.6] - 2026-12-19

### Added

- Backup health center with persisted last attempt/success/error, Drive space
  usage, and a safe restore test in a disposable database.
- Reminder center with overdue/upcoming sections, snooze, editing, recurrence
  (daily/weekly/monthly with month-end clamping), notification taps that open
  the note, and local notification rescheduling.
- Saved searches, structural filters (no notebook/tag, attachments, overdue
  reminders, updated within 7/30 days) and configurable note sorting.
- Selective encrypted `.fnec` export by notebook/selection and portable ZIP
  export with Markdown, HTML, attachments and manifest.
- Multi-select notes with bulk pin/move/tag/trash/restore/export actions and a
  single aggregated undo.
- `Ctrl/Cmd+K` quick switcher, clickable `[[Note]]` internal links and locally
  computed backlinks.
- Storage manager with largest notes/attachments, SHA-256 duplicate groups,
  orphan media cleanup and optional 30/90-day trash purge.
- Quick capture shortcut/dialog, Android share target, iOS
  `forevernote://capture` URL scheme and a Manifest V3 browser extension.
- Named history checkpoints with a text diff preview before restoring; pruning
  preserves checkpoints outside the regular 50-version retention.
- Streaming `.fnec` v2 backups with chunked AES-256-GCM frames, bounded
  Base64/JSON generation, streaming gzip/decompression, incremental folder
  writes, resumable Google Drive upload streams with incremental SHA-256,
  header-first streaming decryption and browser Compression/Decompression
  Streams on web. Version 1 backups remain readable.
- Content-addressed media blobs for history, snapshots, deltas and recovery
  points, with `fnmedia:` references and migration of older inline versions.
- Fuzz/property resilience tests, scale smoke benchmarks, and reproducible OSV
  and license audit scripts/reports.

### Fixed

- Delete-all now serializes with sync/restore/backup through an operation
  coordinator, cancels pending notifications and prevents a paused sync from
  recreating deleted data.
- Inline snippet encryption no longer leaves plaintext in history versions or
  recovery points/backups, and history/backup management surfaces the warning.
- Restoring another vault now validates the document in a staging database,
  protects unrelated cloud manifests and installs the restored vault into its
  own scoped web database before atomic adoption.
- Snapshot and delta purposes are bound to the authenticated header and AAD;
  manifests carry artifact IDs/names/kinds/hashes/sequences and sync rejects
  replaced, unlisted or tampered remote files before local mutation.
- Database key storage fails closed on secure-storage read failures and removes
  legacy weak fallback copies after secure migration.
- Autosave stops after a failed write with explicit retry, conflict resolution
  flushes pending edits first, and sync/restore writes no longer trigger
  spurious follow-up change syncs.
- Recovery key regeneration is confirmed before metadata is written and blocks
  accidental dismissal while pending.
- Sync baselines cover notebook/pin/trash/tag/attachment changes and per-note
  revisions; exact revisions are rejected, unknown tombstones are recorded,
  permanent deletion/empty-trash are transactional, and a seeded welcome
  notebook yields to an older remote rename.
- ENEX import is transactional with rollback, preserves timestamps, keeps
  orphan inline images and enforces file-size limits before parsing; search
  queries quote tokens safely and long applied-delta lists are no longer
  truncated.
- Oversized attachment/clip/image handling streams and enforces limits before
  buffering; HTML export/import and the web clipper sanitize remote/file media,
  scripts and unsafe links; only embedded `data:image` content renders by
  default with explicit bounded remote download.
- Table truncation is surfaced to the user and add-row/add-column controls are
  disabled at limits; search input is debounced and editor toolbar/accessibility
  issues (text scale up to 200%, contrast, focus and 44px targets) were fixed.
- Web YouTube embeds are CSP-safe without thumbnails before tap; web reminders
  and clipping clearly expose unsupported background/CORS capabilities; macOS
  folder access persists security-scoped bookmarks and automatic folder backup
  errors surface in Settings.
- Release hardening: Android release builds fail without
  `android/key.properties`, official OAuth/signing workflows validate
  artifacts, macOS Release uses Developer ID with hardened runtime, GitHub
  Actions are SHA-pinned and Gradle wrapper checksum verified, self-hosted
  Tesseract OCR runs under CSP + Trusted Types with SRI, and hosting headers
  deny framing.
- Removed duplicate JSON/base64 memory copies and fixed note editor navigation
  when permanent deletion is cancelled or when there is no back route.

### Changed

- Version bumped to `0.22.6+32`.

## [0.22.5] - 2026-12-19

### Added

- Privacy shield that always covers the app content when it leaves the
  foreground, protecting notes from the OS app switcher and background
  snapshots.
- Android option to block screenshots and app-switcher thumbnails
  (`FLAG_SECURE`), enabled by default and persisted in Settings.

### Fixed

- Legacy database upgrades from v1 now succeed: sync identities are backfilled
  only after every table exists, and `ALTER TABLE` steps no longer try to add
  columns already created by the current table schema.
- Restoring another vault on the web while unlocked now installs the restored
  document into that vault's own scoped encrypted database and reloads the app
  instead of writing it into the previously unlocked vault's database.
- The web bootstrap no longer deletes or overwrites another vault's
  `forevernote.encrypted` database during a pending plaintext migration, and
  only removes the legacy database when it is really plaintext.
- Android scheduled reminders now fire and survive reboots: the notification
  and boot receivers required by `flutter_local_notifications` are declared in
  the manifest.
- Locking the vault removes unlocked content on the first frame instead of
  fading it out over the unlock screen, and the vault controller no longer
  updates state after disposal.

### Changed

- YouTube embeds show a local placeholder until tapped; no thumbnail is
  requested from Google when opening a note.
- Version bumped to `0.22.5+31`.

## [0.22.4] - 2026-12-19

### Added

- Sync button in the note editor header that saves the current edit first,
  shows progress, reloads content merged from the cloud, and reports the
  result or error.

### Fixed

- Remote deltas are applied oldest-first instead of newest-first, preventing
  an older delta from rolling back a note that was edited and synced more than
  once before another device synced (such as a table created on Android
  disappearing after syncing on Mac).
- Per-note revisions are stored with sync baselines so out-of-order remote
  versions are ignored without a false conflict, while legitimate edits with
  skewed timestamps are still applied.
- Local edits whose timestamp is older than the last sync are also uploaded by
  comparing their content hash with the sync baseline.
- The note editor refreshes when a sync changes the open note without
  discarding unsaved typing, and the conflict banner adapts to narrow phone
  screens instead of overflowing.

### Changed

- Version bumped to `0.22.4+30`.

## [0.22.3] - 2026-12-19

### Added

- The unlock screen requests biometrics automatically once when quick unlock is
  enabled and available, while keeping the biometric button available. The
  password field receives focus if the prompt is dismissed, and dismissing the
  OS biometric prompt no longer invalidates the cached quick-unlock key.

### Changed

- Version bumped to `0.22.3+29`.

## [0.22.2] - 2026-12-19

### Fixed

- Android note editor uses a single-row compact header on narrow screens,
  smaller title typography, and a denser formatting toolbar. While the
  keyboard is open, the action header collapses and the title becomes a single
  line so more of the note stays visible.

### Changed

- Version bumped to `0.22.2+28`.

## [0.22.1] - 2026-12-19

### Fixed

- Android restores an existing Google Drive session in the background without
  the Credential Manager account popup, and remembers an explicit disconnect so
  the app does not silently reconnect on later launches.
- Sync no longer merges a device's own snapshot back into itself and uses
  per-note content baselines to avoid false conflict copies from stale remote
  snapshots, replay, clock skew, or same-second timestamps. Real concurrent
  edits still preserve both versions.

### Changed

- Version bumped to `0.22.1+27`.

## [0.22.0] - 2026-12-19

### Added

- Rich editor dialog for editing note templates: rename, change the title, and
  edit the formatted content (including tables) from the template picker.
- Undo action after removing an attachment, restoring its bytes, pending
  search text extraction, and clearing its sync tombstone.
- Vault-scoped IndexedDB databases on the web: restoring another vault into a
  browser that still holds a previous encrypted database opens a new database
  for the new vault while preserving the old one untouched.
- Manual `workflow_dispatch` runs in CI and downloadable web and Android build
  artifacts.

### Changed

- Version bumped to `0.22.0+26`.

## [0.21.0] - 2026-12-18

### Added

- Localized first-run content: the welcome note, default notebook, and default
  templates are seeded in the device language, and the app resolves the device
  locale before opening the database.
- Recovery point reasons are displayed in the active app language.
- Table cells support keyboard navigation: Tab/Shift+Tab cycles through cells,
  selecting the next cell, and the mobile Next action advances to the following
  cell.
- Moving a note to the trash now shows an Undo action in the snackbar.
- Google Drive requests retry transient failures (429/500/502/503/504) with
  configurable exponential backoff.
- Search supports quoted exact phrases in FTS and multi-term/phrase matching in
  the non-FTS fallback.
- Tooltips on the sidebar add buttons and tag remove controls.
- Permanent `Windows build artifact` workflow with manual dispatch and dynamic
  artifact names from `pubspec.yaml`.

### Changed

- Version bumped to `0.21.0+25`.

## [0.20.0] - 2026-12-18

### Added

- Toggle the header row on an existing table without recreating it.
- PDF export now renders tables as a bordered grid with a shaded header row
  instead of flattening them into plain text lines.

### Fixed

- Dates and times now follow the selected app language in English and
  Portuguese instead of always using the Brazilian locale.
- The trash view header now wraps the note count and Empty action instead of
  overflowing on narrow panels.

### Changed

- Version bumped to `0.20.0+24`.

## [0.19.0] - 2026-12-18

### Added

- Editable tables in the note editor: insert a table from the toolbar with the
  desired rows, columns, and optional header row; edit cells inline; add or
  remove rows and columns; and remove the table. Tables are included in search,
  Markdown/HTML import and export, and PDF export.
- Audit hand-off package with scope, formats, file map, reproducible checks,
  accepted risks, and reviewer questions in `docs/AUDIT_PACKAGE.md`.
- Device integration coverage for SQLCipher (fresh database and legacy
  plaintext migration) and platform OCR (`integration_test/native_services_test.dart`).
- Error-path uniformity tests proving wrong credentials, tampered payloads, and
  AAD mismatches return fixed messages without leaking secrets.
- Reproducible browser Trusted Types verification script
  (`tool/check_web_trusted_types.mjs`) and CI step for the release web build.

### Fixed

- Checklist items are easier to remove: pressing backspace at the start of a
  checklist line clears the checklist formatting, and the checklist toggle stays
  visible in the compact toolbar.
- Search fallback treats `%` and `_` as literal characters instead of SQL LIKE
  wildcards when FTS is unavailable.
- Markdown import detects headerless tables exported by ForeverNote instead of
  adding an empty header row.
- English UI now localizes the note count, the tag picker apply button, import
  screen defaults/messages, attachment toast, and folder picker label.
- The web clipper sends the current app version in its User-Agent instead of a
  stale `0.13` version.
- Tapping a table cell now focuses the cell instead of allowing the rich-text
  editor gesture handler to take focus back.
- Restoring another vault now clears the cached biometric master key and
  disables quick unlock, preventing a stale key from being used with the new
  vault metadata after a restart.
- Encrypted snippet creation rejects text over 1 MB and hints over 120
  characters before encrypting, instead of producing an embed that cannot be
  decrypted or parsed later.
- Restoring a backup or recovery point now clears stale FTS matches and rebuilds
  the search index, including pending PDF/OCR extraction rows for restored
  attachments and inline images.
- A local `.fnec` export or manual backup no longer postpones the 24-hour cloud
  snapshot (tracked separately as `lastCloudSnapshotAt`).
- An explicit backup no longer overwrites a valid manifest sealed for another
  vault; a structurally corrupt manifest can still be repaired.
- Google Drive snapshot and delta listing now follows pagination tokens instead
  of truncating after the first page.
- Reminder changes (create, edit, completion, deletion) are included in sync
  deltas and merged across devices; notification scheduling is refreshed after
  sync and restore.
- Deleting an attachment now propagates to other devices through an attachment
  tombstone, while an attachment omitted from a partial snapshot is still
  preserved. Attachment IDs are preserved during merges.

### Changed

- Version bumped to `0.19.0+23`; a consistency test now keeps
  `pubspec.yaml`, `AppConfig`, README, and CHANGELOG versions in sync.
- Reminders table schema is now version 11 (nullable `updatedAt` for sync
  ordering); backup snapshot schema is version 6.
- macOS CI runs the app, OCR/PDF, and native SQLCipher/OCR integration tests;
  the web CI job verifies Trusted Types enforcement in Chromium.
- Validation performed on iOS Simulator (app flow, SQLCipher fresh/migration,
  Apple Vision OCR image + scanned PDF), Android Emulator (app flow, SQLCipher
  fresh/migration, Tesseract OCR), and headless Chromium (Trusted Types).

### Security

- The web build now enforces Trusted Types (`require-trusted-types-for 'script'`)
  with an allowlist limited to the policies used by Flutter (`flutter-js`,
  `flutter-engine`), Google Sign-In (`gis-dart`), and the pinned Tesseract.js
  loader (`flutter-tesseract`). Inline scripts were removed from `web/index.html`
  and `script-src` no longer allows `'unsafe-inline'`.
- Quick unlock now stores the cached master key in OS-biometric-bound storage:
  Android Keystore AES-GCM with per-operation strong-biometric authentication,
  and Apple Keychain device-only items with `biometryCurrentSet`. The app-level
  `local_auth` prompt was removed from the key-read path; legacy unprotected
  cached keys are deleted on startup and recreated under the protected store.
  Quick unlock is no longer offered on Windows (password-only).

## [0.18.1] - 2026-12-17

### Fixed

- Google Drive no longer opens the Google sign-in or consent screen automatically on startup when an account has no Drive authorization. Silent restore and sync only reuse existing authorization; sign-in and consent are requested only from the explicit “Connect Google Drive” action. If authorization expires while connected, the backup screen returns to the disconnected state with an in-app error.
- The first sync creates `ForeverNote` at the root of the user's My Drive, with every backup and sync file kept inside its `ForeverNote/snapshots` and `ForeverNote/deltas` subfolders. Delete-all-data no longer creates the folder when it is absent.
- Google Drive folder lookup no longer filters by `'root' in parents`, which returns nothing under the `drive.file` scope and caused a new empty folder to be created on each launch (breaking sync between Android and macOS). Existing folders are reused and new ones are explicitly created at the Drive root.
- Android biometric quick unlock now declares `USE_BIOMETRIC`, uses AppCompat themes required by the biometric prompt, only offers the option when biometrics are enrolled, prompts for biometrics only (no device PIN fallback), surfaces plugin errors instead of failing silently, and keeps the biometric type after unlocking.
- Quick unlock is no longer offered after a password unlock when the cached key could not be written to secure storage.
- English UI now translates “Desafixar”, the search-source labels (note, PDF, image, attachment), and the recovery-key acknowledgement. A test now fails if a literal `tr(...)` key is missing from the English map.
- The database-open error screen offers a “Try again” action instead of leaving the app stuck.
- macOS Keychain Sharing now includes `$(AppIdentifierPrefix)com.google.GIDSignIn`, fixing Google Sign-In keychain errors on macOS.

### Changed

- Android release builds read signing settings from `android/key.properties` (gitignored) and fall back to the debug key only when the file is absent; AppCompat was updated to 1.7.1.
- The web build now ships a Content Security Policy and pins the Tesseract.js CDN script with a Subresource Integrity hash.
- Compatible transitive dependencies were updated, and Drift's multiple-database warning is disabled in tests.
- Providers were split into `core/app_providers.dart`, `features/settings/settings_providers.dart`, and `features/backup/backup_controller.dart` (exported through `providers.dart`), and sync steps were extracted into focused helpers.

### Documentation

- Documented the post-quantum posture: the vault uses only symmetric primitives (AES-256-GCM, Argon2id, HKDF-SHA256), with no RSA/ECC key exchange, and future sharing envelopes are planned as hybrid X25519 + ML-KEM-768.
- Added nonce/salt uniqueness argument, key rotation and compromise procedures, and the biometric cache residual risk to `docs/SECURITY.md` and `docs/SECURITY_AUDIT.md`; CI now runs the web crypto test and the macOS integration test.

## [0.18.0] - 2026-12-13

### Changed

- Decrypting an encrypted snippet now replaces the block with the original text inside the note (editable notes). Read-only notes keep the preview dialog.
- The plaintext is indexed and exported only after the user chooses to decrypt it; while encrypted, it stays out of the search index and exports.

## [0.17.2] - 2026-12-13

### Fixed

- The web build now uses the Web OAuth client instead of the host OS client ID.
- macOS Google sign-in is configured with the development team, Keychain entitlement, and the iOS OAuth client URL scheme.

### Notes

- The macOS development build requires the Apple ID/team to be signed in in Xcode (`9QS537GR6W`) so automatic signing can create the provisioning profile.

## [0.17.1] - 2026-12-13

### Fixed

- Google Drive now reports “configured” only when the current platform has its own OAuth client ID, so the backup screen shows the correct setup hint.

## [0.17.0] - 2026-12-13

### Added

- Backup to a chosen folder on macOS, Windows, and Linux, with an optional daily automatic backup.
- Use a Google Drive (or OneDrive) desktop folder to sync encrypted `.fnec` backups without OAuth.
- The selected folder and automatic backup setting are persisted.

### Notes

- Folder backups are snapshots, not live sync. On Android/iOS, use “Salvar backup em arquivo” and restore the downloaded `.fnec`.
- On sandboxed macOS, the folder permission may need to be granted again after restarting the app.

## [0.16.1] - 2026-12-13

### Changed

- The iOS and macOS bundle identifier is now `com.forevernote`, matching Android and the Google OAuth client.

### Notes

- An existing iOS/macOS install with `br.com.forevernote.forevernote` is a different app identity. Export a backup before switching; local data is not migrated automatically.

## [0.16.0] - 2026-12-13

### Added

- Windows image OCR through the native `Windows.Media.Ocr` engine.
- PDF page-aware search: results show the page and open the PDF at the matched page.
- Formal Argon2id and NIST AES-256-GCM test vectors.
- Security audit checklist covering key derivation, AEAD, payloads, storage, sync, and open items.

### Changed

- Added `winrt_ocr_flutter` and regenerated the Windows plugin registrant.
- PDF extraction stores page offsets alongside the extracted text.

## [0.15.0] - 2026-12-13

### Added

- Cloud sync status in the sidebar and per-note sync badges (synced, pending, offline, local only, error).
- Automatic sync retry when connectivity returns, and an offline/local state that explains that changes will sync later.
- Conflict review: both versions are preserved, a banner appears inside the note, and a colored side-by-side view allows restoring the local or cloud version.
- Search result snippets with highlighted matches from note text, PDFs, and OCR images, labeled with the source.
- In-app viewer for PDF, image, and text attachments.
- YouTube embeds with an in-app player on Android, iOS, macOS, and the web; Windows opens the video in the browser.
- Face ID, fingerprint, iris, and generic biometric labels on the unlock screen, with password entry always available.

### Changed

- Updated dependencies to the latest versions compatible with Flutter 3.47.9: `pdfrx` 3.x, `connectivity_plus`, and `youtube_player_iframe`.

### Security

- Restoring a conflict records the previous note version first, so both versions remain recoverable.

## [0.14.0] - 2026-12-13

### Added

- Full-text search with SQLite FTS5 and a LIKE fallback, covering note titles, note text, PDF text layers, and OCR of images embedded in notes or attached files.
- On-device OCR: Apple Vision on iOS/macOS, Tesseract on Android, and Tesseract.js on the web.
- PDF text extraction with PDFium; scanned PDF pages can be OCRed.
- Per-snippet encrypted text blocks with Argon2id + AES-256-GCM and an independent password per snippet.
- Reindex action for PDF and image attachments.

### Security

- Encrypted snippets are never indexed or exported in plaintext.
- Search indexes and OCR text remain inside the encrypted database.

## [0.13.0] - 2026-12-13

### Added

- English and Brazilian Portuguese localization, defaulting to the device locale with a manual override.
- Professional repository structure, contribution guide, security policy, architecture guide, and CI.
- Automatic sync while the app is open and after local changes.
- Delete-all-data flow with an uppercase `DELETE` confirmation, including the Google Drive folder.
- Sync delta retention and authenticated rollback detection.
- Web clipper for turning a URL into a note.
- Note reminders with local notifications.

### Changed

- The Android application ID is now `com.forevernote`.
- Dependencies were updated to the latest compatible versions.
- Code comments and documentation are in English.

## [0.12.0] - 2026-12-13

### Added

- Encrypted web database using SQLite3MultipleCiphers (WASM), with a key derived
  from the vault master key and kept only in memory.
- Automatic recovery points before sync and restore.
- Note version history with restore.
- Automatic sync on open/resume.
- Configurable full-snapshot retention.
- Sealed-upload validation and download size verification for Google Drive.

### Changed

- Remote deletions now move notes to the local trash instead of deleting them.
- Attachments are merged and never removed by an incomplete remote snapshot.
- Conflict detection tolerates same-second edits.

### Fixed

- Interrupted native and web database migrations are recovered without data loss.
- Release builds refuse to store the database key outside secure storage.
- Note history ordering for edits made within the same second.

## [0.11.0] - 2026-12-12

### Added

- Incremental multi-device sync through encrypted delta files.
- Conflict copies, tombstones, and new-device bootstrap from a full snapshot.
- Note templates, sharing, Evernote/Markdown/HTML import, and PDF export.
