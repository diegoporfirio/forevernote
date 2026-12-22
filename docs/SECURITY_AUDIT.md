# Security audit checklist

Status: internal review and formal primitive vectors are in place, including
Trusted Types enforcement and OS-level biometric binding. An external,
independent audit has **not** been performed yet; the auditor hand-off package
is in [AUDIT_PACKAGE.md](AUDIT_PACKAGE.md).

## Scope

- Vault creation, unlock, password change, recovery key, biometric quick unlock.
- Local database encryption on native (SQLCipher) and web
  (SQLite3MultipleCiphers).
- Encrypted backups and incremental sync on Google Drive.
- Per-snippet encryption.
- Delete-all-data and recovery points.

## Threat model

- The cloud provider and network are untrusted; they must only see ciphertext and
  public metadata.
- A stolen device must not reveal note content without the vault password (or a
  cached biometric key explicitly enabled by the user).
- A malicious or corrupted remote snapshot must not silently destroy local data.
- The web build has the usual browser threat model: XSS or a malicious extension
  can read the key while the vault is unlocked.

## Checklist

| Area | Control | Status |
|---|---|---|
| Key derivation | Argon2id with a unique 16-byte salt per vault/snippet | Done |
| Key derivation | Memory/iterations/parallelism bounded on import, with downgrade floors (≥16 MiB, ≥2 iterations, 32-byte output) | Done |
| Unlock attempts | Serialized single attempt; exponential cool-down after repeated password/recovery failures | Done |
| Password policy | ≥12 chars for new secrets, ≤256 chars, denylist of extremely common passwords | Done |
| Codec parameters | SQLCipher/SQLite3MultipleCiphers parameters pinned in code and applied before the key on native and web | Done |
| Manifest corruption | Unreadable manifest fails closed; structural repair only when remote metadata matches this device exactly | Done |
| Artifact blessing | First-manifest artifacts are blessed only after header vaultId check and full payload authentication under the MK | Done |
| Key hygiene | Derived SecretKeys destroyed after use; vault sessions hand out copies so lock zeroization cannot corrupt in-flight operations | Done |
| Remote metadata downloads | `vault.json` and sync manifest downloads capped (1 MiB) while streaming | Done |
| AEAD | AES-256-GCM with a random 96-bit nonce | Done |
| AEAD | Header/hint bound through AAD | Done |
| Post-quantum | Symmetric-only hierarchy (AES-256-GCM, Argon2id, HKDF-SHA256); no RSA/ECC key exchange to migrate | Documented |
| Snippet payload | Version, base64 lengths, MAC length, hint length validated | Done |
| Snippet payload | Wrong password/tampering fails without changing the note | Done |
| Snippet payload | Decryption inserts the plaintext into the note by design; read-only notes preview it | Done |
| Plaintext leakage | Snippets excluded from `plainText`, search index, and exports | Done |
| Local storage | SQLCipher on native; SQLite3MultipleCiphers on web | Done |
| Web key handling | Key derived in memory, never persisted | Done |
| Backups | Client-side AES-256-GCM before upload | Done |
| Sync | Delta files encrypted; rollback manifest authenticated | Done |
| Sync | Remote snapshots validated (vault id, size, schema) | Done |
| Restore | Recovery point captured before merge; versions recorded | Done |
| Delete all | Uppercase `DELETE` confirmation and cloud folder deletion | Done |
| Logging | No plaintext keys, passwords, snippets, or note bodies logged | Done |
| Dependencies | Latest compatible versions; analyzer clean; no deprecations | Done |
| Primitive vectors | Argon2id reference vector and NIST AES-256-GCM vectors | Done |
| Primitive vectors | AAD tampering rejected | Done |
| Nonce/salt | Formal uniqueness argument documented in `docs/SECURITY.md` | Done |
| Web XSS | CSP allowlist without CDN, no inline scripts, self-hosted Tesseract.js runtime, and SRI-pinned loader | Done |
| Web XSS | Trusted Types (`require-trusted-types-for 'script'`) with policy allowlist (`flutter-js`, `flutter-engine`, `gis-dart`, `goog#html`, `flutter-tesseract`, `flutter-tesseract-worker`) | Done |
| Biometric cache | MK bound to OS biometric access control (Android Keystore strong biometric per operation; Apple Keychain `biometryCurrentSet`, device-only) | Done |
| External audit | Independent review of the design and implementation | **Pending** |
| Side channels | Argon2/AES timing and memory review | Documented; external review pending |
| Real devices | Android/iOS biometrics, SQLCipher, and OCR validation | Simulator/emulator SQLCipher + OCR verified; physical biometric hardware manual checklist (below) |
| Metadata | File names/sizes/timestamps visible to Drive | Accepted risk |
| Key rotation | Vault-wide key rotation after a password change | Password rewrap only (documented in `docs/SECURITY.md`) |

## Side-channel notes

