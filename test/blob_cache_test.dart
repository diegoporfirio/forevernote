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
}
