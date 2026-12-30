# ForeverNote

> Your notes, forever.

ForeverNote is a local-first note-taking app built with Flutter for **Android, iOS, web, macOS, and Windows**. It combines a rich text editor, notebooks and tags, full-text search, Evernote/Markdown/HTML/Word import, and **end-to-end encrypted backups on Google Drive**.

**Status:** MVP `0.23.3` under active development. Local storage, encryption (including the web database), backup/restore, import, note history, recovery points, incremental multi-device sync with visible sync status and conflict review, web clipper, reminders, habits, delta retention, rollback detection, full-text search with highlighted PDF/image OCR matches and PDF page deep-links, in-app attachment, Word (`.docx`) and YouTube viewers, Word (`.docx`) import/export, Windows OCR, formal crypto vectors, and per-snippet encryption are implemented. An external security audit is next.

## Features

- Vault protected by a master password, a recovery key (QR code + text file), and optional biometric quick unlock bound to OS biometric access control on Android, iOS, and macOS.
- Automatic lock after inactivity or when the app goes to the background, with a configurable timeout.
- **Encrypted local database:** SQLCipher on Android, iOS, macOS, and Windows; SQLite3MultipleCiphers (WASM) on the web, with a key derived from the vault and kept only in memory.
- Rich text editor powered by Quill (headings, bold, lists, checklists, quotes, code, tables, links, and images).
- Notebooks, tags, pinned notes, trash, and **full-text search** by title, note content, PDF text layers, Word (`.docx`) documents, and OCR of images embedded in notes or attached files, with highlighted match snippets, the source (note, PDF, image, or Word), and the PDF page.
- File attachments and images (images are optimized before being stored). Select several files at once when attaching, or drag and drop files onto the open note in the browser.
- **Evernote (`.enex`) import** with notebooks, tags, dates, images, and attachments.
- **Markdown and HTML** import/export (with embedded images), **Word (`.docx`) import/export**, and **PDF export**.
- Encrypted local `.fnec` backups, backups to a chosen folder (for example, a Google Drive desktop folder), and **Google Drive** backups; every byte is sealed before leaving the device.
- Restore on a new device using the password or the recovery key.
- **Incremental sync between devices:** each device uploads only its changes as encrypted delta files; the others merge notebooks, tags, notes, reminders, habits, and attachments. A full encrypted snapshot is kept for new-device bootstrap, shared across devices (one per 24h), and skipped on devices that already applied every delta it covers. Attachments, embedded images and note-version contents are stored once as encrypted content-addressed blobs in `ForeverNote/blobs/` and downloaded **on demand** when opened/restored, with a configurable local LRU cache (`Settings → Data → Local attachment cache`); extracted attachment/image search text syncs separately so full-text search still works without downloading the original files. The sidebar shows whether the vault is synced, pending, or offline, and each note shows its own sync state.
- **Conflict review:** when two devices edit the same note, both versions are kept. A banner in the note opens a colored side-by-side comparison with restore actions.
- **In-app media:** open PDFs, images, text attachments, and Word (`.docx`) documents in a read-only rich viewer without leaving the app, and embed YouTube videos that play inside the note.
- **Data-loss safeguards:** automatic recovery points before sync/restore, remote deletions move notes to the local trash, conflict copies preserve both sides, and attachments are never deleted by an incomplete remote snapshot (an explicit attachment deletion propagates as a tombstone).
- **Note version history** with restore.
- **Per-snippet encryption:** select any text, protect it with its own password, and decrypt it later on Android, iOS, web, macOS, or Windows. While encrypted, snippets are never indexed or shown without the password; decrypting inserts the original text back into the note.
- **Note templates** (meeting, journal, idea, checklist), create from a template, edit templates in the rich editor, and save any note as a template.
- **Share notes** through the system sheet as text, HTML, or PDF.
- **Automatic sync** when the app opens/resumes, periodically while the app is open, and after local changes.
- **Web clipper:** paste a URL and turn the readable page into a note.
- **Reminders** with local notifications, including while the app is closed, synchronized across devices.
- **Habits** (optional, enabled in Settings): creates a “Hábitos” notebook automatically, tracks build/quit habits on the home page with fixed weekdays or a weekly goal (“X times per week”, with week-based streaks/consistency), anchors, minimum versions, if-then plans, optional reminders, 7-day dots, streaks and 30-day consistency, plus reflection and weekly review notes inside the notebook. Every habit check-in syncs across devices with encrypted backups.
- **Delete all data** with an uppercase `DELETE` confirmation; removes local data and, when connected, the entire Drive folder.
- **Rollback detection** through an authenticated sync manifest.
- Configurable retention for full snapshots and sync deltas.
- Light/dark/system themes and responsive layout for desktop, tablet, and mobile.
- English and Portuguese UI, with the device locale as the default and a manual override in Settings.

## Encryption at a glance

