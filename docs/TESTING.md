# Testing and benchmarks

Run the complete validation suite before finishing a change:

```bash
fvm dart format --set-exit-if-changed lib test integration_test
fvm flutter analyze --no-pub
fvm flutter test --no-pub
fvm flutter pub outdated
```

Additional validation layers added for the audit backlog:

- **Fault injection and concurrency:** database triggers/read failures
  (`database_crud_test`, `note_editor_save_test`, `note_editing_controller_test`),
  secure storage read/write failures (`database_key_store_test`,
  `vault_storage_test`), Drive failures (`backup_controller_test`), filesystem
  atomicity/bookmarks (`file_backup_service_test`), paused-sync race
  (`delete_all_sync_race_test`, `auto_sync_scope_test`).
- **Fuzz/property tests:** `test/fuzz_resilience_test.dart` feeds deterministic
  malformed inputs to Delta helpers, Markdown/HTML conversion, FTS query
  building, ENEX import, snapshots, tables and internal links.
- **Scale smoke benchmark:** `fvm flutter test benchmark/scale_benchmark_test.dart`
  builds 2,000 notes, captures a snapshot, reads a 4 MiB attachment through
  metadata/full APIs, and parses a generated 200-page PDF.
- **Real browser check:** after `fvm flutter build web --release`, run
  `node tool/check_web_trusted_types.mjs build/web`. It loads the app in
  headless Chromium under CSP + Trusted Types, verifies a blob-backed iframe
  (the web PDF viewer path) is allowed, and performs real self-hosted OCR of a
  canvas image.
- **Native platform checks:** run integration tests on macOS, Android emulator
  and Windows CI jobs as configured in `.github/workflows/ci.yml`; the iOS job
  is a simulator *build* smoke check (no integration run).
- **Nightly checks** (`.github/workflows/nightly.yml`, Mondays + manual
  dispatch): the scale benchmark, the Chrome web-gzip test, the OSV
  dependency audit (`tool/osv_audit.py`) and the browser-extension Node tests
  (`node --test browser_extension/popup.test.mjs`).

- **Streaming backup encryption:** `test/chunked_aead_test.dart` covers
  multi-chunk AES-256-GCM framing, tamper/truncation/reordering rejection, and
  `test/snapshot_streaming_test.dart` verifies streaming JSON byte parity,
  `sealToSink`, large attachment round-trips, v2 tamper detection, raw blob
  capture/restore, selective delta blob loading, split-header `openStream`
  decryption and streaming recovery points. `test/file_backup_service_test.dart`
  covers incremental `saveStream` writes and cleanup after stream failures;
  `backup_controller_test.dart` verifies streaming sync/upload/download fakes.
  `test/google_drive_service_test.dart` covers resumable upload streams,
  digest verification, transient retry, multi-chunk uploads, plaintext
  rejection and streamed downloads.
- **Browser gzip check:** `test/gzip_stream_web_test.dart` is browser-only and
  exercises Compression/Decompression Streams with a size limit. Run with
  `CHROME_EXECUTABLE="/Applications/Brave Browser.app/Contents/MacOS/Brave Browser" fvm flutter test --platform chrome --no-pub test/gzip_stream_web_test.dart`
  (or the equivalent Chrome path).
- **Dependency audits:** `python3 tool/osv_audit.py` queries OSV for every hosted
  package in `pubspec.lock`; `python3 tool/license_audit.py` reads cached license
  files and generates the license table found in `docs/LICENSE_AUDIT.md`.

- **Habits:** `test/habit_metrics_test.dart` covers weekday schedules, weekly quotas (week-based streaks, consistency and crunch nudge), 30-day consistency and the never-miss-twice rule; `test/habits_service_test.dart` covers notebook bootstrap, habit CRUD, synced-habits activation fallback, reminder synchronization and reflection/weekly review notes; `test/habit_reminders_test.dart` covers payload parsing, local-time scheduling and reminder coexistence; `test/habit_sync_test.dart` covers snapshots, deltas, LWW merge and streaming restore; `test/habits_ui_test.dart` covers settings, home card, editor, notebook header, detail backfill, manager and narrow layouts. Real notification delivery is verified manually on a device/simulator: schedule a habit reminder, confirm it fires at the selected local time on the chosen weekdays, check the generic body versus the habit name with “Mostrar texto dos lembretes” on, tap the notification to open the home page, and confirm existing note reminders still fire and note re-scheduling does not cancel habit reminders.
- **Word (`.docx`):** `test/docx_service_test.dart` covers parsing headings/inline formatting/links/lists/quotes/code/tables/images, plain-text extraction for search, corrupt/oversized packages and zip limits, image skip limits, export package structure and Delta round-trips; `test/attachment_viewer_test.dart` and `test/attachment_embed_test.dart` cover the read-only viewer and attachment card, `test/attachment_text_extractor_test.dart` covers search indexing, `test/import_screen_test.dart` covers Word import and errors, and `test/text_decoding_test.dart` covers UTF-8/UTF-16/Latin-1 decoding. The exported `.docx` structure was also validated with macOS `textutil`; opening exported files in desktop Word/LibreOffice/Pages remains a manual verification step.
