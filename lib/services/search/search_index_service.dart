import 'dart:convert';

import 'package:drift/drift.dart';

import '../../core/delta_utils.dart';
import '../../core/non_fatal_errors.dart';
import '../../data/app_database.dart';
import '../../data/database_lifecycle.dart';
import 'attachment_text_extractor.dart';

/// Maintains the full-text index for notes and attachment text.
class SearchIndexService {
  SearchIndexService({
    required this.database,
    required this.extractor,
    this.now,
  });

  /// Bumped whenever extraction capabilities improve (e.g. plain-text
  /// attachments or OCR failure classification). Existing `done` rows are
  /// preserved; only previously empty `failed`/`unsupported` rows are queued
  /// once automatically so the user never has to trigger a manual reindex.
  static const int extractorVersion = 2;
  static const String extractorVersionSettingKey =
      'searchIndexExtractorVersion';
  static const int maxSessionRetriesPerItem = 2;

  final AppDatabase database;
  final AttachmentExtractor extractor;
  final DateTime Function()? now;

  bool _initialized = false;
  Future<void>? _pendingRun;
  Future<void>? _inlineRun;
  Future<void>? _syncRun;
  bool _pendingRequested = false;
  bool _inlineRequested = false;
  bool _syncRequested = false;
  bool _syncRetryRequested = false;
  DateTime? _lastFailureRetryAt;
  final Map<String, int> _sessionRetries = <String, int>{};

  DateTime get _now => now?.call() ?? DateTime.now();

  bool get _isUnavailable =>
      database.isClosed || DatabaseLifecycle.instance.isSuspended;

  Future<void> initialize() async {
    if (_initialized || _isUnavailable) {
      return;
    }
    // Transient OCR/extraction failures land in a terminal 'failed' state
    // that the pending-only drain never revisits. Give them one retry per
    // app launch by resetting failed rows to pending here.
    await _resetTerminalFailures();
    await _upgradeExtractorIndexIfNeeded();
    await _ensureAttachmentRows();
    await _ensureInlineImageRows();
    await _setupFts();
    // Only mark initialized after the work succeeded: if one step throws
    // (e.g. the inline-image backfill), a later initialize() can retry
    // instead of the session being permanently skipped.
    _initialized = true;
  }

  /// Incrementally reconciles missing rows, FTS gaps, newly cached blobs, and
  /// (optionally) transient failures without clearing already-indexed text.
  Future<void> syncIndex({
    bool retryFailed = false,
    Duration retryCooldown = const Duration(minutes: 5),
  }) {
    final active = _syncRun;
    if (active != null) {
      _syncRequested = true;
      if (retryFailed) {
        _syncRetryRequested = true;
      }
      return active;
    }
    late final Future<void> tracked;
    final run = _runSyncLoop(
      initialRetryFailed: retryFailed,
      retryCooldown: retryCooldown,
    );
    tracked = run.whenComplete(() {
      if (identical(_syncRun, tracked)) {
        _syncRun = null;
      }
    });
    _syncRun = tracked;
    return tracked;
  }

  Future<void> _runSyncLoop({
    required bool initialRetryFailed,
    required Duration retryCooldown,
  }) async {
    var retryFailed = initialRetryFailed;
    do {
      _syncRequested = false;
      _syncRetryRequested = false;
      if (_isUnavailable) {
        return;
      }
      if (!_initialized) {
        await initialize();
      } else {
        await _ensureAttachmentRows();
        await _ensureInlineImageRows();
        await _repairMissingFtsEntries();
      }
      if (_isUnavailable) {
        return;
      }
      if (retryFailed) {
        await _retryEligibleFailures(cooldown: retryCooldown);
      }
      await processPending();
      retryFailed = _syncRetryRequested;
    } while (_syncRequested && !_isUnavailable);
  }

  Future<void> _upgradeExtractorIndexIfNeeded() async {
    try {
      final stored = int.tryParse(
        (await database.getSetting(extractorVersionSettingKey)) ?? '',
      );
      if (stored != null && stored >= extractorVersion) {
        return;
      }
      await database.customStatement(
        "UPDATE attachment_texts SET status = 'pending' "
        "WHERE status IN ('failed', 'unsupported') AND content = ''",
      );
      await database.customStatement(
        "UPDATE note_image_texts SET status = 'pending' "
        "WHERE status IN ('failed', 'unsupported') AND content = ''",
      );
      await database.setSetting(
        extractorVersionSettingKey,
        '$extractorVersion',
      );
    } catch (error, stackTrace) {
      NonFatalErrors.report(
        error,
        context: 'search-index:upgrade',
        stackTrace: stackTrace,
      );
    }
  }

