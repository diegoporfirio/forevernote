import 'dart:async';
import 'dart:convert';

import 'package:drift/drift.dart';
import 'package:drift/native.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:forevernote/data/app_database.dart';
import 'package:forevernote/services/backup/snapshot_document.dart';
import 'package:forevernote/services/search/attachment_text_extractor.dart';
import 'package:forevernote/services/search/page_start.dart';
import 'package:forevernote/services/search/search_fts_query.dart';
import 'package:forevernote/services/search/search_index_service.dart';
import 'package:forevernote/services/search/search_text.dart';

class _FakeExtractor implements AttachmentExtractor {
  _FakeExtractor(this.text);

  String text;
  int calls = 0;
  Completer<void>? gate;

  @override
  Future<AttachmentExtraction> extract(Attachment attachment) async {
    calls++;
    final pending = gate;
    if (pending != null) {
      await pending.future;
    }
    return AttachmentExtraction(
      text: text,
      status: 'done',
      source: 'fake',
      pageStarts: const [PageStart(page: 1, offset: 0)],
    );
  }

  @override
  Future<AttachmentExtraction> extractImage(Uint8List imageBytes) async {
    calls++;
    return AttachmentExtraction(
      text: text,
      status: 'done',
      source: 'fake',
      pageStarts: const [PageStart(page: 1, offset: 0)],
    );
  }
}

String _delta(String text) => jsonEncode([
  {'insert': '$text\n'},
]);

