# Security and threat model

ForeverNote is designed so that Google Drive only stores encrypted data. This
document describes what is protected, how keys work, and what is out of scope.

## Goals

- Backups and sync payloads are unreadable to Google, cloud providers, and any
  intermediary server.
- No password or master key leaves the device in plaintext.
- Restore on a new device without a recovery server.
- Offline-first operation and local search.

## Non-goals

- Protecting against a compromised device, malware, a keylogger, or a modified
  build.
- Hiding metadata observable by Google Drive: file dates, sizes, and the
  existence of the `ForeverNote` folder.
- Server-side search. Content is encrypted on the client, so all search is local.
- Sharing between people with key exchange. Sharing is not implemented yet.

## Key hierarchy

```
user password ──Argon2id──► KEK
                              │
                              ├── AES-256-GCM ──► wrapped MK (passwordKey)
                              │
recovery key ──HKDF───────────┘

MK (256 bits, random, memory only)
 ├── AES-256-GCM ──► compressed snapshot (.fnec)
 ├── AES-256-GCM ──► attachments embedded in the snapshot
 ├── HKDF-SHA256 ──► web database key (memory only)
 └── AES-256-GCM ──► sync manifest (.fnmn)
```

- **MK (master key):** generated with `Random.secure`, 32 bytes. It is never
  written in plaintext.
- **KEK:** derived from the password with **Argon2id** (64 MiB, 3 iterations,
  parallelism 1, 32-byte output) and a random 16-byte salt per vault.
- **MK wrapping:** AES-256-GCM with a 12-byte nonce and AAD binding the wrapped
  key to the `vaultId` and key type. This prevents swapping wrapped keys between
  vaults.
- **Recovery key:** 32 random bytes (256 bits) shown as Crockford Base32 with
  hyphens and a QR code. The MK is also wrapped by an HKDF-SHA256 key derived
  from it.
- **Password change:** re-derives the KEK and re-wraps the MK. Old backups keep
  working because the MK does not change.
- **New recovery key:** generates 32 new bytes and re-wraps the MK. The previous
  recovery key stops working.
- **Web database key:** derived from the MK with HKDF-SHA256
  (`forevernote:web-database-key:v1`). It is never persisted; it exists only in
  memory after unlock.

## `.fnec` backup format

```
"FNEC" (4 bytes) | version (1) | header length (uint32 BE)
JSON header (vault metadata)
payload: nonce (12) + ciphertext + GCM tag (16)
```

- The payload is the gzip-compressed snapshot JSON.
- The AAD is `forevernote:snapshot:v1:<base64(sha256(header JSON))>`. Changing
  the header, payload, or tag invalidates authentication.
- The header is public on purpose: it lets a new device discover the `vaultId`
  and KDF parameters before asking for a password.
- `vault.json` on Drive contains the same public metadata and is updated on
  backup.

## Encrypted snippets

- Any selected text can be replaced by an inline encrypted block.
- Each snippet has its own password and its own Argon2id salt (64 MiB, 3
  iterations by default). The key wraps the text with AES-256-GCM; the payload
  stores the salt, nonce, MAC, KDF parameters, and an optional hint.
- The password is never stored. A wrong password or a modified ciphertext, MAC,
  or hint fails authentication without changing the note.
- The encrypted payload lives inside the note content, which is already inside
  the encrypted database and the E2EE backup. While encrypted, the plaintext is
  never indexed and is not present in exports; a placeholder is used instead.
- Decrypting intentionally replaces the block with the plaintext in the note.
  From then on it is normal note content (still inside the encrypted database)
  and can be indexed/exported. Read-only notes show a preview dialog instead.
- Losing the snippet password means losing that snippet. There is no recovery
  path for individual snippets.

## Search and OCR

- The search index contains note text, PDF text layers, and OCR text from images
  embedded in notes and from attached files. It lives in the encrypted database
  and is not included in snapshots.
- OCR runs on the device: Apple Vision on iOS/macOS, Tesseract on Android,
  Windows.Media.Ocr on Windows, and Tesseract.js in the browser. On the web, the Tesseract.js runtime is loaded
  from a CDN, but the image bytes are processed locally and never uploaded.
- Encrypted snippets are represented by a placeholder in the search index; their
  ciphertext and plaintext are never indexed.
- Windows uses the native Windows.Media.Ocr engine for image text.

## Is the cloud data end-to-end encrypted?

- Note titles, note content, and attachments (including PDFs and images) are
  sealed on the device with AES-256-GCM before any upload. Google Drive only
  stores ciphertext (`.fnec` files) and public vault metadata. The master key is
  derived from the vault password and never leaves the device.
- OCR text and the search index are derived locally, stay inside the encrypted
  database, and are not uploaded.
- The local database is encrypted at rest: SQLCipher on native platforms and
  SQLite3MultipleCiphers on the web, with a key derived from the vault and kept
  in memory while unlocked.
- Individual snippets add a second, independent layer: Argon2id + AES-256-GCM
  with a per-snippet password. The vault password does not reveal them.
- Caveats: on the web, a compromised page or extension can read the key while
  the vault is unlocked (the usual XSS threat model). Drive still sees file
  sizes, timestamps, and the public vault id. There has not been an external
  security audit yet.

## Sync manifest

- `sync-manifest.fnmn` is sealed with the MK using AAD
  `forevernote:sync-manifest:v1`.
- It contains a monotonic sequence, the last update time, the device ID, and
  snapshot/delta counts.
- A remote sequence lower than the last sequence seen on the device is treated
  as a rollback. The app refuses to merge and shows an error; local data is not
  touched.
