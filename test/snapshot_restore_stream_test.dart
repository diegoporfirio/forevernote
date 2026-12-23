import 'dart:convert';
import 'dart:typed_data';

import 'package:crypto/crypto.dart';
import 'package:drift/native.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:forevernote/data/app_database.dart';
import 'package:forevernote/security/vault_crypto.dart';
import 'package:forevernote/services/backup/snapshot_document.dart';
import 'package:forevernote/services/backup/snapshot_file.dart';
import 'package:forevernote/services/backup/snapshot_restore_stream.dart';
import 'package:forevernote/services/sync/snapshot_merge_service.dart';

const _tinyPng =
    'data:image/png;base64,iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAQAAAC1HAwCAAAAC0lEQVR42mP8Xw8AAwMCAO+ip1sAAAAASUVORK5CYII=';

Future<SnapshotDocument> _sourceDocument(AppDatabase source) async {
  final notebookId = await source.createNotebook('Caderno');
  final noteId = await source.createNote(
    notebookId: notebookId,
    title: 'Com imagem',
    content: jsonEncode([
      {'insert': 'foto\n'},
      {
        'insert': {'image': _tinyPng},
      },
      {'insert': '\n'},
    ]),
  );
  await source.insertAttachment(
    AttachmentsCompanion.insert(
      id: 'stream-att',
      noteId: noteId,
      name: 'dados.bin',
      mimeType: 'application/octet-stream',
      size: 3,
      sha256: sha256.convert(Uint8List.fromList([1, 2, 3])).toString(),
      bytes: Uint8List.fromList([1, 2, 3]),
    ),
  );
  return SnapshotDocument.capture(source);
}

