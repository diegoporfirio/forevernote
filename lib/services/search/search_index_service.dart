import 'dart:convert';

import 'package:crypto/crypto.dart';
import 'package:drift/drift.dart';

import '../../data/app_database.dart';
import 'attachment_text_extractor.dart';

/// Maintains the full-text index for notes and attachment text.
class SearchIndexService {
  SearchIndexService({required this.database, required this.extractor});

  final AppDatabase database;
  final AttachmentExtractor extractor;

  bool _initialized = false;
  bool _processing = false;
  bool _processingInlineImages = false;

  Future<void> initialize() async {
    if (_initialized) {
      return;
    }
    _initialized = true;
    await _ensureAttachmentRows();
    await _ensureInlineImageRows();
    await _setupFts();
  }

  Future<void> _ensureAttachmentRows() async {
    try {
      await database.customStatement(
        "INSERT INTO attachment_texts (attachment_id, note_id, status) "
        "SELECT id, note_id, 'pending' FROM attachments "
        "WHERE id NOT IN (SELECT attachment_id FROM attachment_texts)",
      );
    } catch (_) {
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
        "CREATE VIRTUAL TABLE IF NOT EXISTS image_search USING fts5("
        "note_id UNINDEXED, body, "
        "tokenize='unicode61 remove_diacritics 2')",
      );
      await database.customStatement(
        "INSERT INTO image_search(note_id,body) "
        "SELECT note_id, group_concat(content, char(10)) "
        "FROM note_image_texts WHERE status = 'done' AND content <> '' "
        "GROUP BY note_id HAVING note_id NOT IN "
        "(SELECT note_id FROM image_search)",
      );
      database.ftsAvailable = true;
    } catch (_) {
      database.ftsAvailable = false;
    }
  }

  Future<void> reindexAll() async {
    await _ensureAttachmentRows();
    await database.customStatement(
      "UPDATE attachment_texts SET status = 'pending', content = ''",
    );
    await database.customStatement(
      "UPDATE note_image_texts SET status = 'pending', content = ''",
    );
    try {
      await database.customStatement("DELETE FROM image_search");
    } catch (_) {
      // FTS is optional; the fallback LIKE search still works.
    }
    await processPending();
  }

  Future<void> processPending() async {
    if (_processing) {
      return;
    }
    _processing = true;
    try {
      final attachments = await database.attachmentsNeedingText();
      for (final attachment in attachments) {
        await indexAttachment(attachment);
      }
      await processPendingInlineImages();
    } finally {
      _processing = false;
    }
  }

  Future<void> indexAttachment(Attachment attachment) async {
    final result = await extractor.extract(attachment);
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
  }

  Future<void> indexInlineImagesForNote(int noteId) async {
    final note = await database.getNote(noteId);
    if (note == null) {
      return;
    }
    await _syncInlineImagesForNote(note);
    await processPendingInlineImages();
  }

  Future<void> _ensureInlineImageRows() async {
    final notes = await database.allNotes();
    for (final note in notes) {
      await _syncInlineImagesForNote(note);
    }
  }

  Future<void> _syncInlineImagesForNote(Note note) async {
    final hashes = _imageHashes(note.content);
    final existing = await (database.select(
      database.noteImageTexts,
    )..where((row) => row.noteId.equals(note.id))).get();
    final known = {for (final row in existing) row.imageHash};
    for (final hash in hashes) {
      if (!known.contains(hash)) {
        await database.upsertNoteImageText(
          noteId: note.id,
          imageHash: hash,
          content: '',
          status: 'pending',
        );
      }
    }
    for (final row in existing) {
      if (!hashes.contains(row.imageHash)) {
        await database.deleteNoteImageText(note.id, row.imageHash);
        await _refreshImageSearch(note.id);
      }
    }
  }

  Future<void> processPendingInlineImages() async {
    if (_processingInlineImages) {
      return;
    }
    _processingInlineImages = true;
    try {
      await _processPendingInlineImages();
    } finally {
      _processingInlineImages = false;
    }
  }

  Future<void> _processPendingInlineImages() async {
    final pending = await database.pendingNoteImageTexts();
    for (final row in pending) {
      final note = await database.getNote(row.noteId);
      if (note == null) {
        continue;
      }
      final uri = _imageDataUri(note.content, row.imageHash);
      if (uri == null) {
        await database.deleteNoteImageText(row.noteId, row.imageHash);
        await _refreshImageSearch(row.noteId);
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
        continue;
      }
      final result = await extractor.extractImage(bytes);
      await database.upsertNoteImageText(
        noteId: row.noteId,
        imageHash: row.imageHash,
        content: result.text,
        status: result.status,
      );
      await _refreshImageSearch(row.noteId);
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
    } catch (_) {
      // FTS is optional; the fallback LIKE search still works.
    }
  }

  Set<String> _imageHashes(String content) {
    final hashes = <String>{};
    try {
      final decoded = jsonDecode(content);
      if (decoded is! List) {
        return hashes;
      }
      for (final operation in decoded) {
        if (operation is! Map) {
          continue;
        }
        final insert = operation['insert'];
        if (insert is Map && insert['image'] is String) {
          hashes.add(_hash(insert['image'] as String));
        }
      }
    } catch (_) {
      // Ignore malformed content.
    }
    return hashes;
  }

  String? _imageDataUri(String content, String hash) {
    try {
      final decoded = jsonDecode(content);
      if (decoded is! List) {
        return null;
      }
      for (final operation in decoded) {
        if (operation is! Map) {
          continue;
        }
        final insert = operation['insert'];
        if (insert is Map && insert['image'] is String) {
          final uri = insert['image'] as String;
          if (_hash(uri) == hash) {
            return uri;
          }
        }
      }
    } catch (_) {
      // Ignore malformed content.
    }
    return null;
  }

  String _hash(String value) => sha256.convert(utf8.encode(value)).toString();

  Uint8List? _decodeDataUri(String uri) {
    final comma = uri.indexOf(',');
    if (comma < 0) {
      return null;
    }
    try {
      return Uint8List.fromList(base64Decode(uri.substring(comma + 1)));
    } on FormatException {
      return null;
    }
  }
}