  Future<void> _retryEligibleFailures({required Duration cooldown}) async {
    final currentTime = _now;
    final lastRetry = _lastFailureRetryAt;
    if (lastRetry != null && currentTime.difference(lastRetry) < cooldown) {
      return;
    }
    _lastFailureRetryAt = currentTime;
    try {
      final failedAttachments = await (database.select(
        database.attachmentTexts,
      )..where((row) => row.status.equals('failed'))).get();
      for (final row in failedAttachments) {
        final key = 'att:${row.attachmentId}';
        final attempts = _sessionRetries[key] ?? 0;
        if (attempts >= maxSessionRetriesPerItem) {
          continue;
        }
        final attachment = await database.getAttachment(
          row.attachmentId,
          allowRemoteFetch: false,
        );
        if (attachment == null ||
            !attachment.cached ||
            (attachment.size > 0 && attachment.bytes.isEmpty)) {
          continue;
        }
        _sessionRetries[key] = attempts + 1;
        await (database.update(database.attachmentTexts)
              ..where((item) => item.attachmentId.equals(row.attachmentId)))
            .write(const AttachmentTextsCompanion(status: Value('pending')));
      }

      final failedImages = await (database.select(
        database.noteImageTexts,
      )..where((row) => row.status.equals('failed'))).get();
      for (final row in failedImages) {
        final key = 'img:${row.noteId}:${row.imageHash}';
        final attempts = _sessionRetries[key] ?? 0;
        if (attempts >= maxSessionRetriesPerItem) {
          continue;
        }
        _sessionRetries[key] = attempts + 1;
        await (database.update(database.noteImageTexts)..where(
              (item) =>
                  item.noteId.equals(row.noteId) &
                  item.imageHash.equals(row.imageHash),
            ))
            .write(const NoteImageTextsCompanion(status: Value('pending')));
      }
    } catch (error, stackTrace) {
      NonFatalErrors.report(
        error,
        context: 'search-index:retry',
        stackTrace: stackTrace,
      );
    }
  }

  Future<void> _resetTerminalFailures() async {
    try {
      await (database.update(database.attachmentTexts)
            ..where((row) => row.status.equals('failed')))
          .write(const AttachmentTextsCompanion(status: Value('pending')));
      await (database.update(database.noteImageTexts)
            ..where((row) => row.status.equals('failed')))
          .write(const NoteImageTextsCompanion(status: Value('pending')));
    } catch (error, stackTrace) {
      NonFatalErrors.report(
        error,
        context: 'search-index',
        stackTrace: stackTrace,
      );
      // Tables may not exist on very old databases yet; the ensure-steps
      // below (and migrations) cover that path.
    }
  }

  /// Rebuilds derived search data after a backup or recovery-point restore.
  ///
  /// [SnapshotDocument.restoreInto] clears the FTS tables and recreates the
  /// pending rows, so this repopulates the FTS index and runs PDF/OCR
  /// extraction for the restored attachments and inline images.
  Future<void> rebuildAfterRestore() async {
    await _ensureAttachmentRows();
    await _ensureInlineImageRows();
    await _setupFts();
    _initialized = true;
    await processPending();
  }

  /// Clears every FTS table so stale matches from a previous vault cannot
  /// survive a restore. Each table is cleared independently: a missing
  /// table (FTS5 unavailable) is swallowed, matching the restore paths
  /// that previously inlined this loop.
  static Future<void> clearFtsTables(AppDatabase database) async {
    for (final table in const [
      'note_search',
      'attachment_search',
      'image_search',
    ]) {
      try {
        await database.customStatement('DELETE FROM $table');
      } catch (_) {
        // The FTS table may not exist if FTS5 was unavailable.
      }
    }
  }

  Future<void> _ensureAttachmentRows() async {
    try {
      await database.customStatement(
        "INSERT INTO attachment_texts (attachment_id, note_id, status) "
        "SELECT id, note_id, 'pending' FROM attachments "
        "WHERE id NOT IN (SELECT attachment_id FROM attachment_texts)",
      );
    } catch (error, stackTrace) {
      NonFatalErrors.report(
        error,
        context: 'search-index',
        stackTrace: stackTrace,
      );
      // The table is created by the migration; a failure here must not block
      // the app.
    }
  }

