import 'dart:convert';
import 'dart:typed_data';

import 'package:crypto/crypto.dart';
import 'package:drift/drift.dart' show Value;
import 'package:drift/native.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:forevernote/core/delta_utils.dart';
import 'package:forevernote/data/app_database.dart';
import 'package:forevernote/services/backup/snapshot_document.dart';
import 'package:forevernote/services/backup/snapshot_restore_stream.dart';

void main() {
  test('fetches attachments, media and note versions on demand and caches them', () async {
    const tinyPng =
        'data:image/png;base64,iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAYAAAAfFcSJAAAADUlEQVR42mP8z8BQDwAEhQGAhKmMIQAAAABJRU5ErkJggg==';
    final database = AppDatabase(NativeDatabase.memory());
    addTearDown(database.close);
    final noteId = await database.createNote(
      title: 'Lazy',
      content: jsonEncode([
        {'insert': 'foto\n'},
        {
          'insert': {
            'image': mediaReference(
              mediaDataUriHash('image/png', decodeDataUriBytes(tinyPng)!),
            ),
          },
        },
        {'insert': '\n'},
      ]),
    );
    final attachmentBytes = Uint8List.fromList([1, 2, 3, 4, 5]);
    final attachmentSha = sha256.convert(attachmentBytes).toString();
    await database
        .into(database.attachments)
        .insert(
          AttachmentsCompanion.insert(
            id: 'att-lazy',
            noteId: noteId,
            name: 'lazy.bin',
            mimeType: 'application/octet-stream',
            size: attachmentBytes.length,
            sha256: attachmentSha,
            bytes: Uint8List(0),
            cached: const Value(false),
          ),
        );
    await database.recordSyncedBlob(attachmentSha, attachmentBytes.length);

    final mediaSha = mediaDataUriHash(
      'image/png',
      decodeDataUriBytes(tinyPng)!,
    );
    final mediaPayload = Uint8List.fromList(utf8.encode(tinyPng));
    await database.storeMediaBlobReference(
      sha256: mediaSha,
      mimeType: 'image/png',
      size: decodeDataUriBytes(tinyPng)!.length,
      cached: false,
    );
    await database.recordSyncedBlob(mediaSha, mediaPayload.length);

    final versionContent = jsonEncode([
      {'insert': 'versão antiga\n'},
    ]);
    final versionBytes = Uint8List.fromList(utf8.encode(versionContent));
    final versionSha = sha256.convert(versionBytes).toString();
    await database
        .into(database.noteVersions)
        .insert(
          NoteVersionsCompanion.insert(
            noteId: noteId,
            title: 'Lazy',
            content: '',
            plainText: 'versão antiga',
            contentSha256: Value(versionSha),
            contentCached: const Value(false),
          ),
        );
    await database.recordSyncedBlob(versionSha, versionBytes.length);

    final calls = <String, int>{};
    database.remoteBlobLoader = (sha) async {
      calls[sha] = (calls[sha] ?? 0) + 1;
      if (sha == attachmentSha) {
        return attachmentBytes;
      }
      if (sha == mediaSha) {
        return mediaPayload;
      }
      if (sha == versionSha) {
        return versionBytes;
      }
      return null;
    };

    final lazyAttachment = await database.getAttachment(
      'att-lazy',
      allowRemoteFetch: false,
    );
    expect(lazyAttachment?.cached, isFalse);
    expect(lazyAttachment?.bytes, isEmpty);
    expect(calls, isEmpty);

    final attachment = await database.getAttachment('att-lazy');
    expect(attachment?.cached, isTrue);
    expect(attachment?.bytes, attachmentBytes);
    expect(await database.getAttachment('att-lazy'), isNotNull);
    expect(calls[attachmentSha], 1);

    final note = await database.getNote(noteId);
    final hydrated = await database.hydrateContentMedia(note!.content);
    expect(hydrated, contains(tinyPng));
    expect(await database.getMediaDataUri(mediaSha), tinyPng);
    expect(calls[mediaSha], 1);

    final version = await database.getNoteVersion(1);
    expect(version?.contentCached, isTrue);
    expect(version?.content, versionContent);
    expect(calls[versionSha], 1);
  });

  test(
    'rejects a loader response whose hash does not match the requested blob',
    () async {
      final database = AppDatabase(NativeDatabase.memory());
      addTearDown(database.close);
      final noteId = await database.createNote(
        title: 'Hash errado',
        content: '[{"insert":"x\\n"}]',
      );
      final expectedSha = sha256.convert([1, 2, 3]).toString();
      await database
          .into(database.attachments)
          .insert(
            AttachmentsCompanion.insert(
              id: 'att-wrong',
              noteId: noteId,
              name: 'x.bin',
              mimeType: 'application/octet-stream',
              size: 3,
              sha256: expectedSha,
              bytes: Uint8List(0),
              cached: const Value(false),
            ),
          );
      await database.recordSyncedBlob(expectedSha, 3);
      database.remoteBlobLoader = (_) async => Uint8List.fromList([9, 9, 9]);
      final attachment = await database.getAttachment('att-wrong');
      expect(attachment?.cached, isFalse);
      expect(attachment?.bytes, isEmpty);
    },
  );

  test(
    'cache eviction clears only synced LRU blobs and keeps local-only data',
    () async {
      final database = AppDatabase(NativeDatabase.memory());
      addTearDown(database.close);
      final noteId = await database.createNote(
        title: 'Cache',
        content: '[{"insert":"cache\\n"}]',
      );
      final bigA = Uint8List.fromList(List.filled(700 * 1024, 1));
      final bigB = Uint8List.fromList(List.filled(700 * 1024, 2));
      final localOnly = Uint8List.fromList(List.filled(700 * 1024, 3));
      final shaA = sha256.convert(bigA).toString();
      final shaB = sha256.convert(bigB).toString();
      final localSha = sha256.convert(localOnly).toString();

      await database
          .into(database.attachments)
          .insert(
            AttachmentsCompanion.insert(
              id: 'att-a',
              noteId: noteId,
              name: 'a.bin',
              mimeType: 'application/octet-stream',
              size: bigA.length,
              sha256: shaA,
              bytes: Uint8List(0),
              cached: const Value(false),
            ),
          );
      await database
          .into(database.attachments)
          .insert(
            AttachmentsCompanion.insert(
              id: 'att-b',
              noteId: noteId,
              name: 'b.bin',
              mimeType: 'application/octet-stream',
              size: bigB.length,
              sha256: shaB,
              bytes: Uint8List(0),
              cached: const Value(false),
            ),
          );
      await database
          .into(database.attachments)
          .insert(
            AttachmentsCompanion.insert(
              id: 'att-local',
              noteId: noteId,
              name: 'local.bin',
              mimeType: 'application/octet-stream',
              size: localOnly.length,
              sha256: localSha,
              bytes: localOnly,
            ),
          );
      await database.recordSyncedBlob(shaA, bigA.length);
      await database.recordSyncedBlob(shaB, bigB.length);

      database.remoteBlobLoader = (sha) async {
        if (sha == shaA) return bigA;
        if (sha == shaB) return bigB;
        return null;
      };
      await database.cacheAttachmentBytes('att-a', bigA);
      await Future<void>.delayed(const Duration(milliseconds: 5));
      await database.cacheAttachmentBytes('att-b', bigB);

      final freed = await database.enforceBlobCacheLimit(limitMb: 1);
      expect(freed, greaterThanOrEqualTo(bigA.length));
      final a = await database.getAttachment('att-a', allowRemoteFetch: false);
      final b = await database.getAttachment('att-b', allowRemoteFetch: false);
      final local = await database.getAttachment(
        'att-local',
        allowRemoteFetch: false,
      );
      expect(a?.cached, isFalse);
      expect(a?.bytes, isEmpty);
      expect(b?.cached, isTrue);
      expect(b?.bytes, bigB);
      expect(local?.cached, isTrue);
      expect(local?.bytes, localOnly);
    },
  );

  test('external snapshot restores placeholders, synced search text and lazy versions', () async {
    const tinyPng =
        'data:image/png;base64,iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAYAAAAfFcSJAAAADUlEQVR42mP8z8BQDwAEhQGAhKmMIQAAAABJRU5ErkJggg==';
    final source = AppDatabase(NativeDatabase.memory());
    final target = AppDatabase(NativeDatabase.memory());
    addTearDown(source.close);
    addTearDown(target.close);
    final noteId = await source.createNote(
      title: 'Nota externa',
      content: jsonEncode([
        {'insert': 'foto\n'},
        {
          'insert': {'image': tinyPng},
        },
        {'insert': '\n'},
      ]),
    );
    final attachmentBytes = Uint8List.fromList([7, 8, 9]);
    final attachmentSha = sha256.convert(attachmentBytes).toString();
    await source.insertAttachment(
      AttachmentsCompanion.insert(
        id: 'att-ext',
        noteId: noteId,
        name: 'ext.bin',
        mimeType: 'application/octet-stream',
        size: attachmentBytes.length,
        sha256: attachmentSha,
        bytes: attachmentBytes,
      ),
    );
    await source.mergeAttachmentText(
      attachmentId: 'att-ext',
      noteId: noteId,
      content: 'texto indexado remoto',
      status: 'done',
      source: 'text',
    );
    final versionContent = jsonEncode([
      {'insert': 'versão remota\n'},
    ]);
    final versionBytes = Uint8List.fromList(utf8.encode(versionContent));
    final versionSha = sha256.convert(versionBytes).toString();
    await source
        .into(source.noteVersions)
        .insert(
          NoteVersionsCompanion.insert(
            noteId: noteId,
            title: 'Nota externa',
            content: versionContent,
            plainText: 'versão remota',
            contentSha256: Value(versionSha),
          ),
        );

    final document = await SnapshotDocument.capture(
      source,
      externalBlobs: true,
    );
    expect(document.externalBlobs, isTrue);
    expect(document.attachments.single.containsKey('bytes'), isFalse);
    expect(document.media.single.containsKey('bytes'), isFalse);
    expect(document.noteVersions.single.containsKey('content'), isFalse);
    expect(document.noteVersions.single['contentSha256'], versionSha);

    final mediaSha = document.media.single['sha256'] as String;
    final mediaPayload = Uint8List.fromList(utf8.encode(tinyPng));
    Future<Uint8List?> loader(String sha) async {
      if (sha == attachmentSha) return attachmentBytes;
      if (sha == mediaSha) return mediaPayload;
      if (sha == versionSha) return versionBytes;
      return null;
    }

    // In-memory restore path.
    target.remoteBlobLoader = loader;
    await document.restoreInto(target);
    final attachment = await target.getAttachment(
      'att-ext',
      allowRemoteFetch: false,
    );
    expect(attachment?.cached, isFalse);
    expect(attachment?.bytes, isEmpty);
    expect(
      (await target.getAttachmentText('att-ext'))?.content,
      'texto indexado remoto',
    );
    final restoredNote = (await target.getNote(noteId))!;
    expect(restoredNote.content, contains(mediaReferencePrefix));
    expect(await target.getMediaDataUri(mediaSha), isNull);
    final version = await target.getNoteVersion(1, allowRemoteFetch: false);
    expect(version?.contentCached, isFalse);
    expect(version?.plainText, 'versão remota');

    final fetchedAttachment = await target.getAttachment('att-ext');
    expect(fetchedAttachment?.bytes, attachmentBytes);
    final hydrated = await target.hydrateContentMedia(restoredNote.content);
    expect(hydrated, contains(tinyPng));
    final fetchedVersion = await target.getNoteVersion(1);
    expect(fetchedVersion?.content, versionContent);

    // Streaming restore path produces the same lazy state.
    final streamed = AppDatabase(NativeDatabase.memory());
    addTearDown(streamed.close);
    streamed.remoteBlobLoader = loader;
    await restoreSnapshotFromPlaintextStream(
      streamed,
      Stream<List<int>>.value(encodeSnapshotJson(document)),
    );
    final streamedAttachment = await streamed.getAttachment(
      'att-ext',
      allowRemoteFetch: false,
    );
    expect(streamedAttachment?.cached, isFalse);
    expect(streamedAttachment?.bytes, isEmpty);
    expect(
      (await streamed.getAttachmentText('att-ext'))?.content,
      'texto indexado remoto',
    );
    final streamedNote = (await streamed.getNote(noteId))!;
    expect(streamedNote.content, contains(mediaReferencePrefix));
    final streamedVersion = await streamed.getNoteVersion(
      1,
      allowRemoteFetch: false,
    );
    expect(streamedVersion?.contentCached, isFalse);
  });

  test(
    'ensureAllBlobsCached reports offline failures and fetches when online',
    () async {
      final database = AppDatabase(NativeDatabase.memory());
      addTearDown(database.close);
      final noteId = await database.createNote(
        title: 'Offline',
        content: '[{"insert":"x\\n"}]',
      );
      final bytes = Uint8List.fromList([4, 5, 6]);
      final sha = sha256.convert(bytes).toString();
      await database
          .into(database.attachments)
          .insert(
            AttachmentsCompanion.insert(
              id: 'att-offline',
              noteId: noteId,
              name: 'offline.bin',
              mimeType: 'application/octet-stream',
              size: bytes.length,
              sha256: sha,
              bytes: Uint8List(0),
              cached: const Value(false),
            ),
          );
      expect(await database.ensureAllBlobsCached(), 1);
      database.remoteBlobLoader = (requested) async =>
          requested == sha ? bytes : null;
      expect(await database.ensureAllBlobsCached(), 0);
      final cached = await database.getAttachment(
        'att-offline',
        allowRemoteFetch: false,
      );
      expect(cached?.cached, isTrue);
      expect(cached?.bytes, bytes);
    },
  );

  test('blob metadata/reference helpers preserve cached data and read local bytes', () async {
    final database = AppDatabase(NativeDatabase.memory());
    addTearDown(database.close);
    final noteId = await database.createNote(
      title: 'Meta',
      content: '[{"insert":"x\\n"}]',
    );
    final raw = Uint8List.fromList([1, 2, 3]);
    final rawSha = sha256.convert(raw).toString();
    await database.insertAttachment(
      AttachmentsCompanion.insert(
        id: 'att-a',
        noteId: noteId,
        name: 'a.bin',
        mimeType: 'application/octet-stream',
        size: raw.length,
        sha256: rawSha,
        bytes: raw,
      ),
    );
    expect(await database.localBlobBytes(rawSha), raw);
    expect(await database.attachmentsMetadataForNotes([noteId]), hasLength(1));
    expect(await database.attachmentsMetadataForNotes(const []), isEmpty);

    const uri =
        'data:image/png;base64,iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAYAAAAfFcSJAAAADUlEQVR42mP8z8BQDwAEhQGAhKmMIQAAAABJRU5ErkJggg==';
    final imageBytes = decodeDataUriBytes(uri)!;
    final mediaSha = mediaDataUriHash('image/png', imageBytes);
    await database.storeMediaBlobReference(
      sha256: mediaSha,
      mimeType: 'image/png',
      size: imageBytes.length,
      cached: false,
    );
    await database.recordSyncedBlob(mediaSha, mediaSha.length);
    final payload = await database.localBlobBytes(mediaSha);
    expect(payload, isNull); // not cached yet
    await database.cacheMediaBlobBytes(mediaSha, imageBytes);
    expect(await database.localBlobBytes(mediaSha), utf8.encode(uri));
    expect(await database.getMediaDataUri(mediaSha), uri);
    final metadata = await database.mediaBlobsMetadataForHashes([mediaSha]);
    expect(metadata.single.sha256, mediaSha);
    expect(metadata.single.bytes, isEmpty);
    expect(await database.mediaBlobsMetadataForHashes(const []), isEmpty);

    // A cached media reference is never downgraded by a lazy placeholder.
    await database.storeMediaBlobReference(
      sha256: mediaSha,
      mimeType: 'image/png',
      size: imageBytes.length,
      cached: false,
    );
    expect(await database.getMediaDataUri(mediaSha), uri);

    final versionContent = '[{"insert":"antiga\\n"}]';
    final versionSha = sha256.convert(utf8.encode(versionContent)).toString();
    await database
        .into(database.noteVersions)
        .insert(
          NoteVersionsCompanion.insert(
            noteId: noteId,
            title: 'Meta',
            content: '',
            plainText: 'antiga',
            contentSha256: Value(versionSha),
            contentCached: const Value(false),
          ),
        );
    await database.upsertNoteImageTextRow(
      noteId: noteId,
      imageHash: 'old-hash',
      content: 'texto ocr',
      status: 'done',
    );
    await database.deleteObsoleteNoteImageTexts(noteId, const {'new-hash'});
    expect(
      await (database.select(
        database.noteImageTexts,
      )..where((row) => row.noteId.equals(noteId))).get(),
      isEmpty,
    );
  });

  test('search text change detectors and image FTS refresh work', () async {
    final database = AppDatabase(NativeDatabase.memory());
    addTearDown(database.close);
    final noteId = await database.createNote(
      title: 'FTS',
      content: '[{"insert":"x\\n"}]',
    );
    expect(await database.attachmentTextsChangedSince(null), isFalse);
    expect(await database.noteImageTextsChangedSince(null), isFalse);
    final past = DateTime.now().subtract(const Duration(hours: 1));
    // Create a valid attachment text row.
    await database.insertAttachment(
      AttachmentsCompanion.insert(
        id: 'att-text-check',
        noteId: noteId,
        name: 't.txt',
        mimeType: 'text/plain',
        size: 1,
        sha256: 'hash',
        bytes: Uint8List.fromList([1]),
      ),
    );
    await database.mergeAttachmentText(
      attachmentId: 'att-text-check',
      noteId: noteId,
      content: 'conteúdo',
      status: 'done',
      source: 'text',
      updatedAt: DateTime.now(),
    );
    expect(await database.attachmentTextsChangedSince(past), isTrue);
    expect(
      await database.attachmentTextsChangedSince(
        DateTime.now().add(const Duration(minutes: 1)),
      ),
      isFalse,
    );

    await database.upsertNoteImageTextRow(
      noteId: noteId,
      imageHash: 'img',
      content: 'termo ocr',
      status: 'done',
      updatedAt: DateTime.now(),
    );
    expect(await database.noteImageTextsChangedSince(past), isTrue);
    expect(
      await database.noteImageTextsChangedSince(
        DateTime.now().add(const Duration(minutes: 1)),
      ),
      isFalse,
    );
  });

  test('all-blob cache fetch handles media and note versions', () async {
    final database = AppDatabase(NativeDatabase.memory());
    addTearDown(database.close);
    final noteId = await database.createNote(
      title: 'Tudo',
      content: '[{"insert":"x\\n"}]',
    );
    const uri =
        'data:image/png;base64,iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAYAAAAfFcSJAAAADUlEQVR42mP8z8BQDwAEhQGAhKmMIQAAAABJRU5ErkJggg==';
    final rawImage = decodeDataUriBytes(uri)!;
    final mediaSha = mediaDataUriHash('image/png', rawImage);
    await database.storeMediaBlobReference(
      sha256: mediaSha,
      mimeType: 'image/png',
      size: rawImage.length,
      cached: false,
    );
    await database.recordSyncedBlob(mediaSha, mediaSha.length);
    final versionContent = '[{"insert":"versão\\n"}]';
    final versionSha = sha256.convert(utf8.encode(versionContent)).toString();
    await database
        .into(database.noteVersions)
        .insert(
          NoteVersionsCompanion.insert(
            noteId: noteId,
            title: 'Tudo',
            content: '',
            plainText: 'versão',
            contentSha256: Value(versionSha),
            contentCached: const Value(false),
          ),
        );
    await database.recordSyncedBlob(versionSha, 10);
    expect(await database.ensureAllBlobsCached(), 2);
    database.remoteBlobLoader = (sha) async {
      if (sha == mediaSha) {
        return Uint8List.fromList(utf8.encode(uri));
      }
      if (sha == versionSha) {
        return Uint8List.fromList(utf8.encode(versionContent));
      }
      return null;
    };
    expect(await database.ensureAllBlobsCached(), 0);
    expect(await database.getMediaDataUri(mediaSha), uri);
    final version = await database.getNoteVersion(1);
    expect(version?.content, versionContent);
    expect(await database.enforceBlobCacheLimit(limitMb: 0), 0);
  });
}