void main() {
  test('initialize retries attachments stuck in the failed state', () async {
    final database = AppDatabase(NativeDatabase.memory());
    addTearDown(database.close);
    final noteId = await database.createNote(
      title: 'Retry',
      content: _delta('texto'),
    );
    await database.insertAttachment(
      AttachmentsCompanion.insert(
        id: 'pdf-retry',
        noteId: noteId,
        name: 'retry.pdf',
        mimeType: 'application/pdf',
        size: 4,
        sha256: 'abc',
        bytes: Uint8List.fromList([1, 2, 3, 4]),
      ),
    );
    // Simulate a previous session where extraction terminally failed.
    await database.customStatement(
      "UPDATE attachment_texts SET status = 'failed'",
    );

    final extractor = _FakeExtractor('texto recuperado');
    final service = SearchIndexService(
      database: database,
      extractor: extractor,
    );
    await service.initialize();
    expect((await database.getAttachmentText('pdf-retry'))?.status, 'pending');

    await service.processPending();
    expect((await database.getAttachmentText('pdf-retry'))?.status, 'done');
    expect(extractor.calls, greaterThan(0));
  });

  test('concurrent processPending calls share one extraction drain', () async {
    final database = AppDatabase(NativeDatabase.memory());
    addTearDown(database.close);
    final noteId = await database.createNote(
      title: 'Concorrência',
      content: _delta('texto'),
    );
    await database.insertAttachment(
      AttachmentsCompanion.insert(
        id: 'pdf-concurrent',
        noteId: noteId,
        name: 'concorrente.pdf',
        mimeType: 'application/pdf',
        size: 4,
        sha256: 'abc',
        bytes: Uint8List.fromList([1, 2, 3, 4]),
      ),
    );
    final extractor = _FakeExtractor('texto')..gate = Completer<void>();
    final service = SearchIndexService(
      database: database,
      extractor: extractor,
    );
    await service.initialize();

    final first = service.processPending();
    final second = service.processPending();
    final third = service.processPending();
    await Future<void>.delayed(const Duration(milliseconds: 10));
    extractor.gate!.complete();
    await Future.wait([first, second, third]);

    expect(extractor.calls, 1);
    expect(
      (await database.getAttachmentText('pdf-concurrent'))?.status,
      'done',
    );
  });

  test(
    'search tokenizer supports non-Latin text and decomposed accents',
    () async {
      final database = AppDatabase(NativeDatabase.memory());
      addTearDown(database.close);
      final noteId = await database.createNote(
        title: 'Café 東京',
        content: _delta('coração e 東京'),
      );
      final service = SearchIndexService(
        database: database,
        extractor: _FakeExtractor(''),
      );
      await service.initialize();
      await service.processPending();

      expect(SearchFtsQuery.build('café 東京'), contains('"東京"*'));
      expect(
        (await database.watchNotes(query: '東京').first).map((n) => n.id),
        contains(noteId),
      );
      final folded = foldForSearch('corac\u0327a\u0303o');
      expect(folded, 'coracao');
      final match = buildSearchMatch(
        text: 'corac\u0327a\u0303o exemplo',
        query: 'coração',
        source: SearchMatchSource.note,
      );
      expect(match == null, isFalse);
    },
  );

  test('indexes note text and attachment text for full-text search', () async {
    final database = AppDatabase(NativeDatabase.memory());
    addTearDown(database.close);

    final noteId = await database.createNote(
      title: 'Contrato',
      content: _delta('informação importante sobre o imóvel'),
    );
    await database.insertAttachment(
      AttachmentsCompanion.insert(
        id: 'pdf-1',
        noteId: noteId,
        name: 'contrato.pdf',
        mimeType: 'application/pdf',
        size: 4,
        sha256: 'abc',
        bytes: Uint8List.fromList([1, 2, 3, 4]),
      ),
    );

    final service = SearchIndexService(
      database: database,
      extractor: _FakeExtractor('contrato de aluguel do apartamento'),
    );
    await service.initialize();
    await service.processPending();

    expect(database.ftsAvailable, isTrue);
    expect(
      (await database.watchNotes(query: 'informacao').first).map((n) => n.id),
      contains(noteId),
    );
    expect(
      (await database.watchNotes(query: 'aluguel').first).map((n) => n.id),
      contains(noteId),
    );
    expect((await database.watchNotes(query: 'inexistente').first), isEmpty);

    final indexed = await database.getAttachmentText('pdf-1');
    expect(indexed?.status, 'done');
    expect(indexed?.content, contains('aluguel'));
    expect(indexed?.pageStarts, contains('"page":1'));
  });

  test('does not index plaintext inside encrypted snippets', () async {
    final database = AppDatabase(NativeDatabase.memory());
    addTearDown(database.close);

    final content = jsonEncode([
      {'insert': 'visível '},
      {
        'insert': {
          'encrypted_text': jsonEncode({'v': 1, 'cipherText': 'segredo'}),
        },
      },
      {'insert': ' fim\n'},
    ]);
    final noteId = await database.createNote(
      title: 'Criptografada',
      content: content,
    );
    final note = await database.getNote(noteId);
    expect(note?.plainText, isNot(contains('segredo')));

    final service = SearchIndexService(
      database: database,
      extractor: _FakeExtractor(''),
    );
    await service.initialize();
    expect(await database.watchNotes(query: 'segredo').first, isEmpty);
    expect(
      (await database.watchNotes(query: 'visível').first).map((n) => n.id),
      contains(noteId),
    );
  });

  test('indexes OCR text from inline images', () async {
    final database = AppDatabase(NativeDatabase.memory());
    addTearDown(database.close);

    final content = jsonEncode([
      {'insert': 'antes '},
      {
        'insert': {'image': 'data:image/png;base64,AQID'},
      },
      {'insert': ' depois\n'},
    ]);
    final noteId = await database.createNote(
      title: 'Com imagem',
      content: content,
    );
    final extractor = _FakeExtractor('texto escrito na imagem inline');
    final service = SearchIndexService(
      database: database,
      extractor: extractor,
    );
    await service.initialize();
    await service.processPending();

    expect(
      (await database.watchNotes(query: 'inline').first).map((n) => n.id),
      contains(noteId),
    );
    expect((await database.allNoteImageTexts()).single.status, 'done');
  });

  test('splits hyphenated and punctuated queries into tokens', () async {
    final database = AppDatabase(NativeDatabase.memory());
    addTearDown(database.close);
    final noteId = await database.createNote(
      title: 'Bem-vindo ao ForeverNote',
      content: _delta('nota inicial'),
    );
    final service = SearchIndexService(
      database: database,
      extractor: _FakeExtractor(''),
    );
    await service.initialize();

    expect(SearchFtsQuery.build('Bem-vindo'), '"Bem"* AND "vindo"*');
    expect(SearchFtsQuery.build('  ---  '), equals(null));
    expect(SearchFtsQuery.build('"alpha beta"'), '"alpha beta"');
    expect(
      SearchFtsQuery.build('alpha "beta gamma" delta'),
      '"alpha"* AND "beta gamma" AND "delta"*',
    );
    expect(SearchFtsQuery.build('AND OR NOT'), '"AND"* AND "OR"* AND "NOT"*');
    expect(SearchFtsQuery.build('OR* NOT*'), '"OR"* AND "NOT"*');
    expect(
      await database.watchNotes(query: 'AND OR NOT').first,
      isA<List<Note>>(),
    );
    expect(SearchFtsQuery.likeTerms('alpha "beta gamma"'), [
      'alpha',
      'beta gamma',
    ]);
    expect(
      (await database.watchNotes(query: 'Bem-vindo').first).map((n) => n.id),
      contains(noteId),
    );
    expect(
      (await database.watchNotes(query: 'bem vindo').first).map((n) => n.id),
      contains(noteId),
    );
  });

  test('supports multiple terms and falls back to LIKE', () async {
    final database = AppDatabase(NativeDatabase.memory());
    addTearDown(database.close);

    final noteId = await database.createNote(
      title: 'Alpha',
      content: _delta('alpha beta gamma'),
    );
    await database.insertAttachment(
      AttachmentsCompanion.insert(
        id: 'image-1',
        noteId: noteId,
        name: 'foto.png',
        mimeType: 'image/png',
        size: 1,
        sha256: 'def',
        bytes: Uint8List.fromList([1]),
      ),
    );

    final service = SearchIndexService(
      database: database,
      extractor: _FakeExtractor('texto escrito na imagem'),
    );
    await service.initialize();
    await service.processPending();

    expect((await database.watchNotes(query: 'alpha beta').first), isNotEmpty);
    expect((await database.watchNotes(query: 'alpha delta').first), isEmpty);

    database.ftsAvailable = false;
    expect(
      (await database.watchNotes(query: 'imagem').first).map((n) => n.id),
      contains(noteId),
    );
  });

  test('falls back to literal LIKE matching when FTS is unavailable', () async {
    final database = AppDatabase(NativeDatabase.memory());
    addTearDown(database.close);
    final alphaId = await database.createNote(
      title: 'Alpha',
      content: _delta('beta'),
    );
    database.ftsAvailable = false;

    expect(await database.watchNotes(query: '%').first, isEmpty);
    expect(await database.watchNotes(query: '_').first, isEmpty);
    expect(
      (await database.watchNotes(query: 'alpha').first).map((note) => note.id),
      [alphaId],
    );
    final spacedId = await database.createNote(
      title: 'Outra',
      content: _delta('alpha intermediário beta'),
    );
    expect(
      (await database.watchNotes(query: 'alpha beta').first).map((n) => n.id),
      containsAll([alphaId, spacedId]),
    );
    expect(
      (await database.watchNotes(query: '"alpha intermediário"').first).map(
        (n) => n.id,
      ),
      [spacedId],
    );

    final percentId = await database.createNote(
      title: '100% certo',
      content: _delta('ok'),
    );
    expect(
      (await database.watchNotes(query: '100%').first).map((note) => note.id),
      [percentId],
    );
  });

  test('supports quoted exact phrases with FTS', () async {
    final database = AppDatabase(NativeDatabase.memory());
    addTearDown(database.close);
    final firstId = await database.createNote(
      title: 'Primeira',
      content: _delta('alpha beta gamma'),
    );
    final secondId = await database.createNote(
      title: 'Segunda',
      content: _delta('alpha x beta'),
    );
    final service = SearchIndexService(
      database: database,
      extractor: _FakeExtractor(''),
    );
    await service.initialize();

    expect(
      (await database.watchNotes(query: '"alpha beta"').first).map(
        (note) => note.id,
      ),
      [firstId],
    );
    expect(
      (await database.watchNotes(query: '"beta alpha"').first).map(
        (note) => note.id,
      ),
      isEmpty,
    );
    expect(
      (await database.watchNotes(query: 'beta').first).map((note) => note.id),
      containsAll([firstId, secondId]),
    );
  });

  test('reindexes all attachments on demand', () async {
    final database = AppDatabase(NativeDatabase.memory());
    addTearDown(database.close);
    final noteId = await database.createNote(
      title: 'Reindex',
      content: _delta('texto'),
    );
    await database.insertAttachment(
      AttachmentsCompanion.insert(
        id: 'pdf-reindex',
        noteId: noteId,
        name: 'doc.pdf',
        mimeType: 'application/pdf',
        size: 1,
        sha256: 'x',
        bytes: Uint8List.fromList([1]),
      ),
    );
    final extractor = _FakeExtractor('novo texto');
    final service = SearchIndexService(
      database: database,
      extractor: extractor,
    );
    await service.initialize();
    await service.processPending();
    expect(extractor.calls, 1);

    await service.reindexAll();
    expect(extractor.calls, 2);
    expect(
      (await database.getAttachmentText('pdf-reindex'))?.content,
      'novo texto',
    );
  });

  test('restore clears stale image matches and rebuilds derived index', () async {
    final target = AppDatabase(NativeDatabase.memory());
    final source = AppDatabase(NativeDatabase.memory());
    addTearDown(target.close);
    addTearDown(source.close);

    final imageContent = jsonEncode([
      {'insert': 'imagem '},
      {
        'insert': {'image': 'data:image/png;base64,AQID'},
      },
      {'insert': '\n'},
    ]);
    final oldNoteId = await target.createNote(
      title: 'Antiga',
      content: imageContent,
    );
    await target.insertAttachment(
      AttachmentsCompanion.insert(
        id: 'old-attachment',
        noteId: oldNoteId,
        name: 'old.pdf',
        mimeType: 'application/pdf',
        size: 3,
        sha256: 'old',
        bytes: Uint8List.fromList([1, 2, 3]),
      ),
    );
    final extractor = _FakeExtractor('texto antigo');
    final service = SearchIndexService(database: target, extractor: extractor);
    await service.initialize();
    await service.processPending();
    expect(
      (await target.watchNotes(query: 'antigo').first).map((note) => note.id),
      contains(oldNoteId),
    );

    final sourceNoteId = await source.createNote(
      title: 'Restaurada',
      content: imageContent,
    );
    await source.insertAttachment(
      AttachmentsCompanion.insert(
        id: 'restored-attachment',
        noteId: sourceNoteId,
        name: 'restored.pdf',
        mimeType: 'application/pdf',
        size: 3,
        sha256:
            '787c798e39a5bc1910355bae6d0cd87a36b2e10fd0202a83e3bb6b005da83472',
        bytes: Uint8List.fromList([4, 5, 6]),
      ),
    );
    final snapshot = await SnapshotDocument.capture(source);
    await snapshot.restoreInto(target);

    // The stale image OCR entry must be gone before anything is reindexed.
    expect(await target.watchNotes(query: 'antigo').first, isEmpty);
    expect(
      (await target.getAttachmentText('restored-attachment'))?.status,
      'pending',
    );
    expect(await target.pendingNoteImageTexts(), isNotEmpty);

    extractor.text = 'texto novo';
    await service.rebuildAfterRestore();

    final found = await target.watchNotes(query: 'novo').first;
    expect(found.map((note) => note.title), contains('Restaurada'));
    expect(
      (await target.getAttachmentText('restored-attachment'))?.content,
      contains('novo'),
    );
    expect(await target.watchNotes(query: 'antigo').first, isEmpty);
  });

  test('reindexAll creates missing inline image rows', () async {
    final database = AppDatabase(NativeDatabase.memory());
    addTearDown(database.close);
    final extractor = _FakeExtractor('');
    final service = SearchIndexService(
      database: database,
      extractor: extractor,
    );
    await service.initialize();
    await service.processPending();
    final noteId = await database.createNote(
      title: 'Nova com imagem',
      content: jsonEncode([
        {'insert': 'antes '},
        {
          'insert': {'image': 'data:image/png;base64,AQID'},
        },
        {'insert': '\n'},
      ]),
    );
    expect(await database.pendingNoteImageTexts(), isEmpty);

    extractor.text = 'texto reconhecido';
    await service.reindexAll();

    expect(
      (await database.watchNotes(query: 'reconhecido').first).map(
        (note) => note.id,
      ),
      contains(noteId),
    );
  });

  test('clears the search index when all data is deleted', () async {
    final database = AppDatabase(NativeDatabase.memory());
    addTearDown(database.close);
    final content = jsonEncode([
      {'insert': 'texto pesquisável '},
      {
        'insert': {'image': 'data:image/png;base64,AQID'},
      },
      {'insert': '\n'},
    ]);
    await database.createNote(title: 'Índice', content: content);
    final service = SearchIndexService(
      database: database,
      extractor: _FakeExtractor('texto da imagem'),
    );
    await service.initialize();
    await service.processPending();
    expect(await database.watchNotes(query: 'pesquisável').first, isNotEmpty);
    expect(await database.watchNotes(query: 'imagem').first, isNotEmpty);

    await database.clearAllData();

    expect(await database.watchNotes(query: 'pesquisável').first, isEmpty);
    expect(await database.watchNotes(query: 'imagem').first, isEmpty);
    final noteRows = await database
        .customSelect('SELECT COUNT(*) AS total FROM note_search')
        .getSingle();
    final imageRows = await database
        .customSelect('SELECT COUNT(*) AS total FROM image_search')
        .getSingle();
    expect(noteRows.read<int>('total'), 0);
    expect(imageRows.read<int>('total'), 0);
  });

  test('does not download lazy attachments or images while indexing; synced text is searchable', () async {
    final database = AppDatabase(NativeDatabase.memory());
    addTearDown(database.close);
    final noteId = await database.createNote(
      title: 'Busca lazy',
      content: '[{"insert":"texto da nota\\n"}]',
    );
    final sha = 'a' * 64;
    await database
        .into(database.attachments)
        .insert(
          AttachmentsCompanion.insert(
            id: 'att-lazy-search',
            noteId: noteId,
            name: 'remoto.pdf',
            mimeType: 'application/pdf',
            size: 100,
            sha256: sha,
            bytes: Uint8List(0),
            cached: const Value(false),
          ),
        );
    await database
        .into(database.attachmentTexts)
        .insert(
          AttachmentTextsCompanion.insert(
            attachmentId: 'att-lazy-search',
            noteId: noteId,
          ),
          mode: InsertMode.insertOrIgnore,
        );
    final extractor = _FakeExtractor('não deveria extrair');
    final service = SearchIndexService(
      database: database,
      extractor: extractor,
    );
    await service.initialize();
    await service.processPending();
    expect(extractor.calls, 0);
    final pending = await database.getAttachmentText('att-lazy-search');
    expect(pending?.status, 'pending');

    // Extracted text arrived from another device through sync.
    await database.mergeAttachmentText(
      attachmentId: 'att-lazy-search',
      noteId: noteId,
      content: 'contrato sincronizado',
      status: 'done',
      source: 'sync',
    );
    final matches = await database
        .customSelect(
          "SELECT note_id FROM attachment_search "
          "WHERE attachment_search MATCH 'contrato'",
        )
        .get();
    expect(matches.map((row) => row.read<int>('note_id')), contains(noteId));

    // Lazy inline image OCR rows stay pending (not deleted/failed) until
    // the image blob is cached.
    final imageHash = 'b' * 64;
    final imageNote = await database.createNote(
      title: 'Imagem lazy',
      content: jsonEncode([
        {
          'insert': {'image': 'fnmedia:$imageHash'},
        },
        {'insert': '\n'},
      ]),
    );
    await database.upsertNoteImageTextRow(
      noteId: imageNote,
      imageHash: imageHash,
      content: '',
      status: 'pending',
    );
    await service.processPendingInlineImages();
    expect(extractor.calls, 0);
    final rows = await (database.select(
      database.noteImageTexts,
    )..where((row) => row.noteId.equals(imageNote))).get();
    expect(rows.single.status, 'pending');
    expect(rows.single.content, '');
  });

  test('syncIndex indexes newly cached lazy blobs, new inline images, and cleans removed ones', () async {
    final database = AppDatabase(NativeDatabase.memory());
    addTearDown(database.close);
    final extractor = _FakeExtractor('texto do blob baixado');
    final service = SearchIndexService(
      database: database,
      extractor: extractor,
    );
    await service.initialize();
    await service.processPending();

    // 1. Lazy attachment starts uncached and pending.
    final noteId = await database.createNote(
      title: 'Nota lazy',
      content: _delta('corpo'),
    );
    await database
        .into(database.attachments)
        .insert(
          AttachmentsCompanion.insert(
            id: 'lazy-pdf',
            noteId: noteId,
            name: 'lazy.pdf',
            mimeType: 'application/pdf',
            size: 4,
            sha256: 'c' * 64,
            bytes: Uint8List(0),
            cached: const Value(false),
          ),
        );
    await service.syncIndex();
    expect(extractor.calls, 0);
    expect((await database.getAttachmentText('lazy-pdf'))?.status, 'pending');

    // Once downloaded into local cache, syncIndex picks it up automatically.
    await database.cacheAttachmentBytes(
      'lazy-pdf',
      Uint8List.fromList([1, 2, 3, 4]),
    );
    await service.syncIndex();
    expect(extractor.calls, 1);
    expect((await database.getAttachmentText('lazy-pdf'))?.status, 'done');
    expect(
      (await database.watchNotes(query: 'baixado').first).map((n) => n.id),
      contains(noteId),
    );

    // 2. Note created with an inline image outside the editor is discovered
    // by syncIndex without manual reindexAll.
    extractor.text = 'recibo mercado';
    final imageNoteId = await database.createNote(
      title: 'Recibo',
      content: jsonEncode([
        {
          'insert': {'image': 'data:image/png;base64,AQID'},
        },
        {'insert': '\n'},
      ]),
    );
    await service.syncIndex();
    expect(
      (await database.watchNotes(query: 'mercado').first).map((n) => n.id),
      contains(imageNoteId),
    );

    // 3. Removing the inline image cleans up its stale OCR match.
    await database.updateNoteFields(imageNoteId, content: _delta('sem foto'));
    await service.syncIndex();
    expect(await database.watchNotes(query: 'mercado').first, isEmpty);
  });

  test(
    'syncIndex retries transient failures with cooldown and session cap',
    () async {
      final database = AppDatabase(NativeDatabase.memory());
      addTearDown(database.close);
      final noteId = await database.createNote(
        title: 'Retry inteligente',
        content: _delta('nota'),
      );
      await database.insertAttachment(
        AttachmentsCompanion.insert(
          id: 'flaky-pdf',
          noteId: noteId,
          name: 'flaky.pdf',
          mimeType: 'application/pdf',
          size: 3,
          sha256: 'd' * 64,
          bytes: Uint8List.fromList([1, 2, 3]),
        ),
      );
      var clock = DateTime(2026, 12, 24, 9, 0);
      final extractor = _FlakyExtractor(failuresBeforeSuccess: 2);
      final service = SearchIndexService(
        database: database,
        extractor: extractor,
        now: () => clock,
      );
      await service.initialize();
      await service.processPending();
      expect((await database.getAttachmentText('flaky-pdf'))?.status, 'failed');
      expect(extractor.calls, 1);

      // First retry succeeds in re-queueing (still fails once).
      await service.syncIndex(
        retryFailed: true,
        retryCooldown: const Duration(minutes: 5),
      );
      expect(extractor.calls, 2);
      expect((await database.getAttachmentText('flaky-pdf'))?.status, 'failed');

      // Within cooldown: does not hammer the extractor.
      clock = clock.add(const Duration(minutes: 1));
      await service.syncIndex(
        retryFailed: true,
        retryCooldown: const Duration(minutes: 5),
      );
      expect(extractor.calls, 2);

      // After cooldown: retries and succeeds.
      clock = clock.add(const Duration(minutes: 6));
      await service.syncIndex(
        retryFailed: true,
        retryCooldown: const Duration(minutes: 5),
      );
      expect(extractor.calls, 3);
      expect((await database.getAttachmentText('flaky-pdf'))?.status, 'done');
      expect(
        (await database.getAttachmentText('flaky-pdf'))?.content,
        'recuperado automaticamente',
      );
    },
  );

  test('extractor version upgrade requeues empty unsupported rows while keeping done rows', () async {
    final database = AppDatabase(NativeDatabase.memory());
    addTearDown(database.close);
    final noteId = await database.createNote(
      title: 'Upgrade',
      content: _delta('nota'),
    );
    await database.insertAttachment(
      AttachmentsCompanion.insert(
        id: 'done-att',
        noteId: noteId,
        name: 'feito.pdf',
        mimeType: 'application/pdf',
        size: 3,
        sha256: 'e' * 64,
        bytes: Uint8List.fromList([1, 2, 3]),
      ),
    );
    await database.insertAttachment(
      AttachmentsCompanion.insert(
        id: 'old-unsupported',
        noteId: noteId,
        name: 'notas.txt',
        mimeType: 'text/plain',
        size: 3,
        sha256: 'f' * 64,
        bytes: Uint8List.fromList([1, 2, 3]),
      ),
    );
    await database.upsertAttachmentText(
      attachmentId: 'done-att',
      noteId: noteId,
      text: 'já indexado',
      status: 'done',
      source: 'pdf',
    );
    await database.upsertAttachmentText(
      attachmentId: 'old-unsupported',
      noteId: noteId,
      text: '',
      status: 'unsupported',
      source: 'none',
    );
    await database.setSetting(
      SearchIndexService.extractorVersionSettingKey,
      '1',
    );

    final extractor = _FakeExtractor('agora extraído');
    final service = SearchIndexService(
      database: database,
      extractor: extractor,
    );
    await service.initialize();
    await service.processPending();

    // Only the previously empty unsupported row was reprocessed.
    expect(extractor.calls, 1);
    expect(
      (await database.getAttachmentText('done-att'))?.content,
      'já indexado',
    );
    expect(
      (await database.getAttachmentText('old-unsupported'))?.content,
      'agora extraído',
    );
    expect(
      await database.getSetting(SearchIndexService.extractorVersionSettingKey),
      '${SearchIndexService.extractorVersion}',
    );
  });

  test('syncIndex indexes newly cached lazy blobs, new inline images, and cleans removed ones', () async {
    final database = AppDatabase(NativeDatabase.memory());
    addTearDown(database.close);
    final extractor = _FakeExtractor('texto do blob baixado');
    final service = SearchIndexService(
      database: database,
      extractor: extractor,
    );
    await service.initialize();
    await service.processPending();

    // 1. Lazy attachment starts uncached and pending.
    final noteId = await database.createNote(
      title: 'Nota lazy',
      content: _delta('corpo'),
    );
    await database
        .into(database.attachments)
        .insert(
          AttachmentsCompanion.insert(
            id: 'lazy-pdf',
            noteId: noteId,
            name: 'lazy.pdf',
            mimeType: 'application/pdf',
            size: 4,
            sha256: 'c' * 64,
            bytes: Uint8List(0),
            cached: const Value(false),
          ),
        );
    await service.syncIndex();
    expect(extractor.calls, 0);
    expect((await database.getAttachmentText('lazy-pdf'))?.status, 'pending');

    // Once downloaded into local cache, syncIndex picks it up automatically.
    await database.cacheAttachmentBytes(
      'lazy-pdf',
      Uint8List.fromList([1, 2, 3, 4]),
    );
    await service.syncIndex();
    expect(extractor.calls, 1);
    expect((await database.getAttachmentText('lazy-pdf'))?.status, 'done');
    expect(
      (await database.watchNotes(query: 'baixado').first).map((n) => n.id),
      contains(noteId),
    );

    // 2. Note created with an inline image outside the editor is discovered
    // by syncIndex without manual reindexAll.
    extractor.text = 'recibo mercado';
    final imageNoteId = await database.createNote(
      title: 'Recibo',
      content: jsonEncode([
        {
          'insert': {'image': 'data:image/png;base64,AQID'},
        },
        {'insert': '\n'},
      ]),
    );
    await service.syncIndex();
    expect(
      (await database.watchNotes(query: 'mercado').first).map((n) => n.id),
      contains(imageNoteId),
    );

    // 3. Removing the inline image cleans up its stale OCR match.
    await database.updateNoteFields(imageNoteId, content: _delta('sem foto'));
    await service.syncIndex();
    expect(await database.watchNotes(query: 'mercado').first, isEmpty);
  });

  test(
    'syncIndex retries transient failures with cooldown and session cap',
    () async {
      final database = AppDatabase(NativeDatabase.memory());
      addTearDown(database.close);
      final noteId = await database.createNote(
        title: 'Retry inteligente',
        content: _delta('nota'),
      );
      await database.insertAttachment(
        AttachmentsCompanion.insert(
          id: 'flaky-pdf',
          noteId: noteId,
          name: 'flaky.pdf',
          mimeType: 'application/pdf',
          size: 3,
          sha256: 'd' * 64,
          bytes: Uint8List.fromList([1, 2, 3]),
        ),
      );
      var clock = DateTime(2026, 12, 24, 9, 0);
      final extractor = _FlakyExtractor(failuresBeforeSuccess: 2);
      final service = SearchIndexService(
        database: database,
        extractor: extractor,
        now: () => clock,
      );
      await service.initialize();
      await service.processPending();
      expect((await database.getAttachmentText('flaky-pdf'))?.status, 'failed');
      expect(extractor.calls, 1);

      // First retry succeeds in re-queueing (still fails once).
      await service.syncIndex(
        retryFailed: true,
        retryCooldown: const Duration(minutes: 5),
      );
      expect(extractor.calls, 2);
      expect((await database.getAttachmentText('flaky-pdf'))?.status, 'failed');

      // Within cooldown: does not hammer the extractor.
      clock = clock.add(const Duration(minutes: 1));
      await service.syncIndex(
        retryFailed: true,
        retryCooldown: const Duration(minutes: 5),
      );
      expect(extractor.calls, 2);

      // After cooldown: retries and succeeds.
      clock = clock.add(const Duration(minutes: 6));
      await service.syncIndex(
        retryFailed: true,
        retryCooldown: const Duration(minutes: 5),
      );
      expect(extractor.calls, 3);
      expect((await database.getAttachmentText('flaky-pdf'))?.status, 'done');
      expect(
        (await database.getAttachmentText('flaky-pdf'))?.content,
        'recuperado automaticamente',
      );
    },
  );

  test('extractor version upgrade requeues empty unsupported rows while keeping done rows', () async {
    final database = AppDatabase(NativeDatabase.memory());
    addTearDown(database.close);
    final noteId = await database.createNote(
      title: 'Upgrade',
      content: _delta('nota'),
    );
    await database.insertAttachment(
      AttachmentsCompanion.insert(
        id: 'done-att',
        noteId: noteId,
        name: 'feito.pdf',
        mimeType: 'application/pdf',
        size: 3,
        sha256: 'e' * 64,
        bytes: Uint8List.fromList([1, 2, 3]),
      ),
    );
    await database.insertAttachment(
      AttachmentsCompanion.insert(
        id: 'old-unsupported',
        noteId: noteId,
        name: 'notas.txt',
        mimeType: 'text/plain',
        size: 3,
        sha256: 'f' * 64,
        bytes: Uint8List.fromList([1, 2, 3]),
      ),
    );
    await database.upsertAttachmentText(
      attachmentId: 'done-att',
      noteId: noteId,
      text: 'já indexado',
      status: 'done',
      source: 'pdf',
    );
    await database.upsertAttachmentText(
      attachmentId: 'old-unsupported',
      noteId: noteId,
      text: '',
      status: 'unsupported',
      source: 'none',
    );
    await database.setSetting(
      SearchIndexService.extractorVersionSettingKey,
      '1',
    );

    final extractor = _FakeExtractor('agora extraído');
    final service = SearchIndexService(
      database: database,
      extractor: extractor,
    );
    await service.initialize();
    await service.processPending();

    // Only the previously empty unsupported row was reprocessed.
    expect(extractor.calls, 1);
    expect(
      (await database.getAttachmentText('done-att'))?.content,
      'já indexado',
    );
    expect(
      (await database.getAttachmentText('old-unsupported'))?.content,
      'agora extraído',
    );
    expect(
      await database.getSetting(SearchIndexService.extractorVersionSettingKey),
      '${SearchIndexService.extractorVersion}',
    );
  });
}

class _FlakyExtractor implements AttachmentExtractor {
  _FlakyExtractor({required this.failuresBeforeSuccess});

  final int failuresBeforeSuccess;
  int calls = 0;

  @override
  Future<AttachmentExtraction> extract(Attachment attachment) async {
    calls++;
    if (calls <= failuresBeforeSuccess) {
      return const AttachmentExtraction(
        text: '',
        status: 'failed',
        source: 'pdf',
      );
    }
    return const AttachmentExtraction(
      text: 'recuperado automaticamente',
      status: 'done',
      source: 'pdf',
    );
  }

  @override
  Future<AttachmentExtraction> extractImage(Uint8List imageBytes) async {
    return const AttachmentExtraction(text: '', status: 'done', source: 'ocr');
  }
}
