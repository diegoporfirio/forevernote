import 'dart:convert';

import 'package:crypto/crypto.dart';

import '../../core/delta_utils.dart';
import '../../data/app_database.dart';
import '../backup/snapshot_document.dart';

/// Content hash of a note as last exchanged with the cloud, together with the
/// note metadata that produced it.
///
/// The revision lets the merge reject an older remote copy that arrives after
/// a newer one (for example when deltas are replayed out of order) without
/// relying on wall-clock timestamps, which can be skewed between devices.
class NoteSyncBaseline {
  const NoteSyncBaseline({required this.hash, this.updatedAt, this.revision});

  final String hash;
  final DateTime? updatedAt;
  final int? revision;
}

/// Tracks the title/content hash of each note as last exchanged with the
/// cloud.
///
/// Merge decisions use this baseline to tell which side actually changed since
/// the previous sync. A note that only changed locally is never reported as a
/// conflict just because an older remote snapshot or delta still carries the
/// previous version (or has a clock-skewed timestamp).
class NoteSyncBaselines {
  const NoteSyncBaselines(this._db);

  static const String settingKey = 'noteSyncBaselines';
  static const String updatedAtSettingKey = 'noteSyncBaselinesUpdatedAt';
  static const String revisionSettingKey = 'noteSyncBaselinesRevision';

  final AppDatabase _db;

  static String hashNote(String title, String content) {
    return sha256.convert(utf8.encode('$title\u0000$content')).toString();
  }

  /// Canonical signature of an attachment inside a note hash.
  static String attachmentSignature({
    required String id,
    required String sha256,
    required String name,
    required int size,
  }) {
    return '$id|$sha256|$name|$size';
  }

  /// Versioned hash covering content plus all synced note metadata.
  ///
  /// The `v2:` prefix lets the merge keep reading baselines written by older
  /// versions that only hashed title + content.
  static String hashNoteState({
    required String title,
    required String content,
    String? notebookSyncId,
    bool isPinned = false,
    bool isTrashed = false,
    Iterable<String> tagSyncIds = const <String>[],
    Iterable<String> attachmentSignatures = const <String>[],
  }) {
    final tags = tagSyncIds.toSet().toList()..sort();
    final attachments = attachmentSignatures.toSet().toList()..sort();
    final payload = jsonEncode(<Object?>[
      2,
      title,
      content,
      notebookSyncId ?? '',
      isPinned,
      isTrashed,
      tags,
      attachments,
    ]);
    return 'v2:${sha256.convert(utf8.encode(payload))}';
  }

  /// Returns only the content hashes keyed by note sync id.
  ///
  /// Kept for callers and data written by older versions that only stored
  /// hashes. New code should prefer [loadBaselines].
  Future<Map<String, String>> load() async {
    final baselines = await loadBaselines();
    return {for (final entry in baselines.entries) entry.key: entry.value.hash};
  }

  Future<Map<String, NoteSyncBaseline>> loadBaselines() async {
    final hashes = await _loadStringMap(settingKey);
    if (hashes.isEmpty) {
      return <String, NoteSyncBaseline>{};
    }
    final timestamps = await _loadStringMap(updatedAtSettingKey);
    final revisions = await _loadStringMap(revisionSettingKey);
    return {
      for (final entry in hashes.entries)
        entry.key: NoteSyncBaseline(
          hash: entry.value,
          updatedAt: DateTime.tryParse(timestamps[entry.key] ?? ''),
          revision: int.tryParse(revisions[entry.key] ?? ''),
        ),
    };
  }

  Future<Map<String, String>> _loadStringMap(String key) async {
    final raw = await _db.getSetting(key);
    if (raw == null || raw.isEmpty) {
      return <String, String>{};
    }
    try {
      final decoded = jsonDecode(raw);
      if (decoded is Map) {
        return {
          for (final entry in decoded.entries)
            if (entry.key is String && entry.value is String)
              entry.key as String: entry.value as String,
        };
      }
    } on FormatException {
      // Ignore corrupted metadata and rebuild from the next sync.
    }
    return <String, String>{};
  }