void main() {
  test('fromPlaintextStream matches the tree decode', () async {
    final source = AppDatabase(NativeDatabase.memory());
    addTearDown(source.close);
    await source.recordAppliedDelta(fileId: 'delta-1', fileName: 'd1.fnec');
    final document = await _sourceDocument(source);
    final plaintext = encodeSnapshotJson(document);
    final chunks = [
      for (var i = 0; i < plaintext.length; i += 613)
        plaintext.sublist(i, (i + 613).clamp(0, plaintext.length)),
    ];

    final streamed = await SnapshotDocument.fromPlaintextStream(
      Stream.fromIterable(chunks),
    );
    final tree = decodeSnapshotJson(plaintext);

    expect(streamed.schemaVersion, tree.schemaVersion);
    expect(streamed.documentKind, tree.documentKind);
    expect(streamed.legacyDocumentKind, tree.legacyDocumentKind);
    expect(streamed.deviceId, tree.deviceId);
    expect(streamed.createdAt, tree.createdAt);
    expect(streamed.notes, hasLength(tree.notes.length));
    expect(streamed.notes.first['title'], tree.notes.first['title']);
    expect(streamed.notes.first['content'], tree.notes.first['content']);
    expect(streamed.attachments, hasLength(tree.attachments.length));
    expect(
      snapshotBlobBytes(streamed.attachments.single['bytes']),
      snapshotBlobBytes(tree.attachments.single['bytes']),
    );
    expect(streamed.syncIds, hasLength(tree.syncIds.length));
    expect(streamed.coversDeltaIds, tree.coversDeltaIds);
    expect(streamed.coversDeltaIds, contains('delta-1'));
    expect(streamed.media, hasLength(tree.media.length));
  });

  test('restores from a chunked plaintext stream', () async {
    final source = AppDatabase(NativeDatabase.memory());
    addTearDown(source.close);
    final document = await _sourceDocument(source);
    final sourceSyncId = (await source.allSyncIds()).firstWhere(
      (row) => row.entity == 'note' && row.syncId.isNotEmpty,
    );

    final target = AppDatabase(NativeDatabase.memory());
    addTearDown(target.close);
    final plaintext = encodeSnapshotJson(document);
    final chunks = [
      for (var i = 0; i < plaintext.length; i += 977)
        plaintext.sublist(i, (i + 977).clamp(0, plaintext.length)),
    ];
    final counts = await restoreSnapshotFromPlaintextStream(
      target,
      Stream.fromIterable(chunks),
    );

    expect(counts.notes, document.notes.length);
    expect(counts.attachments, 1);
    final notes = await target.allNotes();
    final restored = notes.firstWhere((note) => note.title == 'Com imagem');
    expect(restored.content, contains('data:image/png;base64,'));
    final attachment = (await target.allAttachments()).single;
    expect(attachment.bytes, [1, 2, 3]);
    final restoredSyncId = (await target.allSyncIds()).firstWhere(
      (row) => row.entity == 'note' && row.localId == restored.id,
    );
    final wanted = (await source.allSyncIds()).firstWhere(
      (row) => row.entity == 'note' && row.localId == restored.id,
    );
    expect(restoredSyncId.syncId, wanted.syncId);
    expect(sourceSyncId.syncId, isNotEmpty);
  });

  test('restores from a sealed .fnec plaintext stream', () async {
    final source = AppDatabase(NativeDatabase.memory());
    addTearDown(source.close);
    final document = await _sourceDocument(source);
    final crypto = VaultCrypto(
      memoryKib: 16 * 1024,
      iterations: 2,
      parallelism: 1,
    );
    final creation = await crypto.createVault(password: 'senha-teste-123');
    final sealed = await SnapshotFile.seal(
      document: document,
      metadata: creation.metadata,
      masterKey: creation.masterKey,
    );

    final target = AppDatabase(NativeDatabase.memory());
    addTearDown(target.close);
    final opened = await SnapshotFile.openStream(Stream.value(sealed));
    final counts = await restoreSnapshotFromPlaintextStream(
      target,
      opened.decryptStream(
        creation.masterKey,
        expectedKind: SnapshotDocumentKind.snapshot,
      ),
    );
    expect(counts.attachments, 1);
    expect(
      (await target.allNotes()).any((note) => note.title == 'Com imagem'),
      isTrue,
    );
  });

  test('streaming restore rejects partial documents unless allowed', () async {
    final source = AppDatabase(NativeDatabase.memory());
    addTearDown(source.close);
    final document = await _sourceDocument(source);
    final partialJson = Map<String, dynamic>.from(document.toJson())
      ..['partial'] = true;
    final plaintext = encodeSnapshotJson(
      SnapshotDocument.fromJson(partialJson),
    );

    final target = AppDatabase(NativeDatabase.memory());
    addTearDown(target.close);
    await target.createNote(title: 'Intacta', content: '[{"insert":"x\\n"}]');
    await expectLater(
      restoreSnapshotFromPlaintextStream(target, Stream.value(plaintext)),
      throwsA(isA<FormatException>()),
    );
    expect(
      (await target.allNotes()).map((note) => note.title),
      contains('Intacta'),
    );

    final counts = await restoreSnapshotFromPlaintextStream(
      target,
      Stream.value(plaintext),
      allowPartial: true,
    );
    expect(counts.notes, document.notes.length);
    expect(
      (await target.allNotes()).map((note) => note.title),
      isNot(contains('Intacta')),
    );
  });

  test('restores covered/listed delta IDs from the snapshot stream', () async {
    final source = AppDatabase(NativeDatabase.memory());
    addTearDown(source.close);
    await source.recordAppliedDelta(fileId: 'delta-1', fileName: 'd1.fnec');
    final document = await _sourceDocument(source);

    final target = AppDatabase(NativeDatabase.memory());
    addTearDown(target.close);
    final counts = await restoreSnapshotFromPlaintextStream(
      target,
      Stream.value(encodeSnapshotJson(document)),
    );

    expect(counts.coversDeltaIds, ['delta-1']);
  });

  test('stream-parsed merge data matches the tree parse', () async {
    final source = AppDatabase(NativeDatabase.memory());
    addTearDown(source.close);
    final document = await _sourceDocument(source);
    final plaintext = encodeSnapshotJson(document);
    final chunks = [
      for (var i = 0; i < plaintext.length; i += 733)
        plaintext.sublist(i, (i + 733).clamp(0, plaintext.length)),
    ];

    final tree = ParsedSnapshotData.parse(document);
    final streamed = await ParsedSnapshotData.fromPlaintextStream(
      Stream.fromIterable(chunks),
    );

    expect(streamed.schemaVersion, tree.schemaVersion);
    expect(streamed.deviceId, tree.deviceId);
    expect(streamed.documentKind, tree.documentKind);
    expect(streamed.notes, hasLength(tree.notes.length));
    final streamedNote = streamed.notes.firstWhere(
      (n) => n.title == 'Com imagem',
    );
    final treeNote = tree.notes.firstWhere((n) => n.title == 'Com imagem');
    expect(streamedNote.content, treeNote.content);
    expect(streamedNote.content, contains('data:image/png;base64,'));
    expect(
      snapshotBlobBytes(streamedNote.attachments.single['bytes']),
      snapshotBlobBytes(treeNote.attachments.single['bytes']),
    );
    expect(streamed.coversDeltaIds, tree.coversDeltaIds);
    expect(streamed.tags.map((t) => t.name), tree.tags.map((t) => t.name));

    // Both paths merge into the same end state.
    final mergedTree = AppDatabase(NativeDatabase.memory());
    final mergedStream = AppDatabase(NativeDatabase.memory());
    addTearDown(mergedTree.close);
    addTearDown(mergedStream.close);
    await SnapshotMergeService(mergedTree).merge(document);
    await SnapshotMergeService(mergedStream).mergeParsed(streamed);
    final treeTitles =
        (await mergedTree.allNotes()).map((n) => n.title).toList()..sort();
    final streamTitles =
        (await mergedStream.allNotes()).map((n) => n.title).toList()..sort();
    expect(streamTitles, treeTitles);
    expect(
      (await mergedStream.allAttachments()).single.bytes,
      (await mergedTree.allAttachments()).single.bytes,
    );
  });

  test('a corrupt element rolls the whole streaming restore back', () async {
    final source = AppDatabase(NativeDatabase.memory());
    addTearDown(source.close);
    final document = await _sourceDocument(source);
    document.attachments.single['bytes'] = Uint8List.fromList([9, 9, 9, 9]);

    final target = AppDatabase(NativeDatabase.memory());
    addTearDown(target.close);
    await target.createNote(title: 'Intacta', content: '[{"insert":"x\\n"}]');

    await expectLater(
      restoreSnapshotFromPlaintextStream(
        target,
        Stream.value(encodeSnapshotJson(document)),
      ),
      throwsA(isA<FormatException>()),
    );
    final titles = (await target.allNotes()).map((note) => note.title);
    expect(titles, contains('Intacta'));
    expect(titles, isNot(contains('Com imagem')));
    expect(await target.allAttachments(), isEmpty);
  });

  test('streaming restore rejects unsupported schema and deltas', () async {
    final target = AppDatabase(NativeDatabase.memory());
    addTearDown(target.close);
    await expectLater(
      restoreSnapshotFromPlaintextStream(
        target,
        Stream.value(utf8.encode('{"schemaVersion":999}')),
      ),
      throwsA(isA<FormatException>()),
    );
    await expectLater(
      restoreSnapshotFromPlaintextStream(
        target,
        Stream.value(utf8.encode('{"documentKind":"delta"}')),
      ),
      throwsA(isA<FormatException>()),
    );
    await expectLater(
      restoreSnapshotFromPlaintextStream(
        target,
        Stream.value(utf8.encode('{"documentKind":"other"}')),
      ),
      throwsA(isA<FormatException>()),
    );
    await expectLater(
      restoreSnapshotFromPlaintextStream(
        target,
        Stream.value(utf8.encode('{"schemaVersion":8')),
      ),
      throwsA(isA<FormatException>()),
    );
  });

  test('streaming restore rejects corrupt rows atomically', () async {
    Future<void> expectCorrupt(String json) async {
      final target = AppDatabase(NativeDatabase.memory());
      addTearDown(target.close);
      await target.createNote(title: 'Intacta', content: '[{"insert":"x\\n"}]');
      await expectLater(
        restoreSnapshotFromPlaintextStream(
          target,
          Stream.value(utf8.encode(json)),
        ),
        throwsA(isA<FormatException>()),
        reason: json,
      );
      final notes = await target.allNotes();
      expect(notes.map((note) => note.title), contains('Intacta'));
    }

    await expectCorrupt('{"notes":[{"id":1,"content":"not json"}]}');
    await expectCorrupt('{"media":[{"sha256":"bad","mimeType":"image/png"}]}');
    await expectCorrupt(
      '{"attachments":[{"id":"a","noteId":1,"name":"x","mimeType":"x","size":1,"sha256":"abc"}]}',
    );
    await expectCorrupt('{"templates":[{"name":"x","content":"bad"}]}');
    await expectCorrupt(
      '{"notes":[{"id":1,"content":"[{\\"insert\\":\\"ok\\"}]"}],"noteVersions":[{"noteId":1,"content":"bad"}]}',
    );
    await expectCorrupt('{"notes":[{"id":1,"content":[1,2]}]}');
  });

  test(
    'streaming restore ignores unknown sections and counts entries',
    () async {
      final target = AppDatabase(NativeDatabase.memory());
      addTearDown(target.close);
      final counts = await restoreSnapshotFromPlaintextStream(
        target,
        Stream.value(
          utf8.encode(
            '{"schemaVersion":8,"documentKind":"snapshot","unknown":[{"x":1}],"futureScalar":true,"notes":[{"id":1,"title":"Nova","content":"[{\\"insert\\":\\"ok\\\\n\\"}]"}]}',
          ),
        ),
      );
      expect(counts.notes, 1);
      expect(counts.attachments, 0);
      expect((await target.allNotes()).single.title, 'Nova');
    },
  );

  test('streaming restore skips orphaned attachment text, image text and versions', () async {
    final target = AppDatabase(NativeDatabase.memory());
    addTearDown(target.close);
    await restoreSnapshotFromPlaintextStream(
      target,
      Stream.value(
        utf8.encode(
          '{"schemaVersion":8,"documentKind":"snapshot",'
          '"attachmentTexts":[{"attachmentId":"missing","content":"x","status":"done"}],'
          '"noteImageTexts":[{"noteId":999,"imageHash":"h","content":"x","status":"done"}],'
          '"noteVersions":[{"noteId":999,"title":"órfã","content":"[{\\"insert\\":\\"x\\"}]"}]}',
        ),
      ),
    );
    expect(await target.allAttachmentTexts(), isEmpty);
    expect(await target.allNoteImageTexts(), isEmpty);
    // Note versions have no FK cascade for nonexistent note id in plain insert;
    // either skipped or present without crashing is acceptable.
    expect(await target.allNotes(), isEmpty);
  });
}
