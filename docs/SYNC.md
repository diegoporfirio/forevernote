# Device synchronization (manifest v3 — incremental, lazy blobs, integrity checks)

Sync uses Google Drive as transport and the same `.fnec` format as backups, but
each device publishes only what changed since its last sync. The app syncs when
it opens or resumes, periodically while open, and shortly after local changes.

## Flow

1. Read the authenticated `sync-manifest.fnmn` from the `ForeverNote` folder.
   If rollback checking is enabled and the remote sequence is lower than the
   last sequence seen on this device, abort without applying anything.
2. If the device never synced, or the latest full snapshot is newer than
   `lastSyncAt`, download and merge the full snapshot first. Snapshots uploaded
   by this device are skipped (tracked by file ID and by the document
   `deviceId`), so an older local snapshot is never merged back as if it came
   from another device. A synced device also skips a newer snapshot when the
   manifest's `coversDeltaIds` are all in its applied-delta set or in the
   pending deltas it is about to apply in this sync (the snapshot would only
   repeat the same state).
3. Lazy blobs: cloud snapshots/deltas (`externalBlobs: true`) carry metadata
   and references only for attachments, embedded media and note versions.
   Their content lives encrypted in `ForeverNote/blobs/blob_<sha256>.fnb`
   (chunked AES-256-GCM, AAD binds vault ID + SHA-256) and is deduplicated by
   hash across notes, versions, snapshots and deltas. Receiving devices store
   lazy placeholders (`cached = false`) and sync extracted search text
   (`attachment_texts` / `note_image_texts`) separately so full-text search
   works before the original blob is downloaded. Opening an attachment, image
   or history version fetches and verifies the blob on demand; a configurable
   LRU cache (`blobCacheLimitMb`, default 1024 MB) evicts only blobs confirmed
   on Drive. Local `.fnec` backups and recovery points still embed bytes for
   self-containment (recovery points embed only blobs not yet synced).
4. List `ForeverNote/deltas`, ignore this device's own deltas (by filename and
   by the document `deviceId`) and deltas already applied, decrypt each one
   with the master key, and merge in chronological order (oldest first). Drive
   lists files newest-first; replaying an older delta after a newer one used
   to roll back a note edited more than once before another device synced.
5. Merge rules:
   - notebooks and tags are created or updated;
   - new notes are imported with attachments and tags;
   - existing notes compare their content hash with the per-note sync baseline
     (the last title/content exchanged with Drive). A note changed only on one
     side is fast-forwarded without a conflict; only when both sides diverged
     from the same baseline is the losing version preserved as a copy with
     `(conflict …)` in the title. Without a baseline (for example right after
     restoring an older backup), `updatedAt` is used as the fallback criterion;
   - every local title/content edit increments the note `revision`, stored in
     the baseline with the content hash. A remote version whose revision is
     lower than the baseline revision is an out-of-order replay and is ignored
     without a conflict, even if the local note did not change; a legitimate
     edit with a skewed older timestamp has a higher revision and is applied;
   - an edit is also included in the uploaded delta when its content hash
     differs from the baseline even if its `updatedAt` is older than
     `lastSyncAt`, so clock skew or a sync race cannot strand local changes;
   - remote tombstones move the note to the local trash (the content is not
     destroyed) and prevent it from coming back;
   - attachments keep their stable IDs; an incomplete remote snapshot never
     deletes local attachments, while an explicit deletion propagates through
     an `attachment` tombstone;
   - reminders are matched by stable IDs (`syncIds`) and merged by `updatedAt`
     (last write wins); creation, edits, completion and deletion propagate,
     with reminders using `reminder` tombstones;
   - edits made in the same second as a remote deletion are preserved as a copy
     before the original goes to the trash when the local content diverged from
     the baseline.
6. Capture a delta with everything changed since `lastSyncAt` minus two seconds
   (including extracted search text changes), upload any referenced blobs not
   already known on Drive, and upload the delta as
   `<deviceId>_<timestamp>.fnec`.
7. If there is no full snapshot or the newest snapshot on Drive (from any
   device) is older than 24 hours, upload a new full snapshot and refresh
   `vault.json`. A stale local `lastCloudSnapshotAt` no longer makes every
   device upload its own daily snapshot.
8. Prune deltas that are older than both the configured retention and the
   latest full snapshot. Deltas not covered by a snapshot are never deleted.
   Applied-delta IDs are kept locally so snapshot coverage checks remain valid
   after pruning.
