import '../../data/app_database.dart';
import 'ocr_service.dart';
import 'pdf_text_extractor.dart';

class AttachmentExtraction {
  const AttachmentExtraction({
    required this.text,
    required this.status,
    required this.source,
  });

  final String text;
  final String status;
  final String source;
}

abstract class AttachmentExtractor {
  Future<AttachmentExtraction> extract(Attachment attachment);
}

/// Chooses PDF text extraction or image OCR based on the attachment type.
class AttachmentTextExtractor implements AttachmentExtractor {
  AttachmentTextExtractor({required this.pdf, required this.ocr});

  final PdfTextExtractor pdf;
  final OcrService ocr;

  static const int maxStoredChars = 200000;

  @override
  Future<AttachmentExtraction> extract(Attachment attachment) async {
    final name = attachment.name.toLowerCase();
    final mime = attachment.mimeType.toLowerCase();

    if (mime == 'application/pdf' || name.endsWith('.pdf')) {
      try {
        final result = await pdf.extract(attachment.bytes);
        return AttachmentExtraction(
          text: _limit(result.text),
          status: result.text.trim().isEmpty ? 'unsupported' : 'done',
          source: result.usedOcr ? 'pdf+ocr' : 'pdf',
        );
      } on Object {
        return const AttachmentExtraction(
          text: '',
          status: 'failed',
          source: 'pdf',
        );
      }
    }

    if (mime.startsWith('image/') ||
        RegExp(r'\.(png|jpe?g|webp|gif|bmp|heic|heif|tiff?)$').hasMatch(name)) {
      try {
        final text = await ocr.recognize(attachment.bytes);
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

    return const AttachmentExtraction(
      text: '',
      status: 'unsupported',
      source: 'none',
    );
  }

  String _limit(String value) {
    final text = normalizeExtractedText(value);
    return text.length <= maxStoredChars
        ? text
        : text.substring(0, maxStoredChars);
  }
}
