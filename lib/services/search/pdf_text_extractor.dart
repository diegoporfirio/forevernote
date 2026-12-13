import 'dart:typed_data';

import 'package:image/image.dart' as img;
import 'package:pdfrx/pdfrx.dart';

import 'ocr_service.dart';

class PdfExtractionResult {
  const PdfExtractionResult({
    required this.text,
    required this.pageCount,
    required this.usedOcr,
  });

  final String text;
  final int pageCount;
  final bool usedOcr;
}

/// Extracts the text layer from a PDF and optionally OCRs scanned pages.
class PdfTextExtractor {
  PdfTextExtractor({
    required this.ocr,
    this.maxPages = 200,
    this.maxOcrPages = 10,
  });

  final OcrService ocr;
  final int maxPages;
  final int maxOcrPages;

  Future<PdfExtractionResult> extract(Uint8List bytes) async {
    final document = await PdfDocument.openData(bytes);
    try {
      final buffer = StringBuffer();
      final pages = document.pages.take(maxPages).toList();
      var ocrPages = 0;
      var usedOcr = false;

      for (final page in pages) {
        final raw = await page.loadText();
        final text = raw?.fullText.trim() ?? '';
        if (text.isNotEmpty) {
          buffer.writeln(text);
          continue;
        }
        if (ocrPages >= maxOcrPages) {
          continue;
        }
        final rendered = await page.render(
          fullWidth: page.width * 2,
          fullHeight: page.height * 2,
        );
        if (rendered == null) {
          continue;
        }
        try {
          final image = img.Image.fromBytes(
            width: rendered.width,
            height: rendered.height,
            bytes: rendered.pixels.buffer,
            numChannels: 4,
            order: img.ChannelOrder.bgra,
          );
          final png = Uint8List.fromList(img.encodePng(image));
          final recognized = await ocr.recognize(png);
          if (recognized != null && recognized.trim().isNotEmpty) {
            buffer.writeln(recognized.trim());
            usedOcr = true;
            ocrPages++;
          }
        } finally {
          rendered.dispose();
        }
      }

      return PdfExtractionResult(
        text: normalizeExtractedText(buffer.toString()),
        pageCount: document.pages.length,
        usedOcr: usedOcr,
      );
    } finally {
      await document.dispose();
    }
  }
}

String normalizeExtractedText(String value) {
  return value
      .replaceAll(RegExp(r'[ \t]+'), ' ')
      .replaceAll(RegExp(r'\n{3,}'), '\n\n')
      .trim();
}