- A random 256-bit master key (MK) is created on the device.
- The MK is wrapped by a key derived from the password with **Argon2id** (64 MiB, 3 iterations) and by a recovery key via HKDF.
- Wrapping and backups use **AES-256-GCM** with a random nonce and AAD.
- Google Drive only receives unreadable `.fnec` files. Vault metadata (KDF parameters and wrapped keys) travels with the backup so a new device can restore it.
- Without the password **and** without the recovery key, nobody can recover the data.

See [docs/SECURITY.md](docs/SECURITY.md) for the full threat model and [docs/SECURITY_AUDIT.md](docs/SECURITY_AUDIT.md) for the audit checklist and formal crypto vectors.

## Architecture

ForeverNote follows the Flutter architecture recommendations: a feature-first UI layer, a data layer with repositories/services, and an optional domain layer where business rules are complex.

```
lib/
  core/          configuration, theme, formatting, platform helpers
  data/          Drift database, tables, migrations, encrypted bootstrap
  features/      UI and Riverpod controllers grouped by feature
  security/      vault, Argon2id, AES-GCM, recovery key
  services/      attachments, import/export, backup, Google Drive, sync, search, OCR
  widgets/       shared widgets
  l10n/          Portuguese source strings and the English translation map
```

More details in [docs/ARCHITECTURE.md](docs/ARCHITECTURE.md).

## Stack

| Layer | Technology |
|---|---|
| UI | Flutter 3.47 / Material 3, Lora + Inter fonts |
| State and routing | Riverpod 3, go_router |
| Local database | Drift + SQLite; SQLCipher on native, SQLite3MultipleCiphers (WASM/IndexedDB) on web |
| Editor | flutter_quill 11 (Delta JSON) |
| Cryptography | `cryptography` (Argon2id, AES-GCM, HKDF) |
| Secure storage | flutter_secure_storage (Keychain, Keystore, DPAPI, WebCrypto) |
| Google Drive | google_sign_in + googleapis (Android/iOS/macOS/web) and OAuth loopback (Windows) |
| Biometrics | local_auth |
| Localization | flutter_localizations + Dart string maps (`lib/l10n`) |

## Getting started

Prerequisites: Flutter 3.47.9 (the project uses FVM), Xcode for Apple platforms, and Visual Studio for Windows.

```bash
fvm use 3.47.9
fvm flutter pub get
fvm flutter run -d macos      # or chrome, windows, ios, android
```

The database is created automatically on first use with a “My notes” notebook and a welcome note.

### Google Drive

Without OAuth IDs the app still works with local encrypted backups. To enable Drive:

1. Follow [docs/GOOGLE_DRIVE_SETUP.md](docs/GOOGLE_DRIVE_SETUP.md).
2. Copy `dart_defines.example.json` to `dart_defines.json` and fill in the IDs.
3. Run:

```bash
fvm flutter run -d macos --dart-define-from-file=dart_defines.json
```

`dart_defines.json` is ignored by git and must never be committed.

### Web

`web/sqlite3mc.wasm` is required and committed to the repository; it provides the SQLite3MultipleCiphers engine used to encrypt the browser database. The database only opens after the vault is unlocked, and the derived key is not persisted. `web/sqlite3.wasm` and `web/drift_worker.js` remain for Drift's development fallback.

```bash
fvm flutter build web --release
```

### Android

The Android application ID and the iOS/macOS bundle ID are `com.forevernote`.

```bash
# Android test/device build: always profile AOT + OAuth dart-defines
fvm flutter build apk --profile --dart-define-from-file=dart_defines.json

# Official signed release build
fvm flutter build apk --release --dart-define-from-file=dart_defines.json
```

Every Android build that should use Google Drive — including debug and profile
test builds — must pass `--dart-define-from-file=dart_defines.json`; without it
the OAuth client IDs are compiled out and the backup screen shows Drive as not
configured. For device testing always use `--profile` (AOT), never `--debug`
(JIT): debug builds are noticeably slower.

Local release builds require release signing: without `android/key.properties`
the release Gradle build fails instead of falling back to the debug key. Create
`android/key.properties` (gitignored) with `storeFile`, `storePassword`,
`keyAlias`, and `keyPassword` so the release build uses your own keystore.
The CI workflow builds only clearly labelled smoke/debug artifacts without OAuth.
Official signed builds are produced by `.github/workflows/release.yml`, which
requires the OAuth and platform signing/notarization secrets and validates
`apksigner`, `codesign`, hardened runtime, notarization/`spctl` and Authenticode
before uploading artifacts.

### Windows

Flutter cannot build Windows on macOS. The repository includes a GitHub Actions workflow (`windows-latest`). On Windows, Drive sign-in uses the **Desktop** OAuth client and the loopback flow in the browser. Enable Windows **Developer Mode** before building: `pdfrx` uses Dart native assets that create symbolic links.

## Testing

