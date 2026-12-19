import 'dart:convert';

import 'package:crypto/crypto.dart';

import '../../data/app_database.dart';
import '../backup/snapshot_document.dart';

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

  final AppDatabase _db;

  static String hashNote(String title, String content) {
    return sha256.convert(utf8.encode('$title\u0000$content')).toString();
  }

  Future<Map<String, String>> load() async {
    final raw = await _db.getSetting(settingKey);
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

  Future<void> save(Map<String, String> baselines) {
    return _db.setSetting(settingKey, jsonEncode(baselines));
  }

  /// Records the content of notes contained in an uploaded snapshot/delta.
  ///
  /// Only the notes present in [document] are updated, so a local edit made
  /// while the upload was in flight remains detected as a local change.
  Future<void> rememberDocument(SnapshotDocument document) async {
    final baselines = await load();
    rememberDocumentInto(baselines, document);
    await save(baselines);
  }

  static void rememberDocumentInto(
    Map<String, String> baselines,
    SnapshotDocument document,
  ) {
    final noteSyncIds = <int, String>{};
    for (final row in document.syncIds) {
      final entity = row['entity'];
      final localId = row['localId'];
      final syncId = row['syncId'];
      if (entity == 'note' && localId is int && syncId is String) {
        noteSyncIds[localId] = syncId;
      }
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
      baselines[syncId] = hashNote(
        row['title'] as String? ?? '',
        row['content'] as String? ?? '',
      );
    }
  }

  /// Initializes missing baselines for notes that were not edited during the
  /// current sync. Notes edited after [stableBefore] are left for the uploaded
  /// delta/snapshot to record.
  Future<void> fillMissing({required DateTime stableBefore}) async {
    final baselines = await load();
    final mappings = await _db.allSyncIds();
    final noteSyncIds = <int, String>{
      for (final row in mappings)
        if (row.entity == 'note') row.localId: row.syncId,
    };
    final existingSyncIds = noteSyncIds.values.toSet();
    final previousLength = baselines.length;
    baselines.removeWhere((syncId, _) => !existingSyncIds.contains(syncId));
    var changed = baselines.length != previousLength;
    for (final note in await _db.allNotes()) {
      final syncId = noteSyncIds[note.id];
      if (syncId == null || baselines.containsKey(syncId)) {
        continue;
      }
      if (note.updatedAt.isAfter(stableBefore)) {
        continue;
      }
      baselines[syncId] = hashNote(note.title, note.content);
      changed = true;
    }
    if (changed) {
      await save(baselines);
    }
  }
}
