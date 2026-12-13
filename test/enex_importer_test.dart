import 'dart:convert';

import 'package:crypto/crypto.dart';
import 'package:drift/native.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:forevernote/data/app_database.dart';
import 'package:forevernote/services/enex_importer.dart';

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
      expect(note.createdAt.toUtc().year, 2024);
      final tags = await database.watchNoteTags(note.id).first;
      expect(tags.single.name, 'teste');
      final attachments = await database.allAttachments();
      expect(attachments.single.name, 'doc.pdf');
      expect(attachments.single.mimeType, 'application/pdf');
    },
  );
}
