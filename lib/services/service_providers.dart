import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:http/http.dart' as http;

import '../data/app_database.dart';
import '../providers.dart';
import 'attachment_service.dart';
import 'docx_service.dart';
import 'enex_importer.dart';
import 'html_service.dart';
import 'pdf_service.dart';
import 'share_service.dart';
import 'web_clipper_service.dart';
import 'backup/selective_export_service.dart';
import 'quick_capture_service.dart';
import 'maintenance/storage_manager.dart';
import 'external_image_service.dart';
import 'reminders/local_notification_scheduler.dart';
import 'reminders/reminder_scheduler.dart';
import 'reminders/reminder_service.dart';
import 'security/snippet_crypto.dart';
import 'search/attachment_text_extractor.dart';
import 'search/apple_vision_ocr_service.dart';
import 'search/ocr_service.dart';
import 'search/windows_ocr_service.dart';
import 'search/pdf_text_extractor.dart';
import 'search/search_index_service.dart';
import 'markdown_service.dart';

final ocrServiceProvider = Provider<OcrService>((ref) {
  if (!kIsWeb &&
      (defaultTargetPlatform == TargetPlatform.macOS ||
          defaultTargetPlatform == TargetPlatform.iOS)) {
    return const AppleVisionOcrService();
  }
  if (!kIsWeb && defaultTargetPlatform == TargetPlatform.windows) {
    return const WindowsOcrService();
  }
  return const TesseractOcrService();
});

final pdfTextExtractorProvider = Provider<PdfTextExtractor>((ref) {
  return PdfTextExtractor(ocr: ref.watch(ocrServiceProvider));
});

final attachmentTextExtractorProvider = Provider<AttachmentTextExtractor>((
  ref,
) {
  return AttachmentTextExtractor(
    pdf: ref.watch(pdfTextExtractorProvider),
    ocr: ref.watch(ocrServiceProvider),
  );
});

final searchIndexServiceProvider = Provider<SearchIndexService>((ref) {
  return SearchIndexService(
    database: ref.watch(databaseProvider),
    extractor: ref.watch(attachmentTextExtractorProvider),
  );
});

final searchReadyProvider = FutureProvider<void>((ref) async {
  final service = ref.watch(searchIndexServiceProvider);
  await service.initialize();
  unawaited(service.syncIndex());
});

final attachmentServiceProvider = Provider<AttachmentService>((ref) {
  return AttachmentService(
    ref.watch(databaseProvider),
    searchIndex: ref.watch(searchIndexServiceProvider),
  );
});

final enexImporterProvider = Provider<EnexImporter>((ref) {
  return EnexImporter(
    ref.watch(databaseProvider),
    searchIndex: ref.watch(searchIndexServiceProvider),
  );
});

final markdownServiceProvider = Provider<MarkdownService>((ref) {
  return const MarkdownService();
});

final htmlServiceProvider = Provider<HtmlService>((ref) {
  return const HtmlService();
});

final docxServiceProvider = Provider<DocxService>((ref) {
  return const DocxService();
});

final pdfServiceProvider = Provider<PdfService>((ref) {
  return const PdfService();
});

final shareServiceProvider = Provider<ShareService>((ref) {
  return const ShareService(SharePlusGateway());
});

final webClipperServiceProvider = Provider<WebClipperService>((ref) {
  final client = http.Client();
  ref.onDispose(client.close);
  return WebClipperService(
    client: client,
    htmlService: ref.watch(htmlServiceProvider),
  );
});

final reminderSchedulerProvider = Provider<ReminderScheduler>((ref) {
  return LocalNotificationReminderScheduler();
});

final habitReminderSchedulerProvider = Provider<HabitReminderScheduler>((ref) {
  final scheduler = ref.watch(reminderSchedulerProvider);
  if (scheduler is HabitReminderScheduler) {
    return scheduler as HabitReminderScheduler;
  }
  return const NoopHabitReminderScheduler();
});

final snippetCryptoProvider = Provider<SnippetCrypto>((ref) {
  return SnippetCrypto();
});

final externalImageServiceProvider = Provider<ExternalImageService>((ref) {
  final client = http.Client();
  ref.onDispose(client.close);
  return ExternalImageService(client: client);
});

final selectiveExportServiceProvider = Provider<SelectiveExportService>((ref) {
  return SelectiveExportService(ref.watch(databaseProvider));
});

final storageManagerProvider = Provider<StorageManager>((ref) {
  return StorageManager(ref.watch(databaseProvider));
});

final quickCaptureServiceProvider = Provider<QuickCaptureService>((ref) {
  return QuickCaptureService(
    ref.watch(databaseProvider),
    ref.watch(webClipperServiceProvider),
  );
});

final allRemindersProvider = StreamProvider<List<Reminder>>((ref) {
  return ref.watch(databaseProvider).watchAllReminders();
});

final reminderServiceProvider = Provider<ReminderService>((ref) {
  return ReminderService(
    database: ref.watch(databaseProvider),
    scheduler: ref.watch(reminderSchedulerProvider),
  );
});
