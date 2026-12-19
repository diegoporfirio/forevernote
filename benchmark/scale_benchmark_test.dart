import 'dart:convert';

import 'package:drift/drift.dart' show Value;
import 'package:flutter/foundation.dart';
import 'package:drift/native.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:forevernote/data/app_database.dart';
import 'package:forevernote/services/backup/snapshot_document.dart';
import 'package:forevernote/services/search/ocr_service.dart';
import 'package:forevernote/services/search/pdf_text_extractor.dart';
import 'package:pdf/widgets.dart' as pw;

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  test(
    'scale smoke: thousands of notes, 200-page PDF, large attachment',
    () async {
      final stopwatch = Stopwatch()..start();
      final database = AppDatabase(NativeDatabase.memory());
      addTearDown(database.close);

      const noteCount = 2000;
      final content = jsonEncode([
        {'insert': 'conteúdo de benchmark com palavras únicas\n'},
      ]);
      await database.transaction(() async {
        await database.batch((batch) {
          batch.insertAll(
            database.notes,
            List.generate(
              noteCount,
              (index) => NotesCompanion.insert(
                title: Value('Nota $index'),
                content: content,
                plainText: Value('conteúdo de benchmark $index'),
              ),
            ),
          );
        });
      });
      final notes = await database.watchNotes().first;
      expect(notes.length, greaterThanOrEqualTo(noteCount));
      final queryWatch = Stopwatch()..start();
      final filtered = await database
          .watchNotes(hasAttachments: false, sort: NoteSortOrder.titleAsc)
          .first;
      queryWatch.stop();
      expect(filtered, isNotEmpty);
      debugPrint('notes=$noteCount query=${queryWatch.elapsedMilliseconds}ms');

      final snapshotWatch = Stopwatch()..start();
      final snapshot = await SnapshotDocument.capture(database);
      snapshotWatch.stop();
      expect(snapshot.noteCount, greaterThanOrEqualTo(noteCount));
      debugPrint('snapshot_capture=${snapshotWatch.elapsedMilliseconds}ms');

      final attachmentBytes = Uint8List(4 * 1024 * 1024);
      await database.insertAttachment(
        AttachmentsCompanion.insert(
          id: 'large-benchmark',
          noteId: notes.first.id,
          name: 'large.bin',
          mimeType: 'application/octet-stream',
          size: attachmentBytes.length,
          sha256: 'large',
          bytes: attachmentBytes,
        ),
        touchNote: false,
      );
      final metadata = await database.attachmentsMetadataForNote(
        notes.first.id,
      );
      expect(metadata.single.size, attachmentBytes.length);
      final full = await database.getAttachment('large-benchmark');
      expect(full?.bytes.length, attachmentBytes.length);
      debugPrint('attachment_bytes=${attachmentBytes.length}');

      final pdf = pw.Document();
      for (var page = 0; page < 200; page++) {
        pdf.addPage(
          pw.Page(
            build: (_) =>
                pw.Center(child: pw.Text('Página $page do benchmark')),
          ),
        );
      }
      final pdfBytes = await pdf.save();
      final pdfWatch = Stopwatch()..start();
      final extracted = await PdfTextExtractor(ocr: const NoopOcrService())
          .extract(pdfBytes);
      pdfWatch.stop();
      expect(extracted.pageCount, 200);
      expect(extracted.text, contains('Página 199'));
      debugPrint('pdf_200_pages=${pdfWatch.elapsedMilliseconds}ms');

      stopwatch.stop();
      debugPrint('total_scale_smoke=${stopwatch.elapsedMilliseconds}ms');
      expect(stopwatch.elapsed, lessThan(const Duration(minutes: 2)));
    },
  );
}
