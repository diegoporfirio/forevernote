import 'dart:convert';
import 'dart:typed_data';

import 'package:crypto/crypto.dart';
import 'package:drift/native.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:forevernote/data/app_database.dart';
import 'package:forevernote/services/enex_importer.dart';
import 'package:forevernote/services/search/attachment_text_extractor.dart';
import 'package:forevernote/services/search/page_start.dart';
import 'package:forevernote/services/search/search_index_service.dart';

class _FailingAttachmentDatabase extends AppDatabase {
  _FailingAttachmentDatabase() : super(NativeDatabase.memory());

  bool failNextAttachment = true;

  @override
  Future<void> insertAttachment(
    AttachmentsCompanion attachment, {
    bool touchNote = true,
  }) async {
    if (failNextAttachment) {
      failNextAttachment = false;
      throw StateError('attachment failed');
    }
    return super.insertAttachment(attachment, touchNote: touchNote);
  }
}

class _FakeExtractor implements AttachmentExtractor {
  int calls = 0;

  @override
  Future<AttachmentExtraction> extract(Attachment attachment) async {
    calls++;
    return const AttachmentExtraction(
      text: 'texto do anexo importado',
      status: 'done',
      source: 'fake',
      pageStarts: [PageStart(page: 1, offset: 0)],
    );
  }

  @override
  Future<AttachmentExtraction> extractImage(Uint8List imageBytes) async {
    calls++;
    return const AttachmentExtraction(
      text: 'texto da imagem importada',
      status: 'done',
      source: 'fake',
    );
  }
}

String _xmlNote({
  required String title,
  required String content,
  required List<String> resources,
  String created = '20240115T123456Z',
  String updated = '20240116T100000Z',
  String tags = '',
}) {
  return '''
  <note>
    <title>$title</title>
    <content><![CDATA[<?xml version="1.0" encoding="UTF-8"?>
      <!DOCTYPE en-note SYSTEM "http://xml.evernote.com/pub/enml2.dtd">
      <en-note>$content</en-note>]]></content>
    <created>$created</created>
    <updated>$updated</updated>
    $tags
    ${resources.join('\n')}
  </note>
''';
}