9. Seal and upload a new sync manifest (format v3) with a higher sequence.
10. Store `lastSyncAt`, the applied-delta list, and the manifest sequence.

## Per-note sync (note editor button)

The sync button in the note editor synchronizes only the current note instead
of the whole vault:

1. Reads the authenticated manifest and downloads only the sealed per-note file
   `ForeverNote/notes/note_<syncId>.fns` for that note (no snapshot and no
   unrelated deltas/blobs).
2. Compares the local and remote note state (`updatedAt`, `revision`, content
   hash). The latest state wins and overwrites the older one without creating a
   conflict copy. If the remote wins, only that note, its notebook, tags,
   attachments metadata, inline media references, reminders and extracted search
   text are merged.
3. If the local note wins, uploads its missing encrypted blobs, the updated
   per-note file and a scoped delta containing only that note, then publishes
   a new manifest so regular full syncs on the other devices also receive it.
4. Full syncs keep the per-note files up to date for every note changed in an
   uploaded delta (and upload tombstone note files for permanent deletions).
   When a legacy vault has no per-note file yet and the cloud manifest is ahead,
   the first note sync falls back to one full sync (latest-wins for that note)
   and creates the per-note file for subsequent scoped syncs.

## Automatic sync and retention

- **Sync on open** (Settings → Data) syncs when the vault is unlocked and Drive
  is connected, at most once per minute.
- **Sync after changes** debounces database writes for 20 seconds and uploads
  the local delta.
- **Sync while open** runs every 1, 5, 15, 30, or 60 minutes, or is disabled.
- **Keep backups** controls how many full snapshots stay on Drive (5, 10, 20,
  50, 100, or never).
- **Keep sync deltas** keeps covered deltas for 7, 30, or 90 days, or never
  deletes them.
- **Check for rollback** compares the manifest sequence. Disable it only when
  you intentionally reset or replace the Drive folder.
- **Local attachment cache** chooses the eviction limit for on-demand blobs
  (256 MB, 512 MB, 1 GB, 2 GB, 4 GB or no limit).

## Data-loss safeguards

- A **recovery point** (a full encrypted snapshot stored inside the database) is
  created before any sync or restore that may change many notes. The last five
  are available in Settings → Data.
- Remote deletions never hard-delete note content; they move the note to trash.
  Deleting an attachment or reminder deliberately records a tombstone so the
  deletion propagates; merely omitting an attachment from a partial snapshot
  does not delete it.
- Conflict copies preserve both sides, including edits made in the same second.
- Reminder changes are included in deltas and merged by `updatedAt`; after a
  sync or restore the local notification schedule is refreshed.
- The upload is rejected unless the bytes are a sealed `.fnec` file. The Drive
  size is checked after upload and the expected size is checked after download.
- The AES-GCM tag authenticates the payload; truncated or modified files fail
  before merging.
- If the cloud deletion fails during **Delete all data**, local data is kept.
- Interrupted database migrations are recovered from the original plaintext or
  encrypted copy.

## Stable identities

Every note, notebook, tag, and reminder receives a UUID in `syncIds`, mapped to
the local integer ID. Snapshots include this map. The welcome note and default
notebook use fixed UUIDs so a new installation does not duplicate them on first
sync. Attachment IDs are UUIDs carried in the snapshot itself.

## Conflicts

- Both sides edited: a copy is created with a `(local conflict …)` or
  `(remote conflict …)` suffix. When several pending deltas for the same note
  arrive in one sync, the existing unresolved conflict copy is reused and
  updated to the losing side's latest version instead of creating a new copy
  per revision; a copy edited by the user is left untouched and a new copy is
  preserved instead.
- A permanent deletion wins over an older edit; a newer edit "resurrects" the
  note.
- A remote deletion moves the note to the local trash instead of erasing it.
- Edit and delete in the same second: the local edit is preserved as a copy
  before the original goes to trash.
- Per-note content baselines distinguish real concurrent edits from replayed
  own snapshots, outdated remote snapshots, clock skew and same-second
  timestamps. A remote snapshot uploaded by this device is ignored, which
  prevents single-device syncs from generating conflict copies.
- The two-second `lastSyncAt` margin remains as a fallback when a note has no
  baseline yet (for example after restoring an older backup), because SQLite
  stores timestamps with second precision.
- Note templates merge by name: templates from another device are added without
  overwriting local ones.
- Attachments are deduplicated by name/hash/size; an explicit deletion
  propagates via tombstone and prevents the file from being re-added by the
  other device.
- Reminders are merged by `updatedAt`; concurrent edits resolve last-write-wins
  and do not create conflict copies. A remote deletion wins unless the local
  reminder was edited after the deletion.