  /// Saves only hashes, dropping timestamp metadata. Prefer [saveBaselines].
  Future<void> save(Map<String, String> baselines) {
    return saveBaselines({
      for (final entry in baselines.entries)
        entry.key: NoteSyncBaseline(hash: entry.value),
    });
  }

  Future<void> saveBaselines(Map<String, NoteSyncBaseline> baselines) async {
    // The three settings form one logical record; writing them outside a
    // transaction can leave a new hash paired with an old revision after a
    // crash, which breaks stale-remote detection on the next sync.
    await _db.transaction(() async {
      await _db.setSetting(
        settingKey,
        jsonEncode({
          for (final entry in baselines.entries) entry.key: entry.value.hash,
        }),
      );
      await _db.setSetting(
        updatedAtSettingKey,
        jsonEncode({
          for (final entry in baselines.entries)
            if (entry.value.updatedAt != null)
              entry.key: entry.value.updatedAt!.toUtc().toIso8601String(),
        }),
      );
      await _db.setSetting(
        revisionSettingKey,
        jsonEncode({
          for (final entry in baselines.entries)
            if (entry.value.revision != null)
              entry.key: '${entry.value.revision}',
        }),
      );
    });
  }

  static DateTime? _laterDate(DateTime? a, DateTime? b) {
    if (a == null) {
      return b;
    }
    if (b == null) {
      return a;
    }
    return a.isAfter(b) ? a : b;
  }

  /// Records [state] for [syncId], keeping the newest metadata when both refer
  /// to the same content.
  static void record(
    Map<String, NoteSyncBaseline> baselines,
    String syncId,
    String hash,
    DateTime? updatedAt, {
    int? revision,
  }) {
    final current = baselines[syncId];
    if (current != null && current.hash == hash) {
      final keepCurrentRevision =
          current.revision != null &&
          (revision == null || current.revision! >= revision);
      baselines[syncId] = NoteSyncBaseline(
        hash: hash,
        updatedAt: _laterDate(current.updatedAt, updatedAt),
        revision: keepCurrentRevision ? current.revision : revision,
      );
      return;
    }
    baselines[syncId] = NoteSyncBaseline(
      hash: hash,
      updatedAt: updatedAt ?? current?.updatedAt,
      revision: revision ?? current?.revision,
    );
  }

  /// Records the content of notes contained in an uploaded snapshot/delta.
  ///
  /// Only the notes present in [document] are updated, so a local edit made
  /// while the upload was in flight remains detected as a local change.
  Future<void> rememberDocument(SnapshotDocument document) async {
    final baselines = await loadBaselines();
    rememberDocumentBaselines(baselines, document);
    await saveBaselines(baselines);
  }

