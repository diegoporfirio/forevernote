import 'package:drift/drift.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../data/app_database.dart';
import '../../providers.dart';

class BulkNoteSnapshot {
  const BulkNoteSnapshot({
    required this.noteId,
    required this.notebookId,
    required this.isPinned,
    required this.isTrashed,
    required this.tagIds,
  });

  final int noteId;
  final int? notebookId;
  final bool isPinned;
  final bool isTrashed;
  final Set<int> tagIds;
}

/// Applies bulk note operations and can restore a prior snapshot for undo.
class NotesBulkActions {
  NotesBulkActions(this._database);

  final AppDatabase _database;

  Future<List<BulkNoteSnapshot>> snapshot(Iterable<int> noteIds) async {
    final ids = noteIds.toSet();
    final notes = await _database.notesByIds(ids);
    final noteTags = await _database.allNoteTags();
    final tagsByNote = <int, Set<int>>{};
    for (final row in noteTags) {
      if (ids.contains(row.noteId)) {
        tagsByNote.putIfAbsent(row.noteId, () => {}).add(row.tagId);
      }
    }
    return [
      for (final note in notes)
        BulkNoteSnapshot(
          noteId: note.id,
          notebookId: note.notebookId,
          isPinned: note.isPinned,
          isTrashed: note.isTrashed,
          tagIds: tagsByNote[note.id] ?? const {},
        ),
    ];
  }

  Future<void> restore(List<BulkNoteSnapshot> snapshots) async {
    if (snapshots.isEmpty) {
      return;
    }
    await _database.transaction(() async {
      for (final snapshot in snapshots) {
        await (_database.update(
          _database.notes,
        )..where((row) => row.id.equals(snapshot.noteId))).write(
          NotesCompanion(
            notebookId: Value(snapshot.notebookId),
            isPinned: Value(snapshot.isPinned),
            isTrashed: Value(snapshot.isTrashed),
            updatedAt: Value(DateTime.now()),
          ),
        );
        await _database.setNoteTags(
          snapshot.noteId,
          snapshot.tagIds,
          touchNote: false,
        );
      }
    });
  }

  Future<void> setPinned(Iterable<int> noteIds, bool pinned) async {
    final ids = noteIds.toSet();
    await _database.transaction(() async {
      for (final id in ids) {
        await _database.setPinned(id, pinned);
      }
    });
  }

  Future<void> moveToNotebook(Iterable<int> noteIds, int? notebookId) async {
    final ids = noteIds.toSet();
    await _database.transaction(() async {
      for (final id in ids) {
        await _database.setNoteNotebook(id, notebookId);
      }
    });
  }

  Future<void> addTags(Iterable<int> noteIds, Iterable<int> tagIds) async {
    final ids = noteIds.toSet();
    final add = tagIds.toSet();
    if (ids.isEmpty || add.isEmpty) {
      return;
    }
    final noteTags = await _database.allNoteTags();
    final existing = <int, Set<int>>{};
    for (final row in noteTags) {
      if (ids.contains(row.noteId)) {
        existing.putIfAbsent(row.noteId, () => {}).add(row.tagId);
      }
    }
    await _database.transaction(() async {
      for (final id in ids) {
        final next = {...?existing[id], ...add};
        await _database.setNoteTags(id, next);
      }
    });
  }

  Future<void> setTrashed(Iterable<int> noteIds, bool trashed) async {
    final ids = noteIds.toSet();
    await _database.transaction(() async {
      for (final id in ids) {
        await _database.setTrashed(id, trashed);
      }
    });
  }
}

final notesBulkActionsProvider = Provider<NotesBulkActions>((ref) {
  return NotesBulkActions(ref.watch(databaseProvider));
});
