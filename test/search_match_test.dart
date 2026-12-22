import 'dart:convert';
import 'dart:typed_data';

import 'package:drift/drift.dart';
import 'package:drift/native.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:forevernote/data/app_database.dart';
import 'package:forevernote/services/search/search_text.dart';

void main() {
  test(
    'snippet highlights and offsets stay aligned with decomposed accents',
    () {
      final text = 'Cafe\u0301 ra\u0301pido fim';
      final match = buildSearchMatch(
        text: text,
        query: 'rapido',
        source: SearchMatchSource.note,
      );
      expect(match == null, isFalse);
      expect(match!.sourceOffset, text.indexOf('r'));
      expect(match.snippet.substring(match.start, match.end), 'ra\u0301pido');

      final composed = buildSearchMatch(
        text: 'Café rápido fim',
        query: 'rápido',
        source: SearchMatchSource.note,
      );
      expect(composed == null, isFalse);
      expect(
        composed!.snippet.substring(composed.start, composed.end),
        'rápido',
      );
    },
  );

  test('finds a match in the note title and body', () async {
    final database = AppDatabase(NativeDatabase.memory());
    addTearDown(database.close);
    final noteId = await database.createNote(
      title: 'Contrato de aluguel',
      content: jsonEncode([
        {'insert': 'O imóvel fica na rua principal.\n'},
      ]),
    );

    final title = await database.findSearchMatch(noteId, 'aluguel');
    expect(title?.source, SearchMatchSource.note);
    expect(title?.snippet, contains('aluguel'));

    final body = await database.findSearchMatch(noteId, 'principal');
    expect(body?.source, SearchMatchSource.note);
    expect(body?.snippet, contains('principal'));
  });

  test('finds matches in PDF, image, and attachment text', () async {
    final database = AppDatabase(NativeDatabase.memory());
    addTearDown(database.close);
    final noteId = await database.createNote(
      title: 'Documentos',
      content: jsonEncode([
        {'insert': 'texto comum\n'},
      ]),
    );
    await database.insertAttachment(
      AttachmentsCompanion.insert(
        id: 'pdf-1',
        noteId: noteId,
        name: 'contrato.pdf',
        mimeType: 'application/pdf',
        size: 4,
        sha256: 'a',
        bytes: Uint8List.fromList([1, 2, 3, 4]),
      ),
    );
    await database.upsertAttachmentText(
      attachmentId: 'pdf-1',
      noteId: noteId,
      text: 'Contrato de aluguel do apartamento 123.',
      status: 'done',
      source: 'pdf',
      pageStarts: jsonEncode([
        {'page': 1, 'offset': 0},
        {'page': 2, 'offset': 20},
      ]),
    );
    await database.upsertNoteImageText(
      noteId: noteId,
      imageHash: 'hash',
      content: 'Nota fiscal do aluguel',
      status: 'done',
    );

    final pdf = await database.findSearchMatch(noteId, 'apartamento');
    expect(pdf?.source, SearchMatchSource.pdf);
    expect(pdf?.label, 'contrato.pdf');
    expect(pdf?.snippet, contains('apartamento'));
    expect(pdf?.page, 2);
    expect(pdf?.attachmentId, 'pdf-1');

    final image = await database.findSearchMatch(noteId, 'fiscal');
    expect(image?.source, SearchMatchSource.image);
    expect(image?.snippet, contains('fiscal'));

    expect(await database.findSearchMatch(noteId, 'inexistente'), equals(null));
  });

  test('does not invent a PDF page when page offsets are missing', () async {
    final database = AppDatabase(NativeDatabase.memory());
    addTearDown(database.close);
    final noteId = await database.createNote(
      title: 'Documento',
      content: jsonEncode([
        {'insert': 'texto\n'},
      ]),
    );
    await database.insertAttachment(
      AttachmentsCompanion.insert(
        id: 'pdf-old',
        noteId: noteId,
        name: 'antigo.pdf',
        mimeType: 'application/pdf',
        size: 1,
        sha256: 'b',
        bytes: Uint8List.fromList([1]),
      ),
    );
    await database.upsertAttachmentText(
      attachmentId: 'pdf-old',
      noteId: noteId,
      text: 'conteúdo antigo',
      status: 'done',
      source: 'pdf',
    );

    final match = await database.findSearchMatch(noteId, 'antigo');
    expect(match?.source, SearchMatchSource.pdf);
    expect(match?.page, equals(null));
  });
}
