import 'dart:convert';
import 'dart:typed_data';

import 'package:archive/archive.dart';
import 'package:drift/native.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:forevernote/data/app_database.dart';
import 'package:forevernote/security/vault_controller.dart';
import 'package:forevernote/security/vault_crypto.dart';
import 'package:forevernote/services/backup/selective_export_service.dart';
import 'package:forevernote/services/backup/snapshot_document.dart';
import 'package:forevernote/services/backup/snapshot_file.dart';

const _tinyPng =
    'data:image/png;base64,iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAYAAAAfFcSJAAAADUlEQVR42mP8z8BQDwAEhQGAhKmMIQAAAABJRU5ErkJggg==';

void main() {
  test('selective snapshot contains only the selected note subtree', () async {
    final database = AppDatabase(NativeDatabase.memory());
    final target = AppDatabase(NativeDatabase.memory());
    addTearDown(database.close);
    addTearDown(target.close);
    final notebookA = await database.createNotebook('Livro A');
    final notebookB = await database.createNotebook('Livro B');
    final tag = await database.ensureTag('Importante');
    final noteA = await database.createNote(
      notebookId: notebookA,
      title: 'Alvo',
      content: jsonEncode([
        {'insert': 'Corpo alvo\n'},
        {
          'insert': {'image': _tinyPng},
        },
        {'insert': '\n'},
      ]),
    );
    await database.setNoteTags(noteA, [tag.id]);
    final noteB = await database.createNote(
      notebookId: notebookB,
      title: 'Fora',
      content: '[{"insert":"Corpo fora\\n"}]',
    );
    await database.insertAttachment(
      AttachmentsCompanion.insert(
        id: 'att-a',
        noteId: noteA,
        name: 'alvo.txt',
        mimeType: 'text/plain',
        size: 4,
        sha256:
            'e12e115acf4552b2568b55e93cbd39394c4ef81c82447fafc997882a02d23677',
        bytes: Uint8List.fromList([65, 66, 67, 68]),
      ),
      touchNote: false,
    );
    await database.insertAttachment(
      AttachmentsCompanion.insert(
        id: 'att-b',
        noteId: noteB,
        name: 'fora.txt',
        mimeType: 'text/plain',
        size: 3,
        sha256: 'bb',
        bytes: Uint8List.fromList([88, 89, 90]),
      ),
      touchNote: false,
    );
    await database.createReminder(
      noteId: noteA,
      remindAt: DateTime.utc(2027, 1, 1),
      message: 'Revisar',
    );
    await database.updateNoteFields(
      noteA,
      title: 'Alvo atualizado',
      content: jsonEncode([
        {'insert': 'Corpo alvo\n'},
        {
          'insert': {'image': _tinyPng},
        },
        {'insert': '\n'},
      ]),
    );
    await database.createNoteCheckpoint(noteId: noteA, label: 'Marco');

    final service = SelectiveExportService(database);
    final snapshot = await service.buildSnapshot([noteA]);
    expect(snapshot.notes.map((row) => row['title']), ['Alvo atualizado']);
    expect(snapshot.attachments.map((row) => row['id']), ['att-a']);
    expect(snapshot.notebooks.map((row) => row['name']), ['Livro A']);
    expect(snapshot.tags.map((row) => row['name']), ['Importante']);
    expect(snapshot.reminders, hasLength(1));
    expect(snapshot.noteVersions, isNotEmpty);
    expect(snapshot.media, hasLength(1));
    expect(snapshot.notes.single['content'], isNot(contains('data:image')));

    final crypto = VaultCrypto(
      memoryKib: 16 * 1024,
      iterations: 2,
      parallelism: 1,
    );
    final creation = await crypto.createVault(password: 'senha-export');
    final session = VaultSession(
      metadata: creation.metadata,
      masterKey: creation.masterKey,
    );
    final bytes = await service.exportFnec(session: session, noteIds: [noteA]);
    final parsed = SnapshotFile.parse(bytes);
    final document = await parsed.decrypt(
      creation.masterKey,
      expectedKind: SnapshotDocumentKind.snapshot,
    );
    expect(document.notes.single['title'], 'Alvo atualizado');
    // Selective exports are flagged partial (header + document) and refuse
    // a full restore unless explicitly allowed.
    expect(parsed.partial, isTrue);
    expect(document.partial, isTrue);
    await expectLater(
      document.restoreInto(target),
      throwsA(isA<FormatException>()),
    );
    await document.restoreInto(target, allowPartial: true);
    expect((await target.allNotes()).map((note) => note.title), [
      'Alvo atualizado',
    ]);
    expect((await target.allAttachments()).single.id, 'att-a');
    final restoredTag = (await target.allTags()).single;
    expect(
      restoredTag.updatedAt.isAtSameMomentAs(tag.updatedAt),
      isTrue,
      reason: 'selective restore preserves tag updatedAt (LWW metadata)',
    );

    await expectLater(service.buildSnapshot(const []), throwsArgumentError);
  });

  test(
    'portable ZIP contains Markdown, HTML, attachments and manifest',
    () async {
      final database = AppDatabase(NativeDatabase.memory());
      addTearDown(database.close);
      final noteA = await database.createNote(
        title: 'Nota portátil',
        content: jsonEncode([
          {'insert': 'Conteúdo portátil\n'},
          {'insert': 'Segunda linha\n'},
        ]),
      );
      await database.createNote(
        title: 'Não exportar',
        content: '[{"insert":"Segredo fora\\n"}]',
      );
      await database.insertAttachment(
        AttachmentsCompanion.insert(
          id: 'att-1',
          noteId: noteA,
          name: 'arquivo bom.txt',
          mimeType: 'text/plain',
          size: 5,
          sha256: 'cc',
          bytes: Uint8List.fromList(utf8.encode('hello')),
        ),
        touchNote: false,
      );

      final bytes = await SelectiveExportService(database)
          .exportZip(noteIds: [noteA]);
      final archive = ZipDecoder().decodeBytes(bytes);
      final names = archive.files.map((file) => file.name).toList();
      expect(names, contains('manifest.json'));
      expect(names.where((name) => name.endsWith('.md')).length, 1);
      expect(names.where((name) => name.endsWith('.html')).length, 1);
      expect(names, contains('attachments/$noteA/att-1_arquivo bom.txt'));

      final markdown = archive.files.firstWhere(
        (file) => file.name.endsWith('.md'),
      );
      expect(utf8.decode(markdown.content), contains('Conteúdo portátil'));
      expect(utf8.decode(markdown.content), isNot(contains('Segredo fora')));
      final html = archive.files.firstWhere(
        (file) => file.name.endsWith('.html'),
      );
      expect(utf8.decode(html.content), contains('Conteúdo portátil'));
      expect(utf8.decode(html.content), isNot(contains('Segredo fora')));
      final attachment = archive.files.firstWhere(
        (file) => file.name.startsWith('attachments/'),
      );
      expect(utf8.decode(attachment.content), 'hello');
      final manifest = jsonDecode(
        utf8.decode(
          archive.files
              .firstWhere((file) => file.name == 'manifest.json')
              .content,
        ),
      ) as Map<String, dynamic>;
      expect((manifest['notes'] as List), hasLength(1));
      expect((manifest['notes'] as List).single['title'], 'Nota portátil');
    },
  );

  test('failed conversions are omitted and flagged in the manifest', () async {
    final database = AppDatabase(NativeDatabase.memory());
    addTearDown(database.close);
    final noteId = await database.createNote(
      title: 'Quebrada',
      content: jsonEncode([
        {'insert': 'algo\n'},
      ]),
    );
    // Corrupt the stored delta while keeping a non-empty plain text, so
    // the Markdown converter fails and returns empty.
    await database.customStatement(
      "UPDATE notes SET content = 'não-json', plain_text = 'texto real' "
      'WHERE id = $noteId',
    );

    final bytes = await SelectiveExportService(database)
        .exportZip(noteIds: [noteId], includeHtml: false);
    final archive = ZipDecoder().decodeBytes(bytes);
    final names = archive.files.map((file) => file.name).toList();
    expect(names.where((name) => name.endsWith('.md')), isEmpty);

    final manifest = jsonDecode(
      utf8.decode(
        archive.files
            .firstWhere((file) => file.name == 'manifest.json')
            .content,
      ),
    ) as Map<String, dynamic>;
    final entry = (manifest['notes'] as List).single as Map<String, dynamic>;
    expect(entry['title'], 'Quebrada');
    expect(entry['error'], 'conversion-failed');
    expect(entry['files'], isEmpty);
  });
}
