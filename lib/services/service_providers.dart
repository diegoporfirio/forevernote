import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../providers.dart';
import 'attachment_service.dart';
import 'enex_importer.dart';
import 'html_service.dart';
import 'pdf_service.dart';
import 'share_service.dart';
import 'markdown_service.dart';

final attachmentServiceProvider = Provider<AttachmentService>((ref) {
  return AttachmentService(ref.watch(databaseProvider));
});

final enexImporterProvider = Provider<EnexImporter>((ref) {
  return EnexImporter(ref.watch(databaseProvider));
});

final markdownServiceProvider = Provider<MarkdownService>((ref) {
  return const MarkdownService();
});

final htmlServiceProvider = Provider<HtmlService>((ref) {
  return const HtmlService();
});

final pdfServiceProvider = Provider<PdfService>((ref) {
  return const PdfService();
});

final shareServiceProvider = Provider<ShareService>((ref) {
  return const ShareService(SharePlusGateway());
});
