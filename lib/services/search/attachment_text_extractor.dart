import 'dart:typed_data';

import '../../core/text_decoding.dart';
import '../../core/text_truncation.dart';
import '../../data/app_database.dart';
import '../docx_service.dart';
import 'ocr_service.dart';
import 'page_start.dart';
import 'pdf_text_extractor.dart';

class AttachmentExtraction {
  const AttachmentExtraction({
    required this.text,
    required this.status,
    required this.source,
    this.pageStarts = const [],
  });

  final String text;
  final String status;
  final String source;
  final List<PageStart> pageStarts;
}

abstract class AttachmentExtractor {
  Future<AttachmentExtraction> extract(Attachment attachment);

  Future<AttachmentExtraction> extractImage(Uint8List imageBytes);
}

/// Chooses PDF text extraction, image OCR, or plain-text decoding based on the
/// attachment type.
class AttachmentTextExtractor implements AttachmentExtractor {
  AttachmentTextExtractor({required this.pdf, required this.ocr});

  final PdfTextExtractor pdf;
  final OcrService ocr;

  static const int maxStoredChars = 200000;

  static final RegExp _imageExtensions = RegExp(
    r'\.(png|jpe?g|webp|gif|bmp|heic|heif|tiff?)$',
  );
  static final RegExp _textExtensions = RegExp(
    r'\.(txt|md|markdown|csv|tsv|json|xml|yaml|yml|log)$',
  );

  @override
  Future<AttachmentExtraction> extract(Attachment attachment) async {
    final name = attachment.name.toLowerCase();
    final mime = attachment.mimeType.toLowerCase();

    if (mime == 'application/pdf' || name.endsWith('.pdf')) {
      try {
        final result = await pdf.extract(attachment.bytes);
        final text = _limit(result.text);
        return AttachmentExtraction(
          text: text,
          status: text.trim().isEmpty ? 'unsupported' : 'done',
          source: result.usedOcr ? 'pdf+ocr' : 'pdf',
          pageStarts: result.pageStarts
              .where((start) => start.offset < text.length)
              .toList(growable: false),
        );
      } on Object {
        return const AttachmentExtraction(
          text: '',
          status: 'failed',
          source: 'pdf',
        );
      }
    }

    if (mime.startsWith('image/') || _imageExtensions.hasMatch(name)) {
      return extractImage(attachment.bytes);
    }

    if (mime.startsWith('text/') ||
        mime == 'application/json' ||
        mime == 'application/xml' ||
        _textExtensions.hasMatch(name)) {
      return _extractText(attachment.bytes);
    }

    if (DocxService.isDocx(mimeType: mime, name: name)) {
      try {
        final text = _limit(const DocxService().extractText(attachment.bytes));
        return AttachmentExtraction(
          text: text,
          status: text.trim().isEmpty ? 'unsupported' : 'done',
          source: 'docx',
        );
      } on Object {
        return const AttachmentExtraction(
          text: '',
          status: 'failed',
          source: 'docx',
        );
      }
    }

    return const AttachmentExtraction(
      text: '',
      status: 'unsupported',
      source: 'none',
    );
  }

  AttachmentExtraction _extractText(Uint8List bytes) {
    if (bytes.isEmpty) {
      return const AttachmentExtraction(
        text: '',
        status: 'unsupported',
        source: 'text',
      );
    }
    final decoded = decodeTextBytes(bytes);
    final text = _limit(decoded);
    if (text.trim().isEmpty) {
      return const AttachmentExtraction(
        text: '',
        status: 'unsupported',
        source: 'text',
      );
    }
    return AttachmentExtraction(text: text, status: 'done', source: 'text');
  }

  @override
  Future<AttachmentExtraction> extractImage(Uint8List imageBytes) async {
    try {
      final text = await ocr.recognize(imageBytes);
      if (text == null || text.trim().isEmpty) {
        return const AttachmentExtraction(
          text: '',
          status: 'unsupported',
          source: 'ocr',
        );
      }
      return AttachmentExtraction(
        text: _limit(normalizeExtractedText(text)),
        status: 'done',
        source: 'ocr',
      );
    } on Object {
      return const AttachmentExtraction(
        text: '',
        status: 'failed',
        source: 'ocr',
      );
    }
  }

  String _limit(String value) {
    final text = normalizeExtractedText(value);
    return truncateText(text, maxStoredChars);
  }
}