- All secret-dependent work is delegated to the `cryptography` package (AES-GCM,
  Argon2id, HKDF) or the platform secure storage. No custom comparison of MACs,
  tags, or keys is implemented in Dart; GCM verification happens inside the
  primitive.
- Pure-Dart Argon2id on the web runs in JavaScript/WASM; its timing and memory
  behavior has not been independently reviewed. Passwords remain the primary
  defense against offline guessing; use long unique passwords.
- Error paths (wrong password, wrong recovery key, invalid snippet password,
  tampered AAD) return fixed messages and do not expose partial key material;
  `test/security_error_paths_test.dart` checks message uniformity and absence
  of secret fragments.

## Manual device validation checklist

These flows need real hardware/accounts before a release and cannot be covered by
the unit suite:

1. **Android:** enable quick unlock with an enrolled fingerprint (native
   BiometricPrompt from the protected store), cancel the prompt, hit lockout
   after repeated attempts, verify the prompt is biometric-only (no PIN
   fallback), restart the app, and unlock with biometrics. Then enroll a new
   fingerprint and verify the old protected key is invalidated and quick unlock
   recovers after a password unlock/re-enable.
2. **iOS/macOS:** same quick-unlock flow with Face ID/Touch ID, including a
   signed distribution build with the Keychain Sharing entitlement; verify the
   Keychain item uses `biometryCurrentSet` and that changing enrolled
   biometrics invalidates it.
3. **SQLCipher:** fresh install, legacy plaintext migration, and restore from a
   `.fnec` backup on Android/iOS.
4. **OCR:** Apple Vision on iOS/macOS, Tesseract on Android, Windows.Media.Ocr
   on Windows, and Tesseract.js on the web with the CSP/Trusted Types policy
   enabled.
5. **Google Drive:** first connect (interactive), silent restore on startup,
   expired authorization fallback, two-device delta sync, and delete-all-data
   folder removal.
6. **Web:** load the release bundle in a Chromium browser with the CSP and
   Trusted Types enforced, verify start, vault creation/unlock, Drive sign-in,
   and OCR; confirm disallowed policies and raw script assignments are blocked.

Automated simulator/emulator validation performed for this release:

- **macOS:** app flow, Apple Vision OCR (image and scanned PDF), SQLCipher fresh
  database and legacy plaintext migration, and `native_services_test.dart`.
- **iOS Simulator (iOS 27):** app flow (`app_test.dart`), Apple Vision OCR
  (image and scanned PDF), SQLCipher fresh database and legacy plaintext
  migration (`native_services_test.dart`).
- **Android Emulator (Android 17 / API 37):** app flow (`app_test.dart`),
  Tesseract OCR with bundled `eng`/`por` traineddata, SQLCipher fresh database
  and legacy plaintext migration (`native_services_test.dart`); release APK
  installed and launched with Keystore/SQLCipher startup smoke check.
- **Web:** release build loaded in headless Chromium with CSP + Trusted Types;
  `tool/check_web_trusted_types.mjs` verifies disallowed policies/raw script
  assignments are blocked and runs a real OCR pass with the self-hosted
  worker/core and bundled tessdata under the enforced policies.

Physical biometric prompt behavior (cancel, lockout, enrollment change) and a
real Google Drive OAuth account still require manual device/account validation.

## Formal vectors

`test/crypto_vectors_test.dart` checks:

- Argon2id v=19, `t=2`, `m=65536 KiB`, `p=1`, password `password`, salt
  `somesalt`, 32-byte output against the reference implementation.
- NIST AES-256-GCM test cases 13 and 14 (empty and 16-byte zero plaintext).
- AES-256-GCM rejects a modified AAD.

## Running the checks

```bash
fvm dart format --set-exit-if-changed lib test integration_test
fvm flutter analyze --no-pub
fvm flutter test --no-pub
fvm flutter test --platform chrome test/snippet_crypto_test.dart
fvm flutter test --no-pub integration_test/app_test.dart -d macos
fvm flutter test --no-pub integration_test/ocr_test.dart -d macos
fvm flutter test --no-pub integration_test/native_services_test.dart -d macos
```

The web crypto test validates Argon2id + AES-GCM in a real Chromium runtime.
`test/web_security_test.dart` checks the CSP/Trusted Types policy, and the
release web build is loaded in Chromium to verify enforcement. Simulator and
emulator runs use `integration_test/app_test.dart` and
`integration_test/native_services_test.dart` (SQLCipher + platform OCR).

## Open items before an external audit

1. Independent review of the vault, snippet, backup, and sync formats.
2. Independent side-channel review of the pure-Dart Argon2id on the web.
3. Real-hardware validation of biometric quick unlock on Android/iOS (prompt
   cancel, lockout, enrollment-change invalidation) plus the remaining manual
   checklist items (real Google Drive OAuth account, Windows OCR, and spot
   checks on physical devices); SQLCipher and OCR were verified on iOS
   Simulator and Android Emulator, and the app flow on macOS.
