import '../../data/app_database.dart';
import 'attachment_text_extractor.dart';

/// Maintains the full-text index for notes and attachment text.
class SearchIndexService {
  SearchIndexService({required this.database, required this.extractor});

  final AppDatabase database;
  final AttachmentExtractor extractor;

  bool _initialized = false;
  bool _processing = false;

  Future<void> initialize() async {
    if (_initialized) {
      return;
    }
    _initialized = true;
    await _ensureAttachmentRows();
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
    );
  }
}