  Future<void> _setupFts() async {
    try {
      await database.customStatement(
        "CREATE VIRTUAL TABLE IF NOT EXISTS note_search USING fts5("
        "note_id UNINDEXED, title, body, "
        "tokenize='unicode61 remove_diacritics 2')",
      );
      await database.customStatement(
        "CREATE VIRTUAL TABLE IF NOT EXISTS attachment_search USING fts5("
        "attachment_id UNINDEXED, note_id UNINDEXED, body, "
        "tokenize='unicode61 remove_diacritics 2')",
      );
      await database.customStatement(
        "CREATE TRIGGER IF NOT EXISTS note_search_ai AFTER INSERT ON notes BEGIN "
        "INSERT INTO note_search(note_id,title,body) "
        "VALUES (new.id,new.title,new.plain_text); END",
      );
      await database.customStatement(
        "CREATE TRIGGER IF NOT EXISTS note_search_au "
        "AFTER UPDATE OF title, plain_text ON notes BEGIN "
        "DELETE FROM note_search WHERE note_id = old.id; "
        "INSERT INTO note_search(note_id,title,body) "
        "VALUES (new.id,new.title,new.plain_text); END",
      );
      await database.customStatement(
        "CREATE TRIGGER IF NOT EXISTS note_search_ad AFTER DELETE ON notes BEGIN "
        "DELETE FROM note_search WHERE note_id = old.id; END",
      );
      await database.customStatement(
        "CREATE TRIGGER IF NOT EXISTS attachment_search_ai "
        "AFTER INSERT ON attachment_texts BEGIN "
        "INSERT INTO attachment_search(attachment_id,note_id,body) "
        "VALUES (new.attachment_id,new.note_id,new.content); END",
      );
      await database.customStatement(
        "CREATE TRIGGER IF NOT EXISTS attachment_search_au "
        "AFTER UPDATE OF content ON attachment_texts BEGIN "
        "DELETE FROM attachment_search WHERE attachment_id = old.attachment_id; "
        "INSERT INTO attachment_search(attachment_id,note_id,body) "
        "VALUES (new.attachment_id,new.note_id,new.content); END",
      );
      await database.customStatement(
        "CREATE TRIGGER IF NOT EXISTS attachment_search_ad "
        "AFTER DELETE ON attachment_texts BEGIN "
        "DELETE FROM attachment_search "
        "WHERE attachment_id = old.attachment_id; END",
      );
      await database.customStatement(
        "CREATE VIRTUAL TABLE IF NOT EXISTS image_search USING fts5("
        "note_id UNINDEXED, body, "
        "tokenize='unicode61 remove_diacritics 2')",
      );
      await _repairMissingFtsEntries();
      database.ftsAvailable = true;
    } catch (_) {
      database.ftsAvailable = false;
    }
  }

  Future<void> _repairMissingFtsEntries() async {
    if (!database.ftsAvailable && _initialized) {
      return;
    }
    try {
      await database.customStatement(
        "INSERT INTO note_search(note_id,title,body) "
        "SELECT id,title,plain_text FROM notes "
        "WHERE id NOT IN (SELECT note_id FROM note_search)",
      );
      await database.customStatement(
        "INSERT INTO attachment_search(attachment_id,note_id,body) "
        "SELECT attachment_id,note_id,content FROM attachment_texts "
        "WHERE attachment_id NOT IN "
        "(SELECT attachment_id FROM attachment_search)",
      );
      await database.customStatement(
        "INSERT INTO image_search(note_id,body) "
        "SELECT note_id, group_concat(content, char(10)) "
        "FROM note_image_texts WHERE status = 'done' AND content <> '' "
        "GROUP BY note_id HAVING note_id NOT IN "
        "(SELECT note_id FROM image_search)",
      );
    } catch (error, stackTrace) {
      if (_initialized) {
        NonFatalErrors.report(
          error,
          context: 'search-index:fts-repair',
          stackTrace: stackTrace,
        );
      } else {
        rethrow;
      }
    }
  }

  Future<void> reindexAll() async {
    await _ensureAttachmentRows();
    await _ensureInlineImageRows();
    await database.customStatement(
      "UPDATE attachment_texts SET status = 'pending', content = ''",
    );
    await database.customStatement(
      "UPDATE note_image_texts SET status = 'pending', content = ''",
    );
    try {
      await database.customStatement("DELETE FROM image_search");
    } catch (error, stackTrace) {
      NonFatalErrors.report(
        error,
        context: 'search-index',
        stackTrace: stackTrace,
      );
      // FTS is optional; the fallback LIKE search still works.
    }
    await processPending();
    await processPendingInlineImages();
  }

