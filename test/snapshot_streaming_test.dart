import 'dart:convert';
import 'dart:typed_data';

import 'package:crypto/crypto.dart';
import 'package:drift/native.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:forevernote/core/delta_utils.dart';
import 'package:forevernote/data/app_database.dart';
import 'package:forevernote/security/vault_crypto.dart';
import 'package:forevernote/security/vault_models.dart';
import 'package:forevernote/services/backup/recovery_point_service.dart';
import 'package:forevernote/services/backup/snapshot_document.dart';
import 'package:forevernote/services/backup/snapshot_encoding.dart';
import 'package:forevernote/services/backup/snapshot_file.dart';

const _tinyPng =
    'data:image/png;base64,iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAYAAAAfFcSJAAAADUlEQVR42mP8z8BQDwAEhQGAhKmMIQAAAABJRU5ErkJggg==';

Uint8List _incompressibleBytes(int length, {int seed = 0x12345678}) {
  final bytes = Uint8List(length);
  var state = seed & 0xFFFFFFFF;
  for (var index = 0; index < length; index++) {
    state = (state * 1664525 + 1013904223) & 0xFFFFFFFF;
    bytes[index] = (state >> 16) & 0xFF;
  }
  return bytes;
}

SnapshotDocument _document({Uint8List? attachmentBytes}) {
  final bytes = attachmentBytes ?? Uint8List.fromList([1, 2, 3, 250]);
  return SnapshotDocument(
    schemaVersion: SnapshotDocument.currentSchemaVersion,
    createdAt: DateTime.utc(2026, 12, 19),
    deviceId: 'device-stream',
    appVersion: '0.22.5',
    notebooks: const [
      {'id': 1, 'name': 'Caderno "um"'},
    ],
    notes: const [
      {
        'id': 1,
        'notebookId': 1,
        'title': 'Olá ção "aspas"',
        'content': '[{"insert":"Texto com\\n e emoji 🚀\\n"}]',
      },
    ],
    tags: const [],
    noteTags: const [],
    attachments: [
      {
        'id': 'att-1',
        'noteId': 1,
        'name': 'binário.bin',
        'mimeType': 'application/octet-stream',
        'size': bytes.length,
        'sha256': 'abc',
        'bytes': bytes,
        'createdAt': '2026-12-19T00:00:00.000Z',
      },
    ],
    settings: const [],
    syncIds: const [],
    tombstones: const [],
    media: [
      {
        'sha256': 'media-hash',
        'mimeType': 'image/png',
        'size': 4,
        'bytes': Uint8List.fromList([9, 8, 7, 6]),
        'createdAt': '2026-12-19T00:00:00.000Z',
      },
    ],
  );
}

class _TrackingDatabase extends AppDatabase {
  _TrackingDatabase(super.executor);

  bool allAttachmentsCalled = false;
  bool allNotesCalled = false;
  final List<int> requestedAttachmentNoteIds = [];
  final List<String> requestedMediaHashes = [];

  @override
  Future<List<Note>> allNotes() {
    allNotesCalled = true;
    return super.allNotes();
  }

  @override
  Future<List<Attachment>> allAttachments() {
    allAttachmentsCalled = true;
    return super.allAttachments();
  }

  @override
  Future<List<Attachment>> attachmentsForNotes(Iterable<int> noteIds) {
    final values = noteIds.toSet().toList();
    requestedAttachmentNoteIds.addAll(values);
    return super.attachmentsForNotes(values);
  }

  @override
  Future<List<MediaBlob>> mediaBlobsForHashes(Iterable<String> hashes) {
    final values = hashes.toSet().toList();
    requestedMediaHashes.addAll(values);
    return super.mediaBlobsForHashes(values);
  }
}

class _RecordingSink implements Sink<List<int>> {
  final List<List<int>> chunks = [];

  @override
  void add(List<int> data) {
    chunks.add(Uint8List.fromList(data));
  }

  @override
  void close() {}

  Uint8List takeBytes() {
    final builder = BytesBuilder(copy: false);
    for (final chunk in chunks) {
      builder.add(chunk);
    }
    return builder.takeBytes();
  }
}

