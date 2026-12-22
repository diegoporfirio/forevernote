# External audit evidence package

Status: **external independent audit still pending**. This document is the
internal hand-off package for the auditor: scope, formats, file map,
reproducible checks, known accepted risks, and questions to review. The
internal checklist is in [SECURITY_AUDIT.md](SECURITY_AUDIT.md) and the threat
model is in [SECURITY.md](SECURITY.md).

## Scope and trust boundaries

- **Protected assets:** note titles/bodies, attachments, reminders, tags,
  notebook names, vault master key (MK), password/recovery wraps, and the
  optional cached MK used by biometric quick unlock.
- **Untrusted:** Google Drive, Google OAuth transport, network, any `.fnec`
  file supplied for restore, and any modified/corrupted remote snapshot, delta,
  or sync manifest.
- **Out of scope:** a compromised device/OS, malware or keyloggers, a modified
  build, Google Drive metadata (file names/sizes/timestamps), browser XSS
  reading an unlocked session, and server-side search (there is none).
- **Browser model:** the web database and backups are encrypted; a compromised
  page or extension can access the key while the vault is unlocked. The build
  ships CSP + Trusted Types + SRI hardening (see below).

## Cryptographic formats and primitives

| Component | Location | Design |
|---|---|---|
| Vault hierarchy | `lib/security/vault_crypto.dart`, `vault_models.dart` | Random 256-bit MK; password KEK via Argon2id (default 64 MiB, 3 iterations, parallelism 1, 16-byte salt); recovery key via HKDF-SHA256 over 256-bit Crockford Base32 key; AES-256-GCM wraps with 96-bit random nonce and AAD binding vault ID + key type (`forevernote:mk:password:v1:<vaultId>`, `forevernote:mk:recovery:v1:<vaultId>`). |
| Backup file `.fnec` | `lib/services/backup/snapshot_file.dart`, `snapshot_document.dart`, `snapshot_encoding.dart`, `lib/security/chunked_aead.dart` | `FNEC` magic + version + uint32 header length + JSON header (public vault metadata) + sealed payload. Version 2 streams snapshot JSON in bounded chunks (Base64-encoding raw blob bytes directly into gzip, no full Base64 copies) and seals the gzip stream as chunked AES-256-GCM frames with per-frame nonce/AAD index and final-frame binding. Version 1 single-ciphertext backups remain readable. AAD binds `sha256(header JSON)` (`forevernote:snapshot:v1:<base64>`); snapshot restore validates schema version and row shapes; size limits on compressed/decompressed payload and attachments. |
| Sync manifest `.fnmn` | `lib/services/sync/sync_manifest.dart` | `FNMN` magic + version + AES-256-GCM payload with MK and fixed AAD; sequence is monotonic and detects rollback per device. |
| Per-snippet encryption | `lib/services/security/snippet_crypto.dart` | Each selected text gets its own Argon2id salt and password-derived key (bounds on memory/iterations/parallelism and ciphertext size), AES-256-GCM, AAD binds `forevernote:snippet:v1:<hint>`. Password never stored; placeholder replaces plaintext in Delta, search index, and export. |
| Local database | `lib/data/database_bootstrap_io.dart`, `database_bootstrap_web.dart`, `database_key_store.dart`, `database_key_derivation.dart` | SQLCipher on native with a random 256-bit key in OS secure storage. Web: SQLite3MultipleCiphers WASM with HKDF-SHA256 key derived from MK, kept only in memory; legacy rekey flow preserves data on failure. |
| Biometric quick unlock | `lib/security/vault_storage.dart`, `vault_controller.dart` | Cached MK stored separately from public metadata in OS-biometric-bound storage: Android `AndroidOptions.biometric` (Keystore AES-GCM, `enforceBiometrics: true`, `requireBiometricsPerOperation: true`, `strongBiometricOnly`, per-operation generation namespace); iOS/macOS Keychain `biometryCurrentSet` + `unlocked_this_device`. Legacy unprotected cache removed on load; recreated after password unlock. `local_auth` only checks availability/types. Quick unlock unavailable on Windows. |
| Web hardening | `web/index.html`, `web/splash_screen.js`, `web/tesseract/`, `third_party/tesseract_ocr/lib/tesseract_ocr_web.dart` | CSP allowlist for scripts/assets/connections/frames/workers without CDN origins; Trusted Types enforced with `trusted-types flutter-js flutter-engine gis-dart goog#html flutter-tesseract flutter-tesseract-worker` and `require-trusted-types-for 'script'`; `script-src` has no `'unsafe-inline'`; self-hosted Tesseract.js loader validates its pinned URL with SRI and its worker/core use Trusted Types policies. |

## Repository map for the auditor

- `lib/security/` — vault crypto/controller/storage/recovery key/biometric capability.
- `lib/data/` — Drift schema/migrations, encrypted bootstrap (native/web), DB key storage.
- `lib/services/backup/` — `.fnec` format, snapshot capture/restore, Drive upload/download, recovery points.
- `lib/services/sync/` — snapshot merge, manifest and rollback policy.
- `lib/services/search/` — FTS5 indexing, PDF text extraction, OCR adapters, attachment extraction.
- `lib/services/security/snippet_crypto.dart` — per-snippet encryption.
- `lib/services/reminders/` — local notification scheduling.
- `lib/features/` — Riverpod UI/controllers (backup/restore/sync flows, settings, vault gate).
- `docs/` — `SECURITY.md`, `SECURITY_AUDIT.md`, `SYNC.md`, `ARCHITECTURE.md`, this file.
- `test/` — unit/widget/regression tests; `integration_test/` — platform integration tests.
- `web/index.html` + `web/tesseract/` + `third_party/tesseract_ocr/` — browser security policy and self-hosted OCR runtime.
- `integration_test/native_services_test.dart` — device-side SQLCipher and platform OCR validation.
- `test/security_error_paths_test.dart` — fixed error-message/non-leak checks.