  Future<void> processPending() {
    final active = _pendingRun;
    if (active != null) {
      _pendingRequested = true;
      return active;
    }
    late final Future<void> tracked;
    final run = _runPendingLoop();
    tracked = run.whenComplete(() {
      if (identical(_pendingRun, tracked)) {
        _pendingRun = null;
      }
    });
    _pendingRun = tracked;
    return tracked;
  }

  Future<void> _runPendingLoop() async {
    do {
      _pendingRequested = false;
      await _drainPendingAttachments();
      await processPendingInlineImages();
    } while (_pendingRequested);
  }

  Future<void> _drainPendingAttachments() async {
    if (_isUnavailable) {
      return;
    }
    final List<String> ids;
    try {
      ids = await database.pendingAttachmentIds();
    } catch (_) {
      if (_isUnavailable) {
        return;
      }
      rethrow;
    }
    // Load pending blobs one at a time instead of materializing every pending
    // attachment (up to 80 MB each) in memory at once.
    for (final id in ids) {
      if (_isUnavailable) {
        return;
      }
      final Attachment? attachment;
      try {
        attachment = await database.getAttachment(id, allowRemoteFetch: false);
      } catch (_) {
        if (_isUnavailable) {
          return;
        }
        rethrow;
      }
      if (attachment == null ||
          !attachment.cached ||
          (attachment.size > 0 && attachment.bytes.isEmpty)) {
        // The attachment is stored encrypted on Drive and has not been
        // downloaded yet; its extracted text will arrive through sync.
        continue;
      }
      await indexAttachment(attachment);
    }
  }

  Future<void> indexAttachment(Attachment attachment) async {
    if (_isUnavailable) {
      return;
    }
    try {
      final result = await extractor.extract(attachment);
      if (_isUnavailable) {
        return;
      }
      await database.upsertAttachmentText(
        attachmentId: attachment.id,
        noteId: attachment.noteId,
        text: result.text,
        status: result.status,
        source: result.source,
        pageStarts: jsonEncode(
          result.pageStarts.map((start) => start.toJson()).toList(),
        ),
      );
    } catch (error, stackTrace) {
      if (_isUnavailable) {
        return;
      }
      NonFatalErrors.report(
        error,
        context: 'search-index:attachment',
        stackTrace: stackTrace,
      );
      try {
        await database.upsertAttachmentText(
          attachmentId: attachment.id,
          noteId: attachment.noteId,
          text: '',
          status: 'failed',
          source: '',
        );
      } catch (_) {
        // The attachment row may have been deleted in the meantime.
      }
    }
  }

  /// Queues and indexes inline images for imported notes immediately, then
  /// drains pending attachments/inline images once.
  Future<void> indexNotes(Iterable<int> noteIds) async {
    await initialize();
    for (final noteId in noteIds) {
      final note = await database.getNote(noteId);
      if (note != null) {
        await _syncInlineImagesForNote(note);
      }
    }
    await processPending();
  }

  Future<void> indexInlineImagesForNote(int noteId) async {
    final note = await database.getNote(noteId);
    if (note == null) {
      return;
    }
    final changed = await _syncInlineImagesForNote(note);
    if (changed) {
      await processPendingInlineImages();
    }
  }

  Future<void> _ensureInlineImageRows() async {
    final notes = await database.notesContainingInlineImages();
    final activeNoteIds = <int>{};
    for (final (noteId, content) in notes) {
      activeNoteIds.add(noteId);
      await _syncInlineImageContent(noteId, content);
    }
    // Clean up stale OCR rows for notes whose inline images were all removed.
    final indexedRows = await database.allNoteImageTexts();
    final staleNoteIds = <int>{
      for (final row in indexedRows)
        if (!activeNoteIds.contains(row.noteId)) row.noteId,
    };
    for (final noteId in staleNoteIds) {
      await database.deleteObsoleteNoteImageTexts(noteId, const <String>{});
    }
  }

  Future<bool> _syncInlineImagesForNote(Note note) {
    return _syncInlineImageContent(note.id, note.content);
  }

  Future<bool> _syncInlineImageContent(int noteId, String content) async {
    final hashes = _imageHashes(content);
    final existing = await (database.select(
      database.noteImageTexts,
    )..where((row) => row.noteId.equals(noteId))).get();
    final known = {for (final row in existing) row.imageHash};
    var changed = false;
    for (final hash in hashes) {
      if (!known.contains(hash)) {
        await database.upsertNoteImageText(
          noteId: noteId,
          imageHash: hash,
          content: '',
          status: 'pending',
        );
        changed = true;
      }
    }
    var removed = false;
    for (final row in existing) {
      if (!hashes.contains(row.imageHash)) {
        await database.deleteNoteImageText(noteId, row.imageHash);
        removed = true;
        changed = true;
      }
    }
    if (removed) {
      await _refreshImageSearch(noteId);
    }
    return changed;
  }

