# Security audit checklist

Status: internal review and formal primitive vectors are in place. An external,
independent audit has **not** been performed yet.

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
| Key derivation | Memory/iterations/parallelism bounded on import | Done |
| AEAD | AES-256-GCM with a random 96-bit nonce | Done |
| AEAD | Header/hint bound through AAD | Done |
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
| External audit | Independent review of the design and implementation | **Pending** |
| Side channels | Argon2/AES timing and memory review | **Pending** |
| Web XSS | Mitigations beyond the current browser model | **Pending** |
| Metadata | File names/sizes/timestamps visible to Drive | Accepted risk |
| Key rotation | Vault-wide key rotation after a password change | Password rewrap only |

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
```

The web crypto test validates Argon2id + AES-GCM in a real Chromium runtime.

## Open items before an external audit

1. Independent review of the vault, snippet, backup, and sync formats.
2. Formal nonce/salt uniqueness argument across all writers.
3. Web XSS/key-exfiltration mitigations (CSP, SRI, trusted types).
4. Side-channel review of the pure-Dart Argon2id on the web.
5. Real-device validation on Android/iOS for biometrics, SQLCipher, and OCR.
6. Document key rotation and recovery-key compromise procedures.
