import 'dart:convert';

import 'package:drift/native.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:forevernote/core/delta_utils.dart';
import 'package:forevernote/data/app_database.dart';
import 'package:forevernote/services/backup/snapshot_document.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  test('normalizes non-canonical inline image data URIs', () async {
    final database = AppDatabase(NativeDatabase.memory());
    addTearDown(database.close);
    const rawUri = 'data:image/png;base64,iVBORw0KGgo=\n';
    final bytes = decodeDataUriBytes(rawUri)!;
    final canonicalHash = mediaDataUriHash('image/png', bytes);
    expect(inlineImageHash(rawUri), canonicalHash);

    final content = jsonEncode([
      {'insert': 'imagem '},
      {
        'insert': {'image': rawUri},
      },
      {'insert': '\n'},
    ]);
    final noteId = await database.createNote(
      title: 'Com imagem',
      content: content,
    );
    final stored = await database.storeMediaDataUri(rawUri);
    expect(stored, canonicalHash);

    final dehydrated = await database.dehydrateContentMedia(content);
    expect(dehydrated, contains(mediaReference(canonicalHash)));
    expect(dehydrated, isNot(contains('data:image')));

    final snapshot = await SnapshotDocument.capture(database);
    expect(() => snapshot.validateRestorableRows(), returnsNormally);
    final mediaRow = snapshot.media.single;
    expect(mediaRow['sha256'], canonicalHash);

    await database.restoreNoteVersion(
      NoteVersion(
        id: 1,
        noteId: noteId,
        title: 'Com imagem',
        content: dehydrated,
        plainText: '',
        contentCached: true,
        isCheckpoint: false,
        createdAt: DateTime.now(),
      ),
    );
    final hydrated = (await database.getNote(noteId))!.content;
    expect(hydrated, contains('data:image/png;base64,iVBORw0KGgo='));
  });
}