- A missing manifest with a local sequence greater than zero is also treated as
  suspicious (the folder may have been deleted or restored). The user can disable
  rollback checking in Settings if they intentionally reset Drive.

## Local storage

- Vault metadata and the cached MK (when quick unlock is enabled) live in
  `flutter_secure_storage`: Keychain on iOS/macOS, Keystore/EncryptedSharedPreferences
  on Android, DPAPI on Windows, and WebCrypto in the browser.
- On unsigned macOS builds (or without the Keychain Sharing entitlement), macOS
  denies Keychain access with `-34018`. Public vault metadata (already wrapped
  keys) falls back to `SharedPreferences`; the cached MK is disabled. Release
  builds refuse to store the database key outside secure storage. Distribution
  builds must re-enable the Keychain Sharing entitlement.
- **Native database:** SQLCipher with a random 256-bit key stored in the system
  secure storage. The key is independent of the vault password.
- **Web database:** SQLite3MultipleCiphers (WASM) with the key derived from the
  MK. The database only opens after the vault is unlocked. No database key is
  written to IndexedDB or `localStorage`.
- **Legacy web databases:** an old random key is used once to open the database,
  then the database is re-encrypted with the derived key and the old key is
  deleted. A database encrypted with the wrong key is never deleted.
- **Interrupted migration:** native migrations keep `.plaintext.bak` until the
  encrypted copy is verified; web migrations create `forevernote.encrypted` and
  only delete the plaintext database after the encrypted copy opens.
- **Recovery points:** before sync/restore, the app stores the last five full
  snapshots inside the encrypted database. They are local-only and never synced.
- **Note history:** each edit stores the previous title/content (up to 50
  versions per note) inside the encrypted database.
- **Delete all data:** requires typing `DELETE` in uppercase. It deletes local
  rows, vault metadata, cached keys, and (when connected) the entire
  `ForeverNote` folder on Google Drive, including snapshots, deltas, and
  `vault.json`.
- **Auto-lock:** removes the MK from memory and returns to the unlock screen.
  An already-open SQLite connection keeps the database key until the app exits;
  close the app for full memory-dump protection.
- **Reminders:** reminder text is stored in the encrypted database, but a local
  notification may display the note title or reminder message on the lock
  screen. Disable notification previews in the operating system if this matters.

## Threat model

| Threat | Protected? | Notes |
|---|---|---|
| Google or an employee reading backups | Yes | Only AES-GCM ciphertext; keys are never uploaded. |
| Network interception | Yes | TLS plus encrypted payload; the GCM tag detects tampering. |
| Theft of a `.fnec` file | Yes | Requires the password or recovery key. |
| Offline password guessing | Partial | Argon2id with 64 MiB and 3 iterations slows attacks; use a long password. |
| Unlocked device in someone else's hands | No | The vault may be unlocked in memory; use Lock and the system lock screen. |
| Malware/keylogger on the device | No | Endpoint compromise is out of scope. |
| Theft of the local database file | Yes | SQLCipher on native; SQLite3MultipleCiphers on web. On web the key exists only after unlock. |
| Cloud rollback or manual folder restore | Yes | The authenticated manifest detects a lower sequence and refuses to merge. |
| XSS on the web | Not fully | The database and backups are encrypted, but a compromised page can read the key while the vault is unlocked. |
| OCR text or search index theft | Yes | Both live inside the encrypted database; extracted text is not synced. |
| Reading an encrypted snippet without its password | Yes | Argon2id + AES-256-GCM per snippet; no password is stored. |
| Loss of both password and recovery key | No | There is no recovery by design. Store the key outside Drive. |

## User best practices

- Use a long, unique vault password.
- Keep the recovery key printed or in a separate password manager.
- Enable biometrics only on trusted devices.
- Make regular backups; keep more than one full snapshot on Drive.
- After changing the password or recovery key, create a new backup to update
  `vault.json`.
- Use **Delete all data** only when you want to remove both local and cloud data.

## Rotation and lifecycle

- **Compromised password:** change it in the app and create a new backup. Old
  backups still open with the old password or the current recovery key (the MK
  does not change); delete old backups if that is a risk.
- **Compromised recovery key:** generate a new one immediately and create a new
  backup.
- **Lost device:** the MK exists only on the device and in secure storage.
  Without the password or recovery key, no `.fnec` backup opens.
- **Lost local database key (Keychain/Keystore):** the local database does not
  open, even with the vault password. Restore a `.fnec` backup with the password
  or recovery key.

## Synchronization

- Sync uses encrypted `.fnec` deltas: each device publishes only its changes
  since the last sync; other devices download, decrypt in memory, and merge. A
  full encrypted snapshot is kept for new-device bootstrap and for devices that
  missed pruned deltas.
- Tombstones and stable identifiers (`syncIds`) travel inside the encrypted
  snapshot; Google cannot see which notes were edited or deleted.
- Google only sees file names with date/time and snapshot sizes.
- Conflicts are preserved as note copies. A remote deletion moves the note to
  the local trash instead of destroying its content. Attachments are merged and
  are never removed by an incomplete remote snapshot.
- A remote snapshot newer than the device's `lastSyncAt` is merged before
  deltas, so a device can recover after old deltas were pruned.
- The sync manifest detects rollbacks. Two devices syncing at the exact same
  time can still create a conflict copy; the algorithm is optimistic and does
  not use a distributed lock.

## Security roadmap

- External security audit. Formal primitive vectors and the internal checklist
  are in [SECURITY_AUDIT.md](SECURITY_AUDIT.md).
- Optional hidden notification previews.
- Sharing with per-recipient key envelopes.
