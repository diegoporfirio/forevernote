import 'dart:math';
import 'dart:typed_data';

import 'package:image/image.dart' as img;
import 'package:pdfrx/pdfrx.dart';

import 'ocr_service.dart';
import 'page_start.dart';

class PdfExtractionResult {
  const PdfExtractionResult({
    required this.text,
    required this.pageCount,
    required this.usedOcr,
    this.pageStarts = const [],
  });

  final String text;
  final int pageCount;
  final bool usedOcr;
  final List<PageStart> pageStarts;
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
      final pageStarts = <PageStart>[];
      final pages = document.pages.take(maxPages).toList();
      var ocrPages = 0;
      var usedOcr = false;
      Object? lastOcrError;
      StackTrace? lastOcrStack;

      for (var index = 0; index < pages.length; index++) {
        final page = pages[index];
        final pageNumber = index + 1;
        final raw = await page.loadText();
        var pageText = raw?.fullText.trim() ?? '';
        if (pageText.isEmpty && ocrPages < maxOcrPages) {
          // Cap the rasterized pixel count: a small crafted PDF page must
          // not expand into hundreds of megabytes of pixels during OCR.
          const maxPixels = 12000000;
          final pagePixels = page.width * page.height;
          var scale = pagePixels * 4 > maxPixels
              ? sqrt(maxPixels / pagePixels)
              : 2.0;
          // Clamp both dimensions with one scale factor so the page aspect
          // ratio is preserved for long receipts / unusual page sizes.
          const maxDimension = 4000.0;
          if (page.width * scale > maxDimension) {
            scale = maxDimension / page.width;
          }
          if (page.height * scale > maxDimension) {
            scale = maxDimension / page.height;
          }
          final rendered = await page.render(
            fullWidth: (page.width * scale).clamp(1.0, maxDimension),
            fullHeight: (page.height * scale).clamp(1.0, maxDimension),
          );
          if (rendered != null) {
            try {
              final image = img.Image.fromBytes(
                width: rendered.width,
                height: rendered.height,
                bytes: rendered.pixels.buffer,
                numChannels: 4,
                order: img.ChannelOrder.bgra,
              );
              final png = Uint8List.fromList(img.encodePng(image));
              ocrPages++;
              try {
                final recognized = await ocr.recognize(png);
                if (recognized != null && recognized.trim().isNotEmpty) {
                  pageText = recognized.trim();
                  usedOcr = true;
                }
              } on Object catch (error, stackTrace) {
                lastOcrError = error;
                lastOcrStack = stackTrace;
              }
            } finally {
              rendered.dispose();
            }
          }
        }

        final normalized = normalizeExtractedText(pageText);
        if (normalized.isEmpty) {
          continue;
        }
        pageStarts.add(PageStart(page: pageNumber, offset: buffer.length));
        buffer.write(normalized);
        buffer.write('\n\n');
      }

      if (buffer.isEmpty && lastOcrError != null) {
        Error.throwWithStackTrace(lastOcrError, lastOcrStack!);
      }

      var text = buffer.toString();
      final leading = text.length - text.trimLeft().length;
      if (leading > 0) {
        text = text.substring(leading);
        for (var index = 0; index < pageStarts.length; index++) {
          final start = pageStarts[index];
          pageStarts[index] = PageStart(
            page: start.page,
            offset: start.offset > leading ? start.offset - leading : 0,
          );
        }
      }
      text = text.trimRight();

      return PdfExtractionResult(
        text: text,
        pageCount: document.pages.length,
        usedOcr: usedOcr,
        pageStarts: pageStarts,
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
