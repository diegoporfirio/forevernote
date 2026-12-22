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

## Post-quantum posture

ForeverNote currently uses **only symmetric primitives**. There is no RSA,
ECDH, ECDSA, X25519, or Ed25519 key exchange or signature in the vault, backup,
sync, or snippet formats, so Shor's algorithm has no asymmetric key to break.

- **AES-256-GCM:** NIST recommends AES-256 for post-quantum use; Grover's
  quadratic speedup still leaves roughly 128 bits of security for a 256-bit
  key. Each message uses a random 96-bit nonce and a 128-bit tag.
- **Argon2id:** the password KDF is memory-hard and has no known practical
  quantum shortcut. Its security against offline guessing still depends mostly
  on password entropy; use a long, unique password. Cost parameters are stored
  per vault and bounded on import: parameters below 16 MiB of memory, 2
  iterations, or a derived length other than 32 bytes are rejected as
  malformed/downgraded metadata (every vault this app writes uses 64 MiB /
  3 iterations / 32 bytes), and ceilings cap the memory/CPU a crafted header
  can force. New passwords also face a maximum length (256 characters) and
  a small denylist of extremely common passwords beyond the 12-character
  minimum.
- **HKDF-SHA256 / SHA-256:** used to derive the recovery wrapping key, the web
  database key, and to bind public headers into AAD. No secret keys are derived
  from cryptographic hashes of low-entropy inputs without Argon2id.
- **Master key:** 32 random bytes from `Random.secure`, wrapped separately with
  AES-256-GCM for the password and for the 256-bit random recovery key.
- **Why not ML-KEM now:** ML-KEM (FIPS 203) is a key-encapsulation mechanism,
  not a bulk cipher. The app has no remote public keys or device-to-device key
  exchange yet. Adding a PQ keypair whose private key is stored under the same
  password-derived KEK would add complexity without changing the trust anchor.
- **Future sharing:** when per-recipient key envelopes are implemented, they
  should use a hybrid KEM (X25519 + ML-KEM-768) so an attacker would need to
  break both classical and post-quantum assumptions; payloads remain sealed
  with AES-256-GCM.

## Nonce and salt uniqueness

- Every AEAD operation (master-key wrapping, `.fnec` snapshot/delta sealing,
  sync manifest sealing, snippet encryption) generates a fresh 12-byte nonce
  from `Random.secure`; nonces are never reused. The one exception to
  "never derived from a counter" is inside a single `.fnec` v2 file (next
  bullet).
- `.fnec` v2 chunked frames derive each frame nonce as the file's fresh
  random base nonce XOR-ed with the frame index in the last 4 bytes. The
  base nonce is random per file, so frame nonces never repeat under a key,
  and the frame index plus final-frame flag are bound in the AAD, so
  frames cannot be reordered, duplicated, truncated or appended.
- Every Argon2id setup (vault creation, password change, each encrypted snippet)
  generates a fresh 16-byte salt from `Random.secure`.
- Keys are scoped: the master key seals snapshots, deltas, and manifests; the
  password-derived KEK only wraps the MK; each snippet uses its own
  password-derived key. With a 96-bit random nonce, the birthday-bound
  collision probability across `q` messages under one key is about
  `q² / 2^97`; the per-key message volume in this app is many orders of
  magnitude below the `2^32` range where that bound becomes relevant.
- Data is authenticated with AES-256-GCM (128-bit tag) and AAD that binds the
  vault/header/hint where applicable, so modified or swapped ciphertext fails
  before use.

## `.fnec` backup format

Version 2 (current):

```
"FNEC" (4 bytes) | version = 2 (1) | header length (uint32 BE)
JSON header (vault metadata)
payload: base nonce (12)
  + frame*: plaintext length (uint32 BE) + ciphertext + GCM tag (16)
```

- Version 1 payloads (`version = 1`, single `nonce + ciphertext + tag`) remain
  readable for backward compatibility.
- The snapshot JSON is streamed in bounded chunks and gzip-compressed; raw
  attachment/media bytes are Base64-encoded directly into the JSON stream, so
  sealing does not hold full Base64 copies. `SnapshotFile.sealStream` produces
  the final `.fnec` chunks lazily with backpressure (`sealToSink` and folder
  backups consume it; folder backups write chunks incrementally to a temporary
  file before renaming).
- Version 2 frames are sealed with AES-256-GCM using the master key. The frame
  nonce is the base nonce with the frame index XORed into its final 4 bytes;
  each frame AAD extends the file AAD with its index and final-frame marker.
  Reordering, dropping, truncating, or appending frames fails authentication.
- Downloads can parse only the authenticated header (`SnapshotFile.openStream`)
  and decrypt the payload as a stream, so the complete sealed or compressed
  file is not buffered before decryption. On the web, gzip uses the browser
  Compression/Decompression Streams APIs with bounded backpressure and decoded
  size enforcement instead of buffering compressed chunks.
- Google Drive uploads use the resumable protocol with chunked streams,
  validating the sealed header before upload and computing SHA-256 while
  streaming; retries rebuild the sealed stream and use the final attempt's
  digest. Sync and restore-test downloads consume the stream directly, verify
  manifest hashes incrementally, and only decode the final JSON document.