void main() {
  final crypto = VaultCrypto(
    memoryKib: 16 * 1024,
    iterations: 2,
    parallelism: 1,
  );

  test('streaming JSON matches the canonical snapshot bytes', () async {
    final rawBytes = Uint8List.fromList([0, 1, 2, 253, 254, 255]);
    final document = _document(attachmentBytes: rawBytes);
    final streamBuilder = BytesBuilder(copy: false);
    await for (final chunk in jsonUtf8ChunkStream(
      document.toStreamableJson(),
      bufferSize: 32,
    )) {
      streamBuilder.add(chunk);
    }
    final streamed = streamBuilder.takeBytes();
    expect(streamed, encodeSnapshotJson(document));

    final json = document.toJson();
    final attachmentRow =
        (json['attachments'] as List).single as Map<String, dynamic>;
    final mediaRow = (json['media'] as List).single as Map<String, dynamic>;
    expect(attachmentRow['bytes'], base64Encode(rawBytes));
    expect(mediaRow['bytes'], base64Encode([9, 8, 7, 6]));
    expect(
      (document.toStreamableJson()['attachments'] as List)
          .cast<Map<String, dynamic>>()
          .single['bytes'],
      same(rawBytes),
    );
    expect(
      document.mediaDataUris()['media-hash'],
      startsWith('data:image/png;base64,'),
    );
  });

  test(
    'sealToSink streams v2 frames and round-trips a large attachment',
    () async {
      final creation = await crypto.createVault(password: 'senha-stream');
      final rawBytes = _incompressibleBytes(600 * 1024 + 123);
      final document = _document(attachmentBytes: rawBytes);

      final sink = _RecordingSink();
      await SnapshotFile.sealToSink(
        document: document,
        metadata: creation.metadata,
        masterKey: creation.masterKey,
        sink: sink,
      );

      final bytes = sink.takeBytes();
      expect(bytes.sublist(0, 4), SnapshotFile.magic);
      expect(bytes[4], SnapshotFile.currentVersion);
      expect(sink.chunks.length, greaterThanOrEqualTo(4));
      expect(
        sink.chunks.every(
          (chunk) => chunk.length <= SnapshotFile.streamChunkSize + 64,
        ),
        isTrue,
      );

      final parsed = SnapshotFile.parse(bytes);
      expect(parsed.formatVersion, SnapshotFile.currentVersion);
      expect(parsed.kind, SnapshotDocumentKind.snapshot);
      final restored = await parsed.decrypt(creation.masterKey);
      final restoredAttachment = restored.attachments.single;
      expect(snapshotBlobBytes(restoredAttachment['bytes']), rawBytes);
      expect(restored.media.single['sha256'], 'media-hash');
    },
  );

  test(
    'v2 snapshots reject truncated, appended, and tampered payloads',
    () async {
      final creation = await crypto.createVault(password: 'senha-tamper');
      final document = _document(
        attachmentBytes: _incompressibleBytes(300 * 1024),
      );
      final bytes = await SnapshotFile.seal(
        document: document,
        metadata: creation.metadata,
        masterKey: creation.masterKey,
      );

      Future<void> expectRejected(Uint8List candidate) async {
        await expectLater(
          SnapshotFile.parse(candidate).decrypt(creation.masterKey),
          throwsA(anyOf(isA<VaultUnlockException>(), isA<FormatException>())),
        );
      }

      await expectRejected(
        Uint8List.fromList(bytes.sublist(0, bytes.length - 7)),
      );
      await expectRejected(Uint8List.fromList([...bytes, 0]));
      final tampered = Uint8List.fromList(bytes);
      tampered[tampered.length - 20] ^= 0xFF;
      await expectRejected(tampered);
    },
  );

  test('capture keeps raw blobs and restore/merge decode them', () async {
    final source = AppDatabase(NativeDatabase.memory());
    final target = AppDatabase(NativeDatabase.memory());
    addTearDown(source.close);
    addTearDown(target.close);

    final noteId = await source.createNote(
      title: 'Nota com mídia',
      content: jsonEncode([
        {'insert': 'veja '},
        {
          'insert': {'image': _tinyPng},
        },
        {'insert': '\n'},
      ]),
    );
    final attachmentBytes = _incompressibleBytes(4096);
    await source.insertAttachment(
      AttachmentsCompanion.insert(
        id: 'att-capture',
        noteId: noteId,
        name: 'dados.bin',
        mimeType: 'application/octet-stream',
        size: attachmentBytes.length,
        sha256: sha256.convert(attachmentBytes).toString(),
        bytes: attachmentBytes,
      ),
      touchNote: false,
    );

    final snapshot = await SnapshotDocument.capture(source);
    final attachmentRow = snapshot.attachments.singleWhere(
      (row) => row['id'] == 'att-capture',
    );
    expect(attachmentRow['bytes'], isA<Uint8List>());
    expect(attachmentRow['bytes'], attachmentBytes);
    expect(snapshot.media.single['bytes'], isA<Uint8List>());
    expect(
      jsonEncode(snapshot.toJson()),
      contains(base64Encode(attachmentBytes)),
    );

    await snapshot.restoreInto(target);
    final restoredAttachment = await target.getAttachment('att-capture');
    expect(restoredAttachment?.bytes, attachmentBytes);
    final restoredNote = (await target.allNotes()).firstWhere(
      (note) => note.title == 'Nota com mídia',
    );
    expect(restoredNote.content, contains('data:image/png;base64,'));

    final recoveryPoint = await RecoveryPointService(source)
        .capture('Antes de teste');
    final decoded = await RecoveryPointService(source).decode(recoveryPoint);
    expect(
      (decoded.attachments.singleWhere(
            (row) => row['id'] == 'att-capture',
          )['bytes']
          as String),
      base64Encode(attachmentBytes),
    );
  });

  test(
    'openStream parses headers split across chunks and decrypts payloads',
    () async {
      final creation = await crypto.createVault(password: 'senha-stream-open');
      final rawBytes = _incompressibleBytes(300 * 1024);
      final document = _document(attachmentBytes: rawBytes);
      final bytes = await SnapshotFile.seal(
        document: document,
        metadata: creation.metadata,
        masterKey: creation.masterKey,
      );

      Stream<List<int>> split(int chunkSize) async* {
        for (var offset = 0; offset < bytes.length; offset += chunkSize) {
          final end = offset + chunkSize < bytes.length
              ? offset + chunkSize
              : bytes.length;
          yield Uint8List.sublistView(bytes, offset, end);
        }
      }

      final opened = await SnapshotFile.openStream(split(7));
      expect(opened.file.metadata.vaultId, creation.metadata.vaultId);
      expect(opened.file.kind, SnapshotDocumentKind.snapshot);
      expect(opened.file.formatVersion, SnapshotFile.currentVersion);
      final restored = await opened.decrypt(
        creation.masterKey,
        expectedKind: SnapshotDocumentKind.snapshot,
      );
      expect(snapshotBlobBytes(restored.attachments.single['bytes']), rawBytes);

      await expectLater(
        SnapshotFile.openStream(
          Stream<List<int>>.value(Uint8List.fromList([1, 2, 3])),
        ),
        throwsFormatException,
      );
      final truncated = await SnapshotFile.openStream(
        Stream<List<int>>.value(
          Uint8List.fromList(bytes.sublist(0, bytes.length - 20)),
        ),
      );
      await expectLater(
        truncated.decrypt(
          creation.masterKey,
          expectedKind: SnapshotDocumentKind.snapshot,
        ),
        throwsA(anyOf(isA<VaultUnlockException>(), isA<FormatException>())),
      );
    },
  );

  test(
    'recovery points stream large payloads and restore attachments',
    () async {
      final database = AppDatabase(NativeDatabase.memory());
      addTearDown(database.close);
      final noteId = await database.createNote(
        title: 'Anexo grande',
        content: '[{"insert":"texto\\n"}]',
      );
      final bytes = _incompressibleBytes(300 * 1024);
      await database.insertAttachment(
        AttachmentsCompanion.insert(
          id: 'att-large',
          noteId: noteId,
          name: 'grande.bin',
          mimeType: 'application/octet-stream',
          size: bytes.length,
          sha256: 'hash-large',
          bytes: bytes,
        ),
        touchNote: false,
      );
      final service = RecoveryPointService(database);
      final point = await service.capture('Ponto grande');
      expect(point.data.length, lessThan(bytes.length + 8192));
      final decoded = await service.decode(point);
      final row = decoded.attachments.singleWhere(
        (item) => item['id'] == 'att-large',
      );
      expect(snapshotBlobBytes(row['bytes']), bytes);
    },
  );

  test('captureDelta loads blobs and media only for changed notes', () async {
    final database = _TrackingDatabase(NativeDatabase.memory());
    addTearDown(database.close);
    final now = DateTime.now();
    final since = now.add(const Duration(hours: 1));
    const oldImage = 'data:image/png;base64,AQID';
    const newImage = 'data:image/png;base64,BAUG';

    final oldNoteId = await database.createNote(
      title: 'Antiga',
      content: jsonEncode([
        {
          'insert': {'image': oldImage},
        },
        {'insert': '\n'},
      ]),
      createdAt: now.subtract(const Duration(days: 1)),
      updatedAt: now.subtract(const Duration(days: 1)),
    );
    await database.insertAttachment(
      AttachmentsCompanion.insert(
        id: 'att-old',
        noteId: oldNoteId,
        name: 'antigo.bin',
        mimeType: 'application/octet-stream',
        size: 3,
        sha256: 'old',
        bytes: Uint8List.fromList([1, 2, 3]),
      ),
      touchNote: false,
    );
    final newNoteId = await database.createNote(
      title: 'Recente',
      content: jsonEncode([
        {
          'insert': {'image': newImage},
        },
        {'insert': '\n'},
      ]),
      createdAt: since.add(const Duration(minutes: 1)),
      updatedAt: since.add(const Duration(minutes: 1)),
    );
    await database.insertAttachment(
      AttachmentsCompanion.insert(
        id: 'att-new',
        noteId: newNoteId,
        name: 'novo.bin',
        mimeType: 'application/octet-stream',
        size: 3,
        sha256: 'new',
        bytes: Uint8List.fromList([4, 5, 6]),
      ),
      touchNote: false,
    );

    final delta = await SnapshotDocument.captureDelta(database, since: since);

    expect(delta, isNotNull);
    expect(database.allAttachmentsCalled, isFalse);
    expect(
      database.allNotesCalled,
      isFalse,
      reason: 'delta capture must not load full content of unchanged notes',
    );
    expect(database.requestedAttachmentNoteIds, contains(newNoteId));
    expect(database.requestedAttachmentNoteIds, isNot(contains(oldNoteId)));
    expect(delta!.notes.map((row) => row['title']), contains('Recente'));
    expect(delta.notes.map((row) => row['title']), isNot(contains('Antiga')));
    expect(delta.attachments.map((row) => row['id']), ['att-new']);
    expect(delta.media, hasLength(1));
    expect(delta.media.single['sha256'], inlineImageHash(newImage));
    expect(database.requestedMediaHashes, contains(inlineImageHash(newImage)));
    expect(
      database.requestedMediaHashes,
      isNot(contains(inlineImageHash(oldImage))),
    );
  });

  test('reports JSON byte progress while sealing a snapshot stream', () async {
    final crypto = VaultCrypto(
      memoryKib: 16 * 1024,
      iterations: 2,
      parallelism: 1,
    );
    final creation = await crypto.createVault(password: 'senha-progresso-json');
    final document = SnapshotDocument(
      schemaVersion: SnapshotDocument.currentSchemaVersion,
      createdAt: DateTime.utc(2026, 12, 19),
      deviceId: 'device-progress',
      appVersion: '0.22.41',
      notebooks: const [],
      notes: [
        {
          'id': 1,
          'title': 'Grande',
          'content': '[{"insert":"${'x' * 200000}\n"}]',
        },
      ],
      tags: const [],
      noteTags: const [],
      attachments: const [],
      settings: const [],
      syncIds: const [],
      tombstones: const [],
    );
    final total = await SnapshotFile.plaintextJsonByteLength(document);
    expect(total, greaterThan(200000));
    final processed = <int>[];
    final sealed = <int>[];
    await for (final chunk in SnapshotFile.sealStream(
      document: document,
      metadata: creation.metadata,
      masterKey: creation.masterKey,
      totalJsonBytes: total,
      onJsonProgress: (bytes, reportedTotal) {
        expect(reportedTotal, total);
        processed.add(bytes);
      },
    )) {
      sealed.addAll(chunk);
    }
    expect(processed.length, greaterThan(1));
    expect(processed.last, total);
    for (var index = 1; index < processed.length; index++) {
      expect(processed[index], greaterThan(processed[index - 1]));
    }
    expect(
      SnapshotFile.parse(Uint8List.fromList(sealed)).kind,
      SnapshotDocumentKind.snapshot,
    );
  });

  test('chunks long JSON strings without changing the encoded bytes', () async {
    final text = '${'a' * 5000}"\\\n🚀ç${'b' * 5000}fim';
    final value = {
      'text': text,
      'nested': ['ok', 42, true, null],
    };
    final chunks = await jsonUtf8ChunkStream(value, bufferSize: 512).toList();
    expect(chunks.length, greaterThan(2));
    expect(
      utf8.decode(chunks.expand((chunk) => chunk).toList()),
      jsonEncode(value),
    );
  });
}
