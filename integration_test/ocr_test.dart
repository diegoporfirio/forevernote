import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:forevernote/services/search/apple_vision_ocr_service.dart';
import 'package:forevernote/services/search/pdf_text_extractor.dart';
import 'package:image/image.dart' as img;
import 'package:integration_test/integration_test.dart';

import 'fixtures/scanned_pdf_base64.dart';

void main() {
  IntegrationTestWidgetsFlutterBinding.ensureInitialized();

  testWidgets('macOS Vision OCR reads text from an image', (tester) async {
    final image = img.Image(width: 900, height: 240);
    img.fill(image, color: img.ColorRgb8(255, 255, 255));
    img.drawString(
      image,
      'HELLO OCR 123',
      font: img.arial48,
      x: 30,
      y: 80,
      color: img.ColorRgb8(0, 0, 0),
    );
    final png = img.encodePng(image);

    final text = await const AppleVisionOcrService().recognize(png);
    expect(text?.toUpperCase(), contains('HELLO'));
    expect(text, contains('123'));
  });

  testWidgets('macOS Vision OCR reads a scanned PDF without a text layer', (
    tester,
  ) async {
    final bytes = base64Decode(scannedPdfBase64);
    final result = await PdfTextExtractor(ocr: const AppleVisionOcrService())
        .extract(bytes);

    expect(result.pageCount, 1);
    expect(result.usedOcr, isTrue);
    expect(result.text.toUpperCase(), contains('SCANNED CONTRACT'));
    expect(result.text, contains('456'));
  });
}
