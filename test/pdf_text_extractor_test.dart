import 'dart:convert';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:pdf/widgets.dart' as pw;
import 'package:forevernote/services/search/ocr_service.dart';
import 'package:forevernote/services/search/pdf_text_extractor.dart';

import '../integration_test/fixtures/scanned_pdf_base64.dart';

class _RecordingOcr implements OcrService {
  final List<Uint8List> calls = [];

  @override
  Future<String?> recognize(Uint8List imageBytes) async {
    calls.add(imageBytes);
    return 'scanned page text';
  }
}

// A one-page PDF generated with a text layer.
const String _pdfBase64 =
    'JVBERi0xLjMKMSAwIG9iago8PAovQ291bnQgMQovS2lkcyBbMyAwIFJdCi9NZWRpYUJveCBbMCAwIDU5NS4yOCA4NDEuODldCi9UeXBlIC9QYWdlcwo+PgplbmRvYmoKMiAwIG9iago8PAovT3BlbkFjdGlvbiBbMyAwIFIgL0ZpdEggbnVsbF0KL1BhZ2VMYXlvdXQgL09uZUNvbHVtbgovUGFnZXMgMSAwIFIKL1R5cGUgL0NhdGFsb2cKPj4KZW5kb2JqCjMgMCBvYmoKPDwKL0NvbnRlbnRzIDQgMCBSCi9QYXJlbnQgMSAwIFIKL1Jlc291cmNlcyA2IDAgUgovVHlwZSAvUGFnZQo+PgplbmRvYmoKNCAwIG9iago8PAovRmlsdGVyIC9GbGF0ZURlY29kZQovTGVuZ3RoIDEzMAo+PgpzdHJlYW0KeJxVjDsOwjAQBfuc4pXQLLFD4tDycUGBKHyBFV6IUIiRs4Hr85EoaGc0Y7EvSqodnsU6YOENzJLKEuGMXfigypBp4VY1GYcQMfMpy0PyIanguPUYhfOpg8qoc4Trf9Y01NpvtkmDZtaEKOB+ukzSIybwnbPyTYa3Mbai3+IFk8QpvgplbmRzdHJlYW0KZW5kb2JqCjUgMCBvYmoKPDwKL0Jhc2VGb250IC9IZWx2ZXRpY2EKL0VuY29kaW5nIC9XaW5BbnNpRW5jb2RpbmcKL1N1YnR5cGUgL1R5cGUxCi9UeXBlIC9Gb250Cj4+CmVuZG9iago2IDAgb2JqCjw8Ci9Gb250IDw8L0YxIDUgMCBSPj4KL1Byb2NTZXQgWy9QREYgL1RleHQgL0ltYWdlQiAvSW1hZ2VDIC9JbWFnZUldCj4+CmVuZG9iago3IDAgb2JqCjw8Ci9DcmVhdGlvbkRhdGUgKEQ6MjAyNjEyMTMxNzE0MzVaKQo+PgplbmRvYmoKeHJlZgowIDgKMDAwMDAwMDAwMCA2NTUzNSBmIAowMDAwMDAwMDA5IDAwMDAwIG4gCjAwMDAwMDAwOTYgMDAwMDAgbiAKMDAwMDAwMDE5OSAwMDAwMCBuIAowMDAwMDAwMjc5IDAwMDAwIG4gCjAwMDAwMDA0ODEgMDAwMDAgbiAKMDAwMDAwMDU3OCAwMDAwMCBuIAowMDAwMDAwNjY1IDAwMDAwIG4gCnRyYWlsZXIKPDwKL1NpemUgOAovUm9vdCAyIDAgUgovSW5mbyA3IDAgUgovSUQgWzw3NDlDRjJDMUUwMzYyRjY2QjdCQURDOTdDQThDNUI2OD48NzQ5Q0YyQzFFMDM2MkY2NkI3QkFEQzk3Q0E4QzVCNjg+XQo+PgpzdGFydHhyZWYKNzIwCiUlRU9GCg==';

class _EmptyOcr implements OcrService {
  int calls = 0;

  @override
  Future<String?> recognize(Uint8List imageBytes) async {
    calls++;
    return null;
  }
}

void main() {
  test('extracts the text layer from a real PDF', () async {
    final result = await PdfTextExtractor(ocr: const NoopOcrService())
        .extract(base64Decode(_pdfBase64));

    expect(result.pageCount, 1);
    expect(result.usedOcr, isFalse);
    expect(result.text, contains('ForeverNote PDF search test'));
    expect(result.text, contains('Contrato de aluguel do apartamento 123.'));
    expect(result.pageStarts, hasLength(1));
    expect(result.pageStarts.single.page, 1);
    expect(result.pageStarts.single.offset, 0);
  });

  test('falls back to OCR for pages without a text layer', () async {
    final ocr = _RecordingOcr();
    final result = await PdfTextExtractor(ocr: ocr)
        .extract(base64Decode(scannedPdfBase64));

    expect(result.pageCount, 1);
    expect(result.usedOcr, isTrue);
    expect(result.text, contains('scanned page text'));
    expect(result.pageStarts.single.page, 1);
    expect(ocr.calls, hasLength(1));
    expect(ocr.calls.single.sublist(0, 4), [0x89, 0x50, 0x4E, 0x47]);
  });

  test('counts attempted OCR pages even when no text is recognized', () async {
    final pdf = pw.Document();
    pw.Page blankPage() => pw.Page(build: (_) => pw.SizedBox());
    for (var index = 0; index < 6; index++) {
      pdf.addPage(blankPage());
    }
    final bytes = await pdf.save();
    final ocr = _EmptyOcr();
    final result = await PdfTextExtractor(
      ocr: ocr,
      maxOcrPages: 2,
    ).extract(bytes);
    expect(result.text, isEmpty);
    expect(ocr.calls, 2);
  });

  test('normalizes extracted text', () {
    expect(normalizeExtractedText('  a   b\n\n\n\nc  '), 'a b\n\nc');
  });
}