- Tags have no timestamp: the local name wins in this version. Renaming a tag
  does not propagate.

## Integrity

- `.fnec` uploads are validated before they reach Drive.
- Downloads check the expected size, and AES-GCM authenticates the content.
- `sync-manifest.fnmn` is sealed with the master key and contains a monotonic
  sequence. A lower remote sequence is a rollback and aborts the sync.
- A missing manifest with a local sequence greater than zero is treated as
  suspicious; the user can disable the check to rebuild it.

## Sync status and conflicts

- The sidebar chip combines the Drive connection, connectivity, pending local
  changes, and the last sync: synced, syncing, pending, offline, local-only, or
  error. Each note compares its `updatedAt` with `lastSyncAt` and shows its own
  badge.
- The note editor header has a sync button. It flushes the note being edited
  before syncing, shows a spinner while running, reloads the note when the merge
  changed it (without discarding unsaved typing), and reports the result or
  error in a snackbar.
- Local changes mark the vault as pending. When connectivity returns, the app
  schedules a sync automatically.
- When both devices edit the same note, `SnapshotMergeService` keeps a copy and
  records both versions in `note_conflicts`. The editor shows a banner and a
  colored side-by-side comparison; the banner adapts to narrow phone screens.
  Restoring a version records a note version first and marks the conflict
  resolved. Both notes remain until the user deletes them.
- The conflict table is local to the device that detected the merge; the
  preserved copy note syncs like any other note.

## Known limitations

- No real-time push or background sync while the app is closed.
- Two devices syncing at the same time can create a conflict copy; there is no
  distributed lock.
- The conflict comparison is shown only on the device that detected the
  conflict. The copy note is available everywhere.
- Changes only to tags/templates without a note, notebook, or reminder change
  may not produce a delta until the next change.
- Restoring a backup rebuilds the local search index (PDF/OCR extraction runs
  again for restored attachments and inline images); a manual reindex is
  available if needed.
- Old backups v1 remain restorable; merging requires snapshots v2+. Snapshots
  and deltas from newer builds store inline images once in a `media` section
  and reference them as `fnmedia:<sha256>`; legacy inline payloads remain
  readable and are converted when restored or captured. Cloud sync documents
  are schema v8 / manifest v3 and require all devices sharing the vault to be
  updated; older builds reject the manifest cleanly.
- Blobs in `ForeverNote/blobs/` are content-addressed and never pruned
  automatically; orphaned blobs from deleted notes may remain until manual
  cleanup/delete-all.
- Restoring a backup or recovery point keeps lazy placeholders for synced
  blobs; opening those attachments/images/versions offline reports that a
  Google Drive connection is needed.

## Tests

`test/snapshot_merge_test.dart` covers:
- initial merge of notes, notebooks, tags, and attachments;
- conflicts when both devices edit the same note;
- an older remote version replayed after a newer one is ignored without
  rolling the note back or creating a conflict;
- partial remote snapshots that do not delete local notes;
- attachments preserved when the remote snapshot omits them;
- attachment deletion propagation and reminder merge/edit/delete;
- permanent deletion through a tombstone (note goes to trash);
- same-second edit/delete preservation.

`test/note_sync_baselines_test.dart` covers:
- local-only and remote-only edits being merged without conflict;
- concurrent edits still creating a conflict;
- remote deletions not conflicting when the local note is unchanged;
- sync baselines (hashes, timestamps, and revisions) and the own-snapshot
  marker staying out of backup snapshots.

`test/backup_controller_test.dart` covers:
- encrypted backup and restore;
- snapshot bootstrap when the remote snapshot is newer than `lastSyncAt`;
- repeated single-device syncs not creating conflicts from its own snapshot;
- applying remote deltas oldest-first so a table created on Android survives
  syncing Mac and returning to Android without false conflicts;
- uploading a local edit whose timestamp is older than the last sync;
- delta retention only for deltas covered by a snapshot;
- rollback detection and missing-manifest protection;
- authenticated manifest upload after sync;
- explicit backup refusing to overwrite another vault's manifest while repairing
  a corrupt one;
- local file backups not delaying the 24-hour cloud snapshot.

`test/note_sync_button_test.dart` covers:
- the sync button in the note editor header saving the current edit before
  syncing;
- reloading merged content and showing the conflict banner after syncing;
- explaining when Google Drive is not connected.

`test/sync_manifest_test.dart` covers sealing, tamper detection, wrong keys, and
sequence generation.