## Reproducible automated checks

```bash
fvm dart format --set-exit-if-changed lib test integration_test
fvm flutter analyze --no-pub
fvm flutter test --no-pub
fvm flutter test --no-pub integration_test/app_test.dart -d macos
fvm flutter test --no-pub integration_test/ocr_test.dart -d macos
fvm flutter test --no-pub integration_test/native_services_test.dart -d macos
CHROME_EXECUTABLE="/Applications/Google Chrome.app/Contents/MacOS/Google Chrome" \
  fvm flutter test --no-pub --platform chrome test/snippet_crypto_test.dart
fvm flutter build web --release
node tool/check_web_trusted_types.mjs build/web
fvm flutter build apk --profile --dart-define-from-file=dart_defines.json
```

Device/simulator smoke tests use the same `app_test.dart` and
`native_services_test.dart` files on an iOS Simulator or Android Emulator
(`-d <device-id>`).

Evidence highlights:

- Formal primitive vectors in `test/crypto_vectors_test.dart` (Argon2id
  reference vector, NIST AES-256-GCM cases 13/14, AAD tamper rejection).
- Error-path uniformity tests in `test/security_error_paths_test.dart`
  (wrong password/recovery key/snippet password/MAC/AAD return fixed messages
  that do not include secrets).
- Cryptographic/format tests: `vault_crypto_test.dart`,
  `snippet_crypto_test.dart`, `snapshot_file_test.dart`,
  `sync_manifest_test.dart`, `snapshot_merge_test.dart`,
  `database_bootstrap_test.dart`, `database_key_derivation_test.dart`.
- Restore/data-safety tests: `backup_controller_test.dart`,
  `snapshot_merge_test.dart`, `search_index_test.dart`,
  `recovery_point_service_test.dart`, `delete_all_test.dart`.
- Platform/web checks: `biometric_storage_test.dart`,
  `vault_controller_test.dart`, `web_security_test.dart`,
  `android_biometric_setup_test.dart`, `macos_entitlements_test.dart`.
- Headless Chromium check (reproducible with
  `node tool/check_web_trusted_types.mjs` after `flutter build web --release`):
  the release `build/web` loads with CSP + Trusted Types; Flutter renders
  (`flutter-view`/`flt-glass-pane` present), disallowed
  `createPolicy('evil-policy', ...)` and raw `script.src = ...` are blocked
  (`TypeError`), and the self-hosted OCR runtime loads through the
  `flutter-tesseract` / `flutter-tesseract-worker` policies and performs real
  English OCR on a canvas image with no CSP or Trusted Types violations.

## Device/simulator validation matrix

| Target | Covered by | Status |
|---|---|---|
| macOS | `integration_test/app_test.dart`, `ocr_test.dart`, `native_services_test.dart`, unit suite | Verified in automation |
| iOS Simulator (iOS 27) | `integration_test/app_test.dart`, `native_services_test.dart`, `ocr_test.dart` | Verified: app flow, SQLCipher fresh/migration, Apple Vision OCR image + scanned PDF |
| Android Emulator (API 37) | `integration_test/app_test.dart`, `native_services_test.dart`, release APK smoke launch | Verified: app flow, SQLCipher fresh/migration, Tesseract OCR |
| Web Chromium | `node tool/check_web_trusted_types.mjs` on release `build/web` | Verified with headless Chromium (Brave) |
| Physical Android/iOS biometric hardware | Manual checklist in `docs/SECURITY_AUDIT.md` (prompt cancel, lockout, enrollment-change invalidation) | **Manual, pending real hardware** |
| Real Google Drive OAuth account | Manual checklist in `docs/SECURITY_AUDIT.md` (connect, silent restore, two-device sync) | **Manual, pending account** |

## Accepted risks and open points for the auditor

- External audit itself and independent side-channel review of pure-Dart
  Argon2id on the web are still pending third parties.
- File names/sizes/timestamps and folder existence are visible to Google Drive.
- A compromised browser session/extension can read the unlocked key.
- Reminder notification previews may reveal title/message on the lock screen;
  users can disable previews at OS level.
- Metadata/vault-key rotation cannot rotate an already exposed MK; a full
  re-encryption/vault migration is required (documented in `SECURITY.md`).
- Cross-device sync is optimistic (no distributed lock); simultaneous edits
  create conflict copies by design.
- Pure-Dart Argon2id timing/memory behavior on web has not been independently
  reviewed; passwords remain the primary offline-guessing defense.
- Real-hardware biometric prompts (cancel, lockout, enrollment change) require
  the manual checklist in `SECURITY_AUDIT.md`.

## Questions for the external reviewer

1. Are AAD bindings, nonce/salt generation, and key-derivation bounds sound for
   `.fnec`, `.fnmn`, vault wraps, and snippet payloads?
2. Can malformed/corrupted snapshots, deltas, manifests, or snippet payloads
   cause data loss, resource exhaustion, or partial state?
3. Does the restore/sync merge logic always fail closed on integrity or
   scheme errors, and preserve data on conflicts/tombstones?
4. Is the Android Keystore / Apple Keychain biometric binding and legacy cache
   migration free of bypasses (prompt suppression, fallback, race conditions)?
5. Does the web CSP/Trusted Types configuration materially reduce DOM-XSS
   sinks without breaking required Flutter/Google/Tesseract flows?
6. Are error paths and storage layout free of secret plaintext leakage or
   unintended persistence?