- The file AAD is
  `forevernote:snapshot:v1:<base64(sha256(header JSON))>` (or `delta` for
  deltas). Changing the header, payload, or tag invalidates authentication.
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
  Windows.Media.Ocr on Windows, and Tesseract.js in the browser. On the web, the
  Tesseract.js loader, worker and core are self-hosted under `web/tesseract/`
  with an SRI-pinned loader, Trusted Types-compatible worker/core loading, and
  a Content Security Policy that no longer allows the jsDelivr CDN; the image
  bytes are processed locally and never uploaded.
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

- `sync-manifest.fnmn` is sealed with the MK. Format v2 binds the `vaultId`
  into the sealed header and AAD (`forevernote:sync-manifest:v2:<vaultId>`);
  legacy v1 manifests remain readable.
- It contains a monotonic sequence (a pure counter, never derived from the
  device clock), the last update time, the device ID, snapshot/delta counts,
  and — since v2 — every accepted artifact's Drive ID, name, kind, SHA-256
  and sequence, plus the SHA-256 and counter version of the `vault.json`
  metadata it was published with.
- Sync verifies every remote artifact against the manifest (ID, kind, size,
  SHA-256) before any local mutation. Artifacts not listed in an enforcing
  manifest are never applied or blessed; they are skipped until the device
  that uploaded them republishes them.
- When a manifest is first established (no baseline, or a legacy v1
  baseline), an unknown artifact is only blessed after it is proven to
  belong to this vault: its sealed header must name this `vaultId` and its
  payload must authenticate under the MK while streaming. Hashing alone
  never blesses a file.
- An unreadable manifest fails closed. A well-formed manifest that does not
  open under this vault's key is never overwritten. A *structurally*
  corrupt file may only be repaired by a backup when the remote
  `vault.json` is exactly this device's metadata (same version and hash),
  so corrupting the manifest cannot bypass the credential-rollback check.
- A remote sequence lower than the last sequence seen on the device is treated
  as a rollback. The app refuses to merge and shows an error; local data is not
  touched.
- A missing manifest with a local sequence greater than zero is also treated as
  suspicious (the folder may have been deleted or restored). The user can disable
  rollback checking in Settings if they intentionally reset Drive.

## Local storage

- Vault metadata lives in `flutter_secure_storage` (Keychain on iOS/macOS,
  Keystore on Android, DPAPI on Windows, WebCrypto in the browser).
- **Web Drive session:** the short-lived Google Drive access token
  (`drive.file` scope) is cached in `flutter_secure_storage` (WebCrypto in
  the browser) until it expires so reloads keep the session, and renewed from
  a user interaction; Disconnect/sign-out deletes it. No refresh token is
  stored, and the token cannot decrypt vault data.
- **Biometric quick unlock:** the cached MK lives in a separate store bound to
  OS biometric access control. On Android it uses a Keystore AES-GCM key with
  `enforceBiometrics` and per-operation authentication, accepting strong
  biometrics only (no PIN/pattern fallback). On iOS/macOS the Keychain item is
  device-only (`unlocked_this_device`) with `biometryCurrentSet`, so changing
  the enrolled biometrics invalidates it. The OS prompt is triggered while
  reading/writing the protected key; `local_auth` is only used to detect
  availability and show the correct biometric label. Legacy cached keys written
  without OS binding are deleted on startup and re-created under the protected
  store on the next password unlock. The cached key is removed when disabled,
  when the vault is deleted, when another vault is restored/adopted, or on
  lock-down flows. Quick unlock is offered only on Android, iOS, and macOS;
  Windows remains password-only because its secure storage cannot require
  biometric authentication.
- On unsigned macOS builds (or without the Keychain Sharing entitlement), macOS
  denies Keychain access with `-34018`. Public vault metadata (already wrapped
  keys) falls back to `SharedPreferences`; the cached MK is disabled. Release
  builds refuse to store the database key outside secure storage. Distribution
  builds must re-enable the Keychain Sharing entitlement.
- **Native database:** SQLCipher with a random 256-bit key stored in the system
  secure storage. The key is independent of the vault password. Codec
  parameters (SQLCipher compatibility 4, 4096-byte pages, 256,000 KDF
  iterations, HMAC/PBKDF2-SHA512) are pinned in code and applied before the
  key on every open, on native and web alike, so a library upgrade cannot
  silently change the parameters existing databases were created with.
  Wrapping this database key under the master key is a planned migration
  (see Rotation below).
- **Web database:** SQLite3MultipleCiphers (WASM) with the key derived from the
  MK. The database only opens after the vault is unlocked. With the derived
  key — used by new installations — no database key is persisted anywhere,
  in memory only.
- **Legacy web databases:** an old random key is used once to open the database,
  then the database is re-encrypted with the derived key and the old key is
  deleted. Until that first successful unlock, the legacy random key remains
  in the browser secure storage of older installs (backed by `localStorage`
  in the web implementation, i.e. obfuscation only). A database encrypted
  with the wrong key is never deleted.