```bash
fvm dart format --set-exit-if-changed lib test integration_test
fvm flutter analyze --no-pub
fvm flutter test --no-pub
fvm flutter test integration_test/app_test.dart -d macos
fvm flutter test integration_test/ocr_test.dart -d macos
fvm flutter test integration_test/native_services_test.dart -d macos
fvm flutter test --platform chrome test/snippet_crypto_test.dart
```

CI also runs the web crypto test, the web Trusted Types browser check, the macOS integration tests (app, OCR/PDF, and native SQLCipher/OCR), and builds web, Android, and Windows. The audit hand-off package is in [docs/AUDIT_PACKAGE.md](docs/AUDIT_PACKAGE.md).

### macOS signing

Unsigned development builds use a `SharedPreferences` fallback for public vault metadata and disable biometric quick unlock. For distribution, configure signing in Xcode, add your developer account, and re-enable the **Keychain Sharing** entitlement (`keychain-access-groups`) in `macos/Runner/*.entitlements`. Without it, macOS denies Keychain access with `-34018`. Release builds refuse to store the database key outside secure storage. The Release build configuration uses `Developer ID Application`, hardened runtime, and no `get-task-allow`; the release workflow notarizes and staples the app and verifies it with `codesign`/`spctl`.

## Roadmap

| Phase | Deliverable |
|---|---|
| 1 | External security audit and formal crypto test vectors |
| 2 | Real-time push sync and background execution |
| 3 | Sharing with per-recipient key envelopes |

## Known limitations

- Sync is incremental but not real-time push; devices sync on open/resume, periodically, and after local changes.
- Two devices syncing at the exact same time can create a conflict copy. The algorithm is optimistic and does not use a distributed lock.
- Covered deltas are pruned after the configured retention; a full snapshot is kept for new-device restore. A device that missed pruned deltas bootstraps from the latest snapshot.
- Attachments, inline images and historical note versions are lazy after sync/restore: opening an evicted attachment/image/version requires a Google Drive connection and downloads that blob again. The sync manifest format is now v3 (lazy blobs), so every device sharing a vault must be updated before syncing again; older devices stop with a clear unsupported-manifest error instead of corrupting data. Local `.fnec` backups remain self-contained and unaffected.
- Renaming a tag locally is not propagated to other devices yet.
- Evernote `<en-crypt>` blocks are not decrypted during import.
- Word support covers `.docx` only; legacy binary `.doc` files are not supported. The `.docx` converter preserves paragraphs, headings, bold/italic/underline/strike, colors, links (safe schemes), lists, quotes, code blocks, tables, and embedded images, while macros, headers/footers, footnotes, comments, tracked deletions, text boxes, and complex page layout are ignored. The generated `.docx` export was validated on macOS (textutil) and through round-trip tests; opening exported files in desktop Word/LibreOffice/Pages is a manual check.
- The web security model is limited by the browser (XSS and updates), although the database and Drive backups are encrypted. The web build enforces a Content Security Policy and Trusted Types allowlist for script sinks, blocks inline scripts, and self-hosts the Tesseract.js runtime under `web/tesseract/` with an SRI-pinned loader.
- Quick unlock is available on Android, iOS, and macOS (bound to Android Keystore/Apple Keychain biometric access control). Windows unlocks with the vault password.
- Reminder notifications may show the note title or message on the lock screen; control previews in the operating system if this matters.
- OCR uses Apple Vision on iOS/macOS, Tesseract on Android, Windows.Media.Ocr on Windows, and Tesseract.js on the web. Web OCR uses the self-hosted runtime in `web/tesseract/` (Trusted Types-compatible worker/core); the image itself never leaves the device.
- Windows OCR is not bundled: the previous WinRT binding was removed because its license ("All Rights Reserved") does not permit redistribution. On Windows, image OCR is currently skipped and the attachment is marked unsupported, until a permissively licensed binding replaces it.
- Folder backups are snapshots, not live sync: the other device must download the `.fnec` and restore it. The folder option is available on macOS, Windows, and Linux; on mobile use “Salvar backup em arquivo”.
- On sandboxed macOS, the folder permission may need to be granted again after restarting the app.
- YouTube playback uses an embedded WebView on Android/iOS/macOS and an iframe on the web. On Windows the video opens in the default browser.
- The conflict comparison is shown on the device that detected the conflict; the preserved copy note syncs to the other devices like any other note.
- Offline detection uses the operating system/browser connectivity signal; a connected network without internet access may still be reported as online until a sync attempt fails.
- Encrypted snippets cannot be recovered without their password. The password is never stored; losing it means losing that snippet.
- Deleting all data requires typing `DELETE`; if Google Drive is connected, the ForeverNote folder and every cloud backup are deleted too.
- The UI is localized in English and Brazilian Portuguese; other locales fall back to English. The language can be overridden in Settings.

## Contributing

Contributions are welcome. Read [CONTRIBUTING.md](CONTRIBUTING.md) before opening a pull request.

## Security

Please do not open public issues for security vulnerabilities. See [SECURITY.md](SECURITY.md).

## License

MIT License. See [LICENSE](LICENSE).
