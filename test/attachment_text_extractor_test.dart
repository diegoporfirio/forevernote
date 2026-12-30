import 'dart:convert';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:forevernote/data/app_database.dart';
import 'package:forevernote/services/docx_service.dart';
import 'package:forevernote/services/search/attachment_text_extractor.dart';
import 'package:forevernote/services/search/ocr_service.dart';
import 'package:forevernote/services/search/page_start.dart';
import 'package:forevernote/services/search/pdf_text_extractor.dart';

import 'support/docx_fixture.dart';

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
  cached: true,
  createdAt: DateTime.now(),
);

void main() {
  test(
    'extracts text from Word attachments and marks broken ones failed',
    () async {
      final extractor = AttachmentTextExtractor(
        pdf: _FakePdf(
          const PdfExtractionResult(text: '', pageCount: 0, usedOcr: false),
        ),
        ocr: const NoopOcrService(),
      );
      final docx = Attachment(
        id: 'docx-1',
        noteId: 1,
        name: 'contrato.docx',
        mimeType: DocxService.docxMimeType,
        size: 100,
        sha256: 'd',
        bytes: buildDocx(
          body:
              '<w:p><w:pPr><w:pStyle w:val="Heading1"/></w:pPr><w:r><w:t>Cláusula</w:t></w:r></w:p>'
              '<w:p><w:r><w:t>Texto pesquisável do Word</w:t></w:r></w:p>',
        ),
        cached: true,
        createdAt: DateTime.now(),
      );
      final result = await extractor.extract(docx);
      expect(result.status, 'done');
      expect(result.source, 'docx');
      expect(result.text, contains('Cláusula'));
      expect(result.text, contains('Texto pesquisável do Word'));

      final broken = Attachment(
        id: 'docx-2',
        noteId: 1,
        name: 'quebrado.docx',
        mimeType: DocxService.docxMimeType,
        size: 4,
        sha256: 'b',
        bytes: Uint8List.fromList([1, 2, 3, 4]),
        cached: true,
        createdAt: DateTime.now(),
      );
      final brokenResult = await extractor.extract(broken);
      expect(brokenResult.status, 'failed');
      expect(brokenResult.source, 'docx');
      expect(brokenResult.text, isEmpty);
    },
  );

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

  test('normalizes and limits extracted text', () async {
    expect(normalizeExtractedText('  a   b\n\n\n\nc  '), 'a b\n\nc');
    final longText = '${'a' * (AttachmentTextExtractor.maxStoredChars - 1)}😀';
    final extractor = AttachmentTextExtractor(
      pdf: _FakePdf(
        PdfExtractionResult(text: longText, pageCount: 1, usedOcr: false),
      ),
      ocr: const NoopOcrService(),
    );
    final result = await extractor.extract(
      _attachment('longo.pdf', 'application/pdf'),
    );
    expect(result.text.length, AttachmentTextExtractor.maxStoredChars - 1);
    expect(
      result.text.codeUnits.any((unit) => unit >= 0xD800 && unit <= 0xDFFF),
      isFalse,
      reason: 'truncation must not leave a lone surrogate',
    );
  });

  test(
    'extracts plain-text attachments and marks OCR throws as failed',
    () async {
      final extractor = AttachmentTextExtractor(
        pdf: _FakePdf(
          const PdfExtractionResult(text: '', pageCount: 0, usedOcr: false),
        ),
        ocr: _ThrowingOcr(),
      );

      final txt = Attachment(
        id: 'txt-1',
        noteId: 1,
        name: 'relatorio.md',
        mimeType: 'text/markdown',
        size: 20,
        sha256: 't',
        bytes: Uint8List.fromList(
          utf8.encode('# Resumo\n\nConteúdo pesquisável'),
        ),
        cached: true,
        createdAt: DateTime.now(),
      );
      final txtResult = await extractor.extract(txt);
      expect(txtResult.status, 'done');
      expect(txtResult.source, 'text');
      expect(txtResult.text, contains('Conteúdo pesquisável'));

      final imgResult = await extractor.extract(
        _attachment('scan.png', 'image/png'),
      );
      expect(imgResult.status, 'failed');
      expect(imgResult.source, 'ocr');
    },
  );

  test(
    'extracts plain-text attachments and marks OCR throws as failed',
    () async {
      final extractor = AttachmentTextExtractor(
        pdf: _FakePdf(
          const PdfExtractionResult(text: '', pageCount: 0, usedOcr: false),
        ),
        ocr: _ThrowingOcr(),
      );

      final txt = Attachment(
        id: 'txt-1',
        noteId: 1,
        name: 'relatorio.md',
        mimeType: 'text/markdown',
        size: 20,
        sha256: 't',
        bytes: Uint8List.fromList(
          utf8.encode('# Resumo\n\nConteúdo pesquisável'),
        ),
        cached: true,
        createdAt: DateTime.now(),
      );
      final txtResult = await extractor.extract(txt);
      expect(txtResult.status, 'done');
      expect(txtResult.source, 'text');
      expect(txtResult.text, contains('Conteúdo pesquisável'));

      final imgResult = await extractor.extract(
        _attachment('scan.png', 'image/png'),
      );
      expect(imgResult.status, 'failed');
      expect(imgResult.source, 'ocr');
    },
  );
}

class _ThrowingOcr implements OcrService {
  @override
  Future<String?> recognize(Uint8List imageBytes) {
    throw StateError('transient ocr error');
  }
}