  static void rememberDocumentBaselines(
    Map<String, NoteSyncBaseline> baselines,
    SnapshotDocument document,
  ) {
    final noteSyncIds = _noteSyncIds(document);
    final notebookSyncIds = <int, String>{};
    final tagSyncIds = <int, String>{};
    for (final row in document.syncIds) {
      final entity = row['entity'];
      final localId = row['localId'];
      final syncId = row['syncId'];
      if (localId is! int || syncId is! String) {
        continue;
      }
      if (entity == 'notebook') {
        notebookSyncIds[localId] = syncId;
      } else if (entity == 'tag') {
        tagSyncIds[localId] = syncId;
      }
    }
    final tagsByNote = <int, List<String>>{};
    for (final row in document.noteTags) {
      final noteId = row['noteId'];
      final tagId = row['tagId'];
      if (noteId is! int || tagId is! int) {
        continue;
      }
      final syncId = tagSyncIds[tagId];
      if (syncId != null) {
        tagsByNote.putIfAbsent(noteId, () => []).add(syncId);
      }
    }
    final attachmentsByNote = <int, List<String>>{};
    for (final row in document.attachments) {
      final noteId = row['noteId'];
      if (noteId is! int) {
        continue;
      }
      attachmentsByNote
          .putIfAbsent(noteId, () => [])
          .add(
            attachmentSignature(
              id: row['id'] as String? ?? '',
              sha256: row['sha256'] as String? ?? '',
              name: row['name'] as String? ?? 'anexo',
              size: row['size'] as int? ?? 0,
            ),
          );
    }
    for (final row in document.notes) {
      final localId = row['id'];
      if (localId is! int) {
        continue;
      }
      final syncId = noteSyncIds[localId];
      if (syncId == null) {
        continue;
      }
      final notebookLocalId = row['notebookId'];
      // Captured documents may dehydrate inline images to `fnmedia:`
      // references while live note rows can hold hydrated data URIs. Hash the
      // canonical dehydrated form so both sides compare equal.
      final content = dehydrateInlineImages(row['content'] as String? ?? '');
      record(
        baselines,
        syncId,
        hashNoteState(
          title: row['title'] as String? ?? '',
          content: content,
          notebookSyncId: notebookLocalId is int
              ? notebookSyncIds[notebookLocalId]
              : null,
          isPinned: row['isPinned'] as bool? ?? false,
          isTrashed: row['isTrashed'] as bool? ?? false,
          tagSyncIds: tagsByNote[localId] ?? const [],
          attachmentSignatures: attachmentsByNote[localId] ?? const [],
        ),
        _date(row['updatedAt']),
        revision: row['revision'] is int ? row['revision'] as int : null,
      );
    }
  }

  /// Legacy helper that updates only the hash map.
  static void rememberDocumentInto(
    Map<String, String> baselines,
    SnapshotDocument document,
  ) {
    final noteSyncIds = _noteSyncIds(document);
    for (final row in document.notes) {
      final localId = row['id'];
      if (localId is! int) {
        continue;
      }
      final syncId = noteSyncIds[localId];
      if (syncId == null) {
        continue;
      }
      baselines[syncId] = hashNote(
        row['title'] as String? ?? '',
        row['content'] as String? ?? '',
      );
    }
  }

  static Map<int, String> _noteSyncIds(SnapshotDocument document) {
    final noteSyncIds = <int, String>{};
    for (final row in document.syncIds) {
      final entity = row['entity'];
      final localId = row['localId'];
      final syncId = row['syncId'];
      if (entity == 'note' && localId is int && syncId is String) {
        noteSyncIds[localId] = syncId;
      }
    }
    return noteSyncIds;
  }

  static DateTime? _date(Object? value) {
    if (value is String) {
      final parsed = DateTime.tryParse(value);
      if (parsed != null) {
        return parsed;
      }
    }
    return null;
  }

  Future<Map<int, String>> _localNoteHashes(List<Note> notes) async {
    await _db.ensureAllSyncIds();
    final mappings = await _db.allSyncIds();
    final notebookSyncIds = <int, String>{
      for (final row in mappings)
        if (row.entity == 'notebook') row.localId: row.syncId,
    };
    final tagSyncIds = <int, String>{
      for (final row in mappings)
        if (row.entity == 'tag') row.localId: row.syncId,
    };
    final tagsByNote = <int, List<String>>{};
    for (final row in await _db.allNoteTags()) {
      final syncId = tagSyncIds[row.tagId];
      if (syncId != null) {
        tagsByNote.putIfAbsent(row.noteId, () => []).add(syncId);
      }
    }
    final attachmentsByNote = <int, List<String>>{};
    for (final attachment in await _db.allAttachmentMetadata()) {
      attachmentsByNote
          .putIfAbsent(attachment.noteId, () => [])
          .add(
            attachmentSignature(
              id: attachment.id,
              sha256: attachment.sha256,
              name: attachment.name,
              size: attachment.size,
            ),
          );
    }
    return {
      for (final note in notes)
        note.id: hashNoteState(
          title: note.title,
          content: dehydrateInlineImages(note.content),
          notebookSyncId: note.notebookId == null
              ? null
              : notebookSyncIds[note.notebookId!],
          isPinned: note.isPinned,
          isTrashed: note.isTrashed,
          tagSyncIds: tagsByNote[note.id] ?? const [],
          attachmentSignatures: attachmentsByNote[note.id] ?? const [],
        ),
    };
  }

