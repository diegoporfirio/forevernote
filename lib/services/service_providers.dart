import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:http/http.dart' as http;

import '../providers.dart';
import 'attachment_service.dart';
import 'enex_importer.dart';
import 'html_service.dart';
import 'pdf_service.dart';
import 'share_service.dart';
import 'web_clipper_service.dart';
import 'reminders/local_notification_scheduler.dart';
import 'reminders/reminder_scheduler.dart';
import 'reminders/reminder_service.dart';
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

final reminderServiceProvider = Provider<ReminderService>((ref) {
  return ReminderService(
    database: ref.watch(databaseProvider),
    scheduler: ref.watch(reminderSchedulerProvider),
  );
});