void main() {
  test(
    'imports a note with a tag, an inline image, and an attachment',
    () async {
      final database = AppDatabase(NativeDatabase.memory());
      addTearDown(database.close);

      final imageBytes = base64Decode(
        'iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAYAAAAfFcSJAAAADUlEQVR42mP8z8BQDwAEhQGAhKmMIQAAAABJRU5ErkJggg==',
      );
      final imageHash = md5.convert(imageBytes).toString();
      final imageBase64 = base64Encode(imageBytes);
      final pdfBytes = base64Encode(utf8.encode('pdf de teste'));
      final pdfHash = md5.convert(utf8.encode('pdf de teste')).toString();

      final xml =
          '''
<?xml version="1.0" encoding="UTF-8"?>
<en-export>
  <note>
    <title>Nota importada</title>
    <content><![CDATA[<?xml version="1.0" encoding="UTF-8"?>
      <!DOCTYPE en-note SYSTEM "http://xml.evernote.com/pub/enml2.dtd">
      <en-note><div>Olá <b>mundo</b></div>
      <en-media hash="$imageHash" type="image/png"/>
      <en-media hash="$pdfHash" type="application/pdf"/>
      </en-note>]]></content>
    <created>20240115T123456Z</created>
    <updated>20240116T100000Z</updated>
    <tag>teste</tag>
    <resource>
      <data encoding="base64" mime="image/png">$imageBase64</data>
      <mime>image/png</mime>
      <resource-attributes><file-name>pixel.png</file-name></resource-attributes>
    </resource>
    <resource>
      <data encoding="base64" mime="application/pdf">$pdfBytes</data>
      <mime>application/pdf</mime>
      <resource-attributes><file-name>doc.pdf</file-name></resource-attributes>
    </resource>
  </note>
</en-export>
''';

      final result = await EnexImporter(database)
          .import(xmlContent: xml, notebookName: 'Evernote');

      expect(result.notesImported, 1);
      expect(result.attachmentsImported, 1);

      final notebooks = await database.allNotebooks();
      expect(notebooks.any((item) => item.name == 'Evernote'), isTrue);

      final notes = await database.allNotes();
      final note = notes.firstWhere((item) => item.title == 'Nota importada');
      expect(note.content, contains('data:image/png;base64,'));
      expect(note.createdAt.toUtc(), DateTime.utc(2024, 1, 15, 12, 34, 56));
      expect(note.updatedAt.toUtc(), DateTime.utc(2024, 1, 16, 10));
      final tags = await database.watchNoteTags(note.id).first;
      expect(tags.single.name, 'teste');
      final attachments = await database.allAttachments();
      expect(attachments.single.name, 'doc.pdf');
      expect(attachments.single.mimeType, 'application/pdf');
      expect(attachments.single.createdAt, isNotNull);
    },
  );

  test('unreferenced small inline images are kept as attachments', () async {
    final database = AppDatabase(NativeDatabase.memory());
    addTearDown(database.close);
    final imageBytes = base64Decode(
      'iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAYAAAAfFcSJAAAADUlEQVR42mP8z8BQDwAEhQGAhKmMIQAAAABJRU5ErkJggg==',
    );
    final xml =
        '''
<en-export>
${_xmlNote(title: 'Imagem órfã', content: '<div>Sem referência</div>', resources: ['<resource><data encoding="base64" mime="image/png">${base64Encode(imageBytes)}</data>'
            '<mime>image/png</mime><resource-attributes><file-name>orfa.png</file-name></resource-attributes></resource>'])}
</en-export>
''';

    final result = await EnexImporter(database)
        .import(xmlContent: xml, notebookName: 'Evernote');

    expect(result.attachmentsImported, 1);
    final attachment = (await database.allAttachments()).single;
    expect(attachment.name, 'orfa.png');
    expect(attachment.mimeType, 'image/png');
    expect(attachment.bytes, imageBytes);
  });

  test('a failing note does not roll back the rest of the import', () async {
    final database = _FailingAttachmentDatabase();
    addTearDown(database.close);
    final pdfBytes = base64Encode(utf8.encode('pdf de teste'));
    final xml =
        '''
<en-export>
${_xmlNote(title: 'Primeira nota', content: '<div>um</div>', resources: const [])}
${_xmlNote(title: 'Segunda nota', content: '<div>dois</div>', resources: ['<resource><data encoding="base64" mime="application/pdf">$pdfBytes</data>'
            '<mime>application/pdf</mime><resource-attributes><file-name>doc.pdf</file-name></resource-attributes></resource>'])}
</en-export>
''';
    final importer = EnexImporter(database);

    // The second note's attachment insert fails: only that note rolls back.
    final failed = await importer.import(
      xmlContent: xml,
      notebookName: 'Evernote',
    );
    expect(failed.notesImported, 1);
    expect(failed.errors, hasLength(1));
    expect(failed.errors.single.title, 'Segunda nota');
    expect(
      (await database.allNotes()).any((note) => note.title == 'Primeira nota'),
      isTrue,
    );
    expect(
      (await database.allNotes()).any((note) => note.title == 'Segunda nota'),
      isFalse,
    );
    expect(
      (await database.allNotebooks()).any((item) => item.name == 'Evernote'),
      isTrue,
    );

    // Retrying imports only the missing note; the first is deduplicated.
    final result = await importer.import(
      xmlContent: xml,
      notebookName: 'Evernote',
    );
    expect(result.notesImported, 1);
    expect(result.duplicatesSkipped, 1);
    expect(result.errors, isEmpty);
    expect(result.attachmentsImported, 1);
    final notes = await database.allNotes();
    expect(notes.where((note) => note.title == 'Primeira nota'), hasLength(1));
    expect(notes.where((note) => note.title == 'Segunda nota'), hasLength(1));
    expect(
      (await database.allNotebooks()).where((item) => item.name == 'Evernote'),
      hasLength(1),
    );
  });

  test('re-importing the same file deduplicates notes', () async {
    final database = AppDatabase(NativeDatabase.memory());
    addTearDown(database.close);
    final xml =
        '<en-export>${_xmlNote(title: 'Única', content: '<div>corpo</div>', resources: const [])}</en-export>';

    final first = await EnexImporter(database)
        .import(xmlContent: xml, notebookName: 'Evernote');
    expect(first.notesImported, 1);

    final second = await EnexImporter(database)
        .import(xmlContent: xml, notebookName: 'Evernote');
    expect(second.notesImported, 0);
    expect(second.duplicatesSkipped, 1);
    expect(
      (await database.allNotes()).where((note) => note.title == 'Única'),
      hasLength(1),
    );
  });

  test('truncates over-long tag and notebook names instead of failing', () async {
    final database = AppDatabase(NativeDatabase.memory());
    addTearDown(database.close);
    final longTag = 't' * 70;
    final xml =
        '<en-export>${_xmlNote(title: 'Longa', content: '<div>x</div>', resources: const [], tags: '<tag>$longTag</tag>')}</en-export>';

    final result = await EnexImporter(database)
        .import(xmlContent: xml, notebookName: 'n' * 130);

    expect(result.notesImported, 1);
    expect(result.truncatedNames, greaterThanOrEqualTo(2));
    expect(result.notebookName.runes.length, 120);
    final tag = (await database.allTags()).single;
    expect(tag.name.runes.length, 60);
  });

  test('invalid resources are skipped and counted', () async {
    final database = AppDatabase(NativeDatabase.memory());
    addTearDown(database.close);
    final xml =
        '<en-export>${_xmlNote(title: 'Com recurso quebrado', content: '<div>x</div>', resources: const ['<resource><data encoding="base64" mime="application/pdf">!!!não-base64!!!</data><mime>application/pdf</mime></resource>'])}</en-export>';

    final result = await EnexImporter(database)
        .import(xmlContent: xml, notebookName: 'Evernote');

    expect(result.notesImported, 1);
    expect(result.skippedResources, 1);
    expect(result.attachmentsImported, 0);
  });

  test('rejects XML with ENTITY declarations', () async {
    final database = AppDatabase(NativeDatabase.memory());
    addTearDown(database.close);
    final xml =
        '<!DOCTYPE en-export [ <!ENTITY boom "lolz"> ]>'
        '<en-export>${_xmlNote(title: 'Bomba', content: '<div>&boom;</div>', resources: const [])}</en-export>';

    await expectLater(
      EnexImporter(database).import(xmlContent: xml, notebookName: 'X'),
      throwsA(isA<FormatException>()),
    );
    expect(await database.allNotebooks(), hasLength(1)); // only the seed one
  });

  test('strips javascript links from imported content', () async {
    final database = AppDatabase(NativeDatabase.memory());
    addTearDown(database.close);
    final xml =
        '<en-export>${_xmlNote(title: 'Link malicioso', content: '<div><a href="javascript:alert(1)">clique</a> <a href="https://example.com">ok</a></div>', resources: const [])}</en-export>';

    await EnexImporter(database)
        .import(xmlContent: xml, notebookName: 'Evernote');

    final note = (await database.allNotes()).firstWhere(
      (item) => item.title == 'Link malicioso',
    );
    expect(note.content, isNot(contains('javascript:')));
    expect(note.content, contains('https://example.com'));
    expect(note.plainText, contains('clique'));
  });

  test('rejects a file larger than the configured limit', () async {
    final database = AppDatabase(NativeDatabase.memory());
    addTearDown(database.close);
    final xml =
        '<en-export>${_xmlNote(title: 'Nota', content: '<div>x</div>', resources: const [])}</en-export>';
    final importer = EnexImporter(database, maxFileBytes: 20);

    await expectLater(
      importer.import(xmlContent: xml, notebookName: 'Evernote'),
      throwsA(isA<FormatException>()),
    );
    expect(
      (await database.allNotebooks()).any((item) => item.name == 'Evernote'),
      isFalse,
    );
  });

  test('indexes imported attachments and inline images immediately', () async {
    final database = AppDatabase(NativeDatabase.memory());
    addTearDown(database.close);
    final imageBytes = base64Decode(
      'iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAYAAAAfFcSJAAAADUlEQVR42mP8z8BQDwAEhQGAhKmMIQAAAABJRU5ErkJggg==',
    );
    final imageHash = md5.convert(imageBytes).toString();
    final pdfBytes = base64Encode(utf8.encode('pdf de teste'));
    final extractor = _FakeExtractor();
    final searchIndex = SearchIndexService(
      database: database,
      extractor: extractor,
    );
    final xml =
        '''
<en-export>
${_xmlNote(title: 'Indexada', content: '<div>texto</div><en-media hash="$imageHash" type="image/png"/>', resources: ['<resource><data encoding="base64" mime="image/png">${base64Encode(imageBytes)}</data>'
            '<mime>image/png</mime><resource-attributes><file-name>pixel.png</file-name></resource-attributes></resource>', '<resource><data encoding="base64" mime="application/pdf">$pdfBytes</data>'
            '<mime>application/pdf</mime><resource-attributes><file-name>doc.pdf</file-name></resource-attributes></resource>'])}
</en-export>
''';

    await EnexImporter(
      database,
      searchIndex: searchIndex,
    ).import(xmlContent: xml, notebookName: 'Evernote');

    expect(extractor.calls, 2);
    final text = await database.getAttachmentText(
      (await database.allAttachments()).single.id,
    );
    expect(text?.status, 'done');
    expect(text?.content, contains('anexo importado'));
    final imageRows = await database.allNoteImageTexts();
    expect(imageRows.single.status, 'done');
    expect(imageRows.single.content, contains('imagem importada'));
  });

  test('skips resources over the per-resource attachment cap', () async {
    final database = AppDatabase(NativeDatabase.memory());
    addTearDown(database.close);

    final pdfBytes = base64Encode(utf8.encode('pdf de teste'));
    final xml =
        '''
<en-export>
  ${_xmlNote(title: 'Nota grande', content: '<div>texto</div>', resources: ['<resource><data encoding="base64" mime="application/pdf">$pdfBytes</data><mime>application/pdf</mime><resource-attributes><file-name>doc.pdf</file-name></resource-attributes></resource>'])}
</en-export>
''';

    final result = await EnexImporter(
      database,
      maxResourceBytes: 4,
    ).import(xmlContent: xml, notebookName: 'Evernote');

    expect(result.notesImported, 1);
    expect(result.attachmentsImported, 0);
    expect(result.skippedResources, 1);
    expect(await database.allAttachments(), isEmpty);
  });

  test('sanitizes resource file names with path traversal', () async {
    final database = AppDatabase(NativeDatabase.memory());
    addTearDown(database.close);

    final pdfBytes = base64Encode(utf8.encode('pdf de teste'));
    final xml =
        '''
<en-export>
  ${_xmlNote(title: 'Nome malicioso', content: '<div>texto</div>', resources: ['<resource><data encoding="base64" mime="application/pdf">$pdfBytes</data><mime>application/pdf</mime><resource-attributes><file-name>../../evil.pdf</file-name></resource-attributes></resource>'])}
</en-export>
''';

    final result = await EnexImporter(database)
        .import(xmlContent: xml, notebookName: 'Evernote');

    expect(result.attachmentsImported, 1);
    final attachments = await database.allAttachments();
    expect(attachments.single.name, 'evil.pdf');
  });
}