  Future<void> processPendingInlineImages() {
    final active = _inlineRun;
    if (active != null) {
      _inlineRequested = true;
      return active;
    }
    late final Future<void> tracked;
    final run = _runInlineLoop();
    tracked = run.whenComplete(() {
      if (identical(_inlineRun, tracked)) {
        _inlineRun = null;
      }
    });
    _inlineRun = tracked;
    return tracked;
  }

  Future<void> _runInlineLoop() async {
    do {
      _inlineRequested = false;
      await _drainPendingInlineImages();
    } while (_inlineRequested);
  }

  Future<void> _drainPendingInlineImages() async {
    if (_isUnavailable) {
      return;
    }
    final List<NoteImageText> pending;
    try {
      pending = await database.pendingNoteImageTexts();
    } catch (_) {
      if (_isUnavailable) {
        return;
      }
      rethrow;
    }
    final byNote = <int, List<NoteImageText>>{};
    for (final row in pending) {
      byNote.putIfAbsent(row.noteId, () => []).add(row);
    }
    for (final entry in byNote.entries) {
      if (_isUnavailable) {
        return;
      }
      final noteId = entry.key;
      final Note? note;
      try {
        note = await database.getNote(noteId);
      } catch (_) {
        if (_isUnavailable) {
          return;
        }
        rethrow;
      }
      final noteHashes = note == null
          ? const <String>{}
          : inlineImageHashes(note.content);
      final uris = note == null
          ? const <String, String>{}
          : inlineImageDataUrisByHash(note.content);
      var searchDirty = false;
      for (final row in entry.value) {
        if (_isUnavailable) {
          return;
        }
        if (note == null || !noteHashes.contains(row.imageHash)) {
          await database.deleteNoteImageText(row.noteId, row.imageHash);
          searchDirty = true;
          continue;
        }
        var uri = uris[row.imageHash];
        if (uri != null && !uri.startsWith('data:image/')) {
          uri = null;
        }
        uri ??= await database.getMediaDataUri(row.imageHash);
        if (uri == null) {
          // Image bytes are lazy and not cached on this device yet; keep the
          // pending row so OCR runs once they are downloaded/synced.
          continue;
        }
        final bytes = _decodeDataUri(uri);
        if (bytes == null) {
          await database.upsertNoteImageText(
            noteId: row.noteId,
            imageHash: row.imageHash,
            content: '',
            status: 'failed',
          );
          searchDirty = true;
          continue;
        }
        try {
          final result = await extractor.extractImage(bytes);
          if (_isUnavailable) {
            return;
          }
          await database.upsertNoteImageText(
            noteId: row.noteId,
            imageHash: row.imageHash,
            content: result.text,
            status: result.status,
          );
        } catch (error, stackTrace) {
          if (_isUnavailable) {
            return;
          }
          NonFatalErrors.report(
            error,
            context: 'search-index:inline-image',
            stackTrace: stackTrace,
          );
          try {
            await database.upsertNoteImageText(
              noteId: row.noteId,
              imageHash: row.imageHash,
              content: '',
              status: 'failed',
            );
          } catch (_) {
            // The note or image row may have been deleted in the meantime.
          }
        }
        searchDirty = true;
      }
      if (searchDirty) {
        await _refreshImageSearch(noteId);
      }
    }
  }

  Future<void> _refreshImageSearch(int noteId) async {
    if (!database.ftsAvailable) {
      return;
    }
    try {
      await database.customStatement(
        'DELETE FROM image_search WHERE note_id = ?',
        [noteId],
      );
      final rows =
          await (database.select(database.noteImageTexts)..where(
                (row) =>
                    row.noteId.equals(noteId) &
                    row.status.equals('done') &
                    row.content.isNotValue(''),
              ))
              .get();
      final body = rows
          .map((row) => row.content.trim())
          .where((text) => text.isNotEmpty)
          .join('\n');
      if (body.isNotEmpty) {
        await database.customStatement(
          'INSERT INTO image_search(note_id, body) VALUES (?, ?)',
          [noteId, body],
        );
      }
    } catch (error, stackTrace) {
      NonFatalErrors.report(
        error,
        context: 'search-index',
        stackTrace: stackTrace,
      );
      // FTS is optional; the fallback LIKE search still works.
    }
  }

  Set<String> _imageHashes(String content) => inlineImageHashes(content);

  Uint8List? _decodeDataUri(String uri) => decodeDataUriBytes(uri);
}
