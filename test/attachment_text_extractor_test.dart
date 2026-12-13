import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:forevernote/data/app_database.dart';
import 'package:forevernote/services/search/attachment_text_extractor.dart';
import 'package:forevernote/services/search/ocr_service.dart';
import 'package:forevernote/services/search/page_start.dart';
import 'package:forevernote/services/search/pdf_text_extractor.dart';

class _FakePdf extends PdfTextExtractor {
  _FakePdf(this.result) : super(ocr: const NoopOcrService());

  final PdfExtractionResult result;

  @override
  Future<PdfExtractionResult> extract(Uint8List bytes) async => result;
}

class _FakeOcr implements OcrService {
  _FakeOcr(this.text);

  final String? text;

  @override
  Future<String?> recognize(Uint8List imageBytes) async => text;
}

Attachment _attachment(String name, String mime) => Attachment(
  id: 'a1',
  noteId: 1,
  name: name,
  mimeType: mime,
  size: 1,
  sha256: 'x',
  bytes: Uint8List.fromList([1]),
  createdAt: DateTime.now(),
);

void main() {
  test('extracts text from PDFs and images', () async {
    final pdf = AttachmentTextExtractor(
      pdf: _FakePdf(
        const PdfExtractionResult(
          text: 'conteúdo do PDF',
          pageCount: 2,
          usedOcr: false,
          pageStarts: [
            PageStart(page: 1, offset: 0),
            PageStart(page: 2, offset: 5),
          ],
        ),
      ),
      ocr: const NoopOcrService(),
    );
    final pdfResult = await pdf.extract(
      _attachment('doc.pdf', 'application/pdf'),
    );
    expect(pdfResult.status, 'done');
    expect(pdfResult.text, contains('conteúdo do PDF'));
    expect(pdfResult.source, 'pdf');
    expect(pdfResult.pageStarts, hasLength(2));
    expect(pdfResult.pageStarts.last.page, 2);

    final image = AttachmentTextExtractor(
      pdf: _FakePdf(
        const PdfExtractionResult(text: '', pageCount: 0, usedOcr: false),
      ),
      ocr: _FakeOcr('texto na imagem'),
    );
    final imageResult = await image.extract(
      _attachment('foto.png', 'image/png'),
    );
    expect(imageResult.status, 'done');
    expect(imageResult.text, 'texto na imagem');
    expect(imageResult.source, 'ocr');
  });

  test(
    'marks unavailable OCR and unsupported files without throwing',
    () async {
      final extractor = AttachmentTextExtractor(
        pdf: _FakePdf(
          const PdfExtractionResult(text: '', pageCount: 0, usedOcr: false),
        ),
        ocr: const NoopOcrService(),
      );
      expect(
        (await extractor.extract(_attachment('foto.png', 'image/png'))).status,
        'unsupported',
      );
      expect(
        (await extractor.extract(_attachment('doc.zip', 'application/zip')))
            .status,
        'unsupported',
      );
    },
  );

  test('normalizes and limits extracted text', () {
    expect(normalizeExtractedText('  a   b\n\n\n\nc  '), 'a b\n\nc');
  });
}