- **Interrupted migration:** native migrations keep `.plaintext.bak` until the
  encrypted copy is verified; web migrations create `forevernote.encrypted` and
  only delete the plaintext database after the encrypted copy opens.
- **Recovery points:** before sync/restore, the app stores the last five full
  snapshots inside the encrypted database. They are local-only and never synced.
- **Note history:** each edit stores the previous title/content (up to 50
  versions per note) inside the encrypted database. Inline images are stored
  once in the content-addressed `media_blobs` table and referenced by hash from
  history versions, snapshots, deltas, and recovery points; older inline
  history versions are migrated on database upgrade.
- **Delete all data:** requires typing `DELETE` in uppercase. It deletes local
  rows, vault metadata, and cached keys, physically compacts the emptied
  database (`secure_delete` + `VACUUM`) so erased content does not remain in
  freelist pages, and (when connected) deletes the entire `ForeverNote`
  folder on Google Drive — including snapshots, deltas, and `vault.json` —
  then disconnects the Drive session.
- **Unlock throttling:** password and recovery-key attempts are serialized
  (one at a time) and, after 5 consecutive failures on the lock screen,
  refused for a cool-down that starts at 10 seconds and doubles per failure
  up to 5 minutes. The biometric path is exempt because the OS already
  throttles and lockouts apply there. A successful unlock resets the counter.
- **Auto-lock:** locks immediately on backgrounding by default (a running
  operation gets at most five minutes of grace, and the vault locks as soon
  as the operation finishes in the background), drops the MK from state,
  zeroizes the owned key bytes, and **closes the local database
  connection** (`DatabaseLifecycle` suspends it on lock and reopens it on
  the next unlock), so the codec key leaves the process instead of only
  hiding the UI. The grace window during a long background operation is
  the remaining exposure: the database stays open while the operation
  runs, capped at five minutes.
- **Reminders:** reminder text is stored in the encrypted database. Local
  notifications show only a generic body by default (and private visibility
  on Android); the note title/reminder text appears only when the user
  enables "Show reminder text" in Privacy settings.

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

- **Compromised password:** change it in the app (Settings → Change vault
  password), then create a new full backup so `vault.json` and the newest
  snapshot carry the new wrapped key. Because the MK does not change, older
  `.fnec` files remain readable with the old password (or the current recovery
  key); delete old backups/deltas on Drive if the old password may be exposed.
  Every credential rewrap bumps a monotonic `metadataVersion`, and the sealed
  sync manifest records the SHA-256 + version of the `vault.json` it was
  published with. Devices refuse to sync against a `vault.json` that is older
  than (or inconsistent with) that record, or newer than their own metadata —
  so restoring an old `vault.json` copy onto Drive no longer silently
  re-enables revoked credentials on already-provisioned devices. The remaining
  limitation is a *fresh* device presented with a consistently rolled-back
  `vault.json` + manifest pair before its first unlock: with no prior state
  there is nothing to compare against, the same class of limitation as
  rollback-sequence detection starting at zero.
- **Compromised recovery key:** generate a new recovery key immediately
  (Settings → Generate new recovery key), store the new one offline, and create
  a new backup. The old recovery key stops working for the current `vault.json`,
  but older backups that embed the old metadata still open with the old key;
  delete those backups if needed.
- **Compromised device with quick unlock enabled:** disable quick unlock on the
  device (or delete all data), change the vault password, rotate the recovery
  key, and create new backups. The cached MK is only on the device's secure
  storage; deleting it/local data removes that copy.
- **Lost device:** the MK exists only on the device and in secure storage.
  Without the password or recovery key, no `.fnec` backup opens. Revoke the
  Google account's access to the app and rotate the vault password/recovery key
  from a trusted device if the unlocked device may have been used.
- **Lost local database key (Keychain/Keystore):** the local database does not
  open, even with the vault password. Restore a `.fnec` backup with the password
  or recovery key.
- **Vault-wide key rotation:** changing the password or recovery key only
  rewraps the existing MK, so a fully compromised MK would require a full
  rotation (new MK, re-encrypt snapshots/deltas and re-upload). Until that flow
  is implemented, treat any MK exposure as requiring a new vault and migration
  of notes through export/import. The planned design: verify the password,
  generate a new MK plus a fresh recovery key (shown and confirmed like a
  regeneration), rewrap both credentials and bump a rotation epoch recorded
  in the sync manifest, then re-seal and re-upload every manifest-listed
  snapshot/delta under the new MK before publishing the new manifest;
  recovery points are re-sealed or invalidated in the same operation, and
  devices refuse artifacts from older epochs. Exported `.fnec` files keep
  their embedded (old) wrapped keys and stay readable — delete them when
  rotating after a compromise. The same migration wave will wrap the native
  SQLCipher key under the MK (stored wrapped in secure storage, opened only
  after unlock, with the current raw key migrated on first unlock), so the
  local database also requires the vault password everywhere, like the web
  database already does.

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
- Sharing with per-recipient key envelopes using a hybrid X25519 + ML-KEM-768
  key exchange and AES-256-GCM payloads.