  /// Canonical sync hash of the local note right now, or null if it no
  /// longer exists. Used by per-note sync to compare against the note file.
  Future<String?> currentNoteHash(int noteId) async {
    final note = await _db.getNote(noteId);
    if (note == null) {
      return null;
    }
    final hashes = await _localNoteHashes([note]);
    return hashes[noteId];
  }

  /// Local notes whose current content differs from the last synced baseline.
  ///
  /// Used as an extra safety net so an edit is uploaded even when its local
  /// timestamp is older than `lastSyncAt` (clock skew or a sync race).
  Future<Set<int>> locallyChangedNoteIds() async {
    final baselines = await loadBaselines();
    if (baselines.isEmpty) {
      return <int>{};
    }
    final notes = await _db.allNotes();
    final hashes = await _localNoteHashes(notes);
    final mappings = await _db.allSyncIds();
    final syncIdByLocalId = <int, String>{
      for (final row in mappings)
        if (row.entity == 'note') row.localId: row.syncId,
    };
    final changed = <int>{};
    for (final note in notes) {
      final syncId = syncIdByLocalId[note.id];
      if (syncId == null) {
        continue;
      }
      final baseline = baselines[syncId];
      if (baseline == null) {
        continue;
      }
      final hash = baseline.hash.startsWith('v2:')
          ? hashes[note.id]!
          : hashNote(note.title, note.content);
      if (hash != baseline.hash) {
        changed.add(note.id);
      }
    }
    return changed;
  }

  /// Records every current note as already synchronized. Used right after a
  /// cloud bootstrap restore so the restored snapshot is the merge baseline
  /// and later remote deltas fast-forward without timestamp assumptions.
  Future<void> recordCurrentState() async {
    final notes = await _db.allNotes();
    final hashes = await _localNoteHashes(notes);
    final mappings = await _db.allSyncIds();
    final syncIdByLocalId = <int, String>{
      for (final row in mappings)
        if (row.entity == 'note') row.localId: row.syncId,
    };
    final baselines = <String, NoteSyncBaseline>{};
    for (final note in notes) {
      final syncId = syncIdByLocalId[note.id];
      if (syncId == null) {
        continue;
      }
      baselines[syncId] = NoteSyncBaseline(
        hash: hashes[note.id]!,
        updatedAt: note.updatedAt,
        revision: note.revision,
      );
    }
    await saveBaselines(baselines);
  }

  /// Initializes missing baselines for notes that were not edited during the
  /// current sync. Notes edited after [stableBefore] are left for the uploaded
  /// delta/snapshot to record.
  Future<void> fillMissing({required DateTime stableBefore}) async {
    final baselines = await loadBaselines();
    final notes = await _db.allNotes();
    final hashes = await _localNoteHashes(notes);
    final mappings = await _db.allSyncIds();
    final noteSyncIds = <int, String>{
      for (final row in mappings)
        if (row.entity == 'note') row.localId: row.syncId,
    };
    final existingSyncIds = noteSyncIds.values.toSet();
    final previousLength = baselines.length;
    baselines.removeWhere((syncId, _) => !existingSyncIds.contains(syncId));
    var changed = baselines.length != previousLength;
    for (final note in notes) {
      final syncId = noteSyncIds[note.id];
      if (syncId == null || baselines.containsKey(syncId)) {
        continue;
      }
      if (note.updatedAt.isAfter(stableBefore)) {
        continue;
      }
      baselines[syncId] = NoteSyncBaseline(
        hash: hashes[note.id]!,
        updatedAt: note.updatedAt,
        revision: note.revision,
      );
      changed = true;
    }
    if (changed) {
      await saveBaselines(baselines);
    }
  }
}
