# Architecture

ForeverNote follows the [Flutter architecture recommendations](https://docs.flutter.dev/app-architecture):
a feature-first UI layer, a data layer built around repositories and services,
and an optional domain layer for rules that do not belong to either.

The codebase is intentionally pragmatic: small features keep their rules in
Riverpod controllers, while complex rules (sync merge, encryption, import,
export, reminders) live in dedicated services with unit tests.

## Layers

```
lib/
  core/          Cross-cutting configuration, theme, formatting, platform helpers
  data/          Drift database, tables, migrations, encrypted bootstrap
  features/      UI and Riverpod controllers grouped by feature
  l10n/          Localization layer and English translations
  security/      Vault, Argon2id, AES-GCM, recovery keys
  services/      Repositories and integrations (Drive, sync, import/export, reminders)
  widgets/       Shared presentation widgets
```

### UI layer (`features/`)

- One folder per feature: `backup`, `habits`, `import`, `notes`, `reminders`,
  `settings`, `shell`, `vault`.
- Widgets are `ConsumerWidget`/`ConsumerStatefulWidget` when they need
  Riverpod state; ephemeral editor embeds and dialogs may be plain
  `StatefulWidget` with purely local state.
- Riverpod providers are the view models. They expose immutable state and
  methods; widgets do not call the database or network directly unless the
  action is a one-off (for example opening a file picker).
- Global data/operation providers live in `core/app_providers.dart`, settings
  providers in `features/settings/settings_providers.dart`, and the backup/sync
  controller in `features/backup/backup_controller.dart`. `lib/providers.dart`
  is the single provider barrel: it re-exports every file that defines
  top-level providers, and feature code imports providers from there instead
  of mixing barrel and direct imports.
- Navigation uses `go_router`. The `VaultGate` decides between onboarding,
  unlock, and the app content.

### Data layer (`data/` and `services/`)

- Drift owns the schema and migrations. `AppDatabase` exposes typed queries and
  streams.
- Platform-specific database bootstrap is selected with conditional imports:
  - `database_bootstrap_io.dart` uses SQLCipher.
  - `database_bootstrap_web.dart` uses SQLite3MultipleCiphers and a key derived
    from the vault master key.
- Services encapsulate integrations and algorithms:
  - `services/backup` — `.fnec` sealing, Google Drive, snapshots (inline images
    are content-addressed in `media_blobs` and referenced by hash), and
    `sync_blob_file.dart` encrypted content-addressed Drive blobs for lazy
    attachments/media/note versions on demand.
  - `services/sync` — merge algorithm, sync manifest, rollback policy.
  - `services/reminders` — reminder scheduling behind an interface.
  - `features/habits` — habit definitions/entries (UUID-keyed for sync), pure
    schedule/consistency rules in `core/habit_schedule.dart` (fixed weekdays or
    a Monday–Sunday weekly quota with week-based streaks), notebook bootstrap,
    reflection notes and daily habit reminder scheduling (sharing the local
    notification scheduler with note reminders without cancelling each other).
  - `services/search` — FTS index, PDF text extraction, OCR, attachment text.
  - `services/security` — per-snippet encryption independent of the vault.
  - `services/*_service.dart` — import, export, sharing, web clipper and local
    Word `.docx` reading/writing (ZIP + WordprocessingML via `archive`/`xml`).
- Services receive dependencies through constructors, which keeps them testable
  with fakes and in-memory databases.

### Search and OCR

- `AttachmentTexts` and `NoteImageTexts` store extracted PDF/OCR text next to
  the encrypted database. PDF rows also store page start offsets so search can
  report and open the matched page. Inline images are hashed from the note content, so OCR runs
  once per unique image and is cleaned up when the image is removed.
- `SearchIndexService` creates the `note_search`, `attachment_search`, and
  `image_search` FTS5 tables and triggers when FTS5 is available. If it is not,
  search falls back to LIKE over notes and extracted text.
- `PdfTextExtractor` uses PDFium (`pdfrx`) and can OCR scanned pages. OCR is
  Apple Vision on iOS/macOS, Tesseract on Android, Windows.Media.Ocr on Windows,
  and Tesseract.js on the web.
- Extracted text is derived data: it stays inside the encrypted database and is
  recreated after restore. It is not part of the sync snapshot. Restoring a
  snapshot clears the FTS tables and recreates pending extraction rows;
  `SearchIndexService.rebuildAfterRestore()` repopulates the index and re-runs
  PDF/OCR extraction for restored attachments and inline images.

### Sync status and conflicts

- `BackupController` tracks the last successful sync, pending local changes, and
  the current error. `connectivity_plus` provides the online/offline signal.
- `syncStatusProvider` combines those signals into the sidebar chip; each note
  compares its `updatedAt` with the last sync to show its own badge.
- When both devices changed the same note, `SnapshotMergeService` keeps a copy
  note and records both versions in `note_conflicts`. The editor shows a banner
  and a colored side-by-side comparison; restoring a version records a note
  version first and marks the conflict resolved.

### Streaming backup decode and restore

- `.fnec` v2 payloads are decoded without materializing the plaintext:
  `SnapshotFile.decryptToPlaintextStream` pipes chunked AES-GCM decryption
  into streaming gzip decompression, and `snapshot_json_stream.dart` parses
  the top-level object element by element.
- `SnapshotDocument.fromPlaintextStream` rebuilds a document from those
  events (used by the v2 `decryptPayload` path for sync, merge input, and
  recovery points), while `restoreSnapshotFromPlaintextStream` inserts rows
  section by section inside one transaction and hydrates note media in a
  post-pass. The Drive `restoreRemote` path uses the streaming restore for
  same-vault and native adopted-vault restores; legacy v1 files, the web
  adopted-vault installer, and file-picker restores keep the in-memory path.
- Sync preparation also parses streamed plaintext directly into typed
  merge data (`ParsedSnapshotData.fromPlaintextStream`), skipping the
  document tree; legacy v1 payloads keep the in-memory decode fallback.
- Capture still materializes the document lists before streaming them to
  the encrypting writer, because a consistent snapshot needs the read
  transaction and the single Drift connection cannot hold it open during
  upload without blocking the UI.

### Media

- Attachment chips open `attachment_viewer.dart`: PDFium (`pdfrx`) on
  native platforms and the browser-native PDF viewer in a blob-backed iframe
  on the web (pdfrx script injection is blocked by the Trusted Types CSP); an
  `InteractiveViewer` for images (including tappable inline note images), and
  a text viewer for text files.
- YouTube links can be inserted as a Quill `youtube` embed. The card opens an
  in-app player (`youtube_player_iframe`) on Android, iOS, macOS, and the web;
  Windows opens the URL in the browser.
- Search result snippets come from `search_text.dart`, which folds accents and
  highlights the match inside the source text (note, PDF, image, or attachment).

### Encrypted snippets

- `SnippetCrypto` derives a key with Argon2id per snippet and seals the text with
  AES-256-GCM. Each payload stores its own salt, nonce, KDF parameters, and hint.
- `EncryptedTextEmbedBuilder` renders an inline Quill embed and opens a decrypt
  dialog on tap. In editable notes the plaintext replaces the block inside the
  note; read-only notes show a preview dialog. While encrypted, the plaintext is
  never written to the note, search index, or exports.
- Export functions replace encrypted embeds with a readable placeholder.

### Domain layer

There is no separate domain entity layer yet. Drift models are used directly in
the UI, and algorithms that need domain rules are isolated in services. If a
feature grows business rules that are independent of storage and UI, add a
`domain/` folder inside that feature and keep it framework-free.

### Security layer (`security/`)

- `VaultCrypto` derives the key-encryption key with Argon2id, wraps the master
  key with AES-256-GCM, and opens sealed payloads.
- `VaultController` owns the in-memory session. It never persists the master key
  in plaintext. `VaultStorage` stores the optional cached key in
  OS-biometric-bound secure storage (Android Keystore / Apple Keychain
  `biometryCurrentSet`), while `local_auth` is used only for capability
  detection.
- `DatabaseKeyGate` delivers the database key after unlock. On the web the key
  is derived from the master key and never stored.

## Data flow

```
Widget -> Riverpod controller/provider -> AppDatabase -> Drift/SQLite
                                  \-> Service -> Google Drive / platform API
```

- Reads use Drift streams so every screen updates after a write.
- Writes go through `AppDatabase` methods that keep `syncIds`, timestamps,
  tombstones, and note versions consistent.
- Sync and backup operate on a `SnapshotDocument`, which is sealed before it
  leaves the device.

## Error handling

- Services throw typed exceptions (`DriveException`, `VaultUnlockException`,
  `SyncIntegrityException`, `WebClipException`, and so on).
- The UI catches them and shows a localized message.
- Sync, restore, and delete operations fail closed: data is not deleted or
  replaced when the remote step fails.

## Localization

- `lib/l10n/app_strings.dart` provides `context.tr('Portuguese source')` and a
  global `AppStrings.tr` for services.
- English translations live in `lib/l10n/app_strings_en.dart`.
- The device locale selects English or Brazilian Portuguese; the user can
  override it in Settings. English is the fallback.
- Never hardcode user-facing text in a widget. Add the Portuguese source string
  and its English translation.

## Testing

- `test/` contains unit and widget tests. Use `NativeDatabase.memory()` and a
  test namespace (`VaultStorage(namespace: 'forevernote.test...')`).
- External integrations are faked: Google Drive through an HTTP mock, reminders
  through `ReminderScheduler`, notifications through the scheduler interface.
- Data-safety changes must include tests for the failure path (cloud failure,
  interrupted migration, rollback, corrupted snapshot, and so on).
- `integration_test/app_test.dart` covers the vault creation and first-note flow
  on macOS; `integration_test/ocr_test.dart` covers Apple Vision image/PDF OCR
  and `integration_test/native_services_test.dart` covers native SQLCipher
  open/migration and per-platform OCR dispatch (macOS CI, plus Android
  emulator and Windows smoke runs of the latter).

## Platform-specific code

Use conditional imports instead of `Platform.is...` checks when a whole
implementation differs:

```dart
export 'implementation_stub.dart'
    if (dart.library.io) 'implementation_io.dart'
    if (dart.library.js_interop) 'implementation_web.dart';
```

This keeps the web build free of `dart:io` and the native build free of browser
APIs. `lib/data/database_bootstrap.dart` and `database_maintenance.dart` are the
main examples.

## Adding a feature

1. Create `feature/<name>` from `dev`.
2. Add the data model or service and its unit tests.
3. Add the UI in `lib/features/<name>` and localize every string.
4. Add widget or integration coverage when the flow is user-visible.
5. Run `dart format`, `flutter analyze`, and `flutter test`.
6. Commit with a Conventional Commit message in English and open a PR against
   `dev`.
