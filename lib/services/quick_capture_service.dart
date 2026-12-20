import 'dart:convert';

import 'package:flutter/services.dart';

import '../core/app_config.dart';
import '../l10n/app_strings.dart';
import '../data/app_database.dart';
import 'web_clipper_service.dart';

class QuickCapturePayload {
  const QuickCapturePayload({required this.text, this.title, this.url});

  final String text;
  final String? title;
  final String? url;
}

/// Hard cap for externally supplied capture text (deep links and share
/// intents can carry arbitrary amounts of text from other apps).
const int maxQuickCaptureTextLength = 100000;

/// Parses capture payloads passed by the browser extension or a URL scheme.
///
/// The web path only accepts the extension's `capture*` parameters: generic
/// `text/title/url` aliases on an https URL would let any link to the app
/// origin inject a note. The `forevernote://capture` scheme keeps the
/// legacy aliases for compatibility with existing share shortcuts.
QuickCapturePayload? parseQuickCaptureUri(Uri uri) {
  final params = uri.queryParameters;
  final isCaptureScheme = uri.scheme == 'forevernote' && uri.host == 'capture';
  final text =
      params['captureText'] ?? (isCaptureScheme ? params['text'] : null) ?? '';
  final title =
      params['captureTitle'] ?? (isCaptureScheme ? params['title'] : null);
  final url = params['captureUrl'] ?? (isCaptureScheme ? params['url'] : null);
  if (text.length > maxQuickCaptureTextLength) {
    return null;
  }
  if (text.trim().isEmpty && (url == null || url.trim().isEmpty)) {
    return null;
  }
  return QuickCapturePayload(
    text: text,
    title: title?.trim().isEmpty == true ? null : title?.trim(),
    url: url?.trim().isEmpty == true ? null : url?.trim(),
  );
}

/// Creates notes from shared text, selected text, URLs, or quick capture.
class QuickCaptureService {
  QuickCaptureService(this._database, this._webClipper);

  final AppDatabase _database;
  final WebClipperService _webClipper;

  Future<int> capture({
    required String text,
    String? title,
    String? url,
    int? notebookId,
  }) async {
    final trimmed = text.trim();
    final trimmedText = trimmed.length > maxQuickCaptureTextLength
        ? trimmed.substring(0, maxQuickCaptureTextLength)
        : trimmed;
    final trimmedUrl = url?.trim();
    final candidateUrl = _firstHttpUrl(trimmedUrl, trimmedText);
    final textIsOnlyUrl =
        trimmedText.isNotEmpty &&
        _firstHttpUrl(null, trimmedText) != null &&
        trimmedText.split(RegExp(r'\s+')).length == 1;
    if (candidateUrl != null &&
        (trimmedText.isEmpty || textIsOnlyUrl) &&
        _webClipper.canClipExternalPages) {
      try {
        final page = await _webClipper.clip(candidateUrl);
        return await _database.createNote(
          notebookId: notebookId,
          title: page.title,
          content: page.deltaJson,
        );
      } catch (_) {
        // Fall back to a plain capture note with the link.
      }
    }
    final resolvedTitle = _deriveTitle(
      title: title,
      text: trimmedText,
      url: candidateUrl,
    );
    final buffer = StringBuffer();
    if (trimmedText.isNotEmpty) {
      buffer.write(trimmedText);
      if (!trimmedText.endsWith('\n')) {
        buffer.write('\n');
      }
    }
    if (candidateUrl != null && !trimmedText.contains(candidateUrl)) {
      buffer.write('\n${AppStrings.tr('Fonte')}: $candidateUrl\n');
    }
    final delta = <Map<String, dynamic>>[
      {'insert': buffer.toString().isEmpty ? '\n' : buffer.toString()},
    ];
    if (candidateUrl != null && trimmedText.contains(candidateUrl)) {
      delta.add({'insert': '\n'});
    }
    return _database.createNote(
      notebookId: notebookId,
      title: resolvedTitle,
      content: jsonEncode(delta),
    );
  }

  static String? _firstHttpUrl(String? explicit, String text) {
    final candidates = <String?>[explicit, ...text.split(RegExp(r'\s+'))];
    for (final value in candidates) {
      final trimmed = value?.trim() ?? '';
      if (trimmed.isEmpty) {
        continue;
      }
      final uri = Uri.tryParse(trimmed);
      if (uri != null &&
          (uri.scheme == 'http' || uri.scheme == 'https') &&
          uri.host.isNotEmpty) {
        return uri.toString();
      }
    }
    return null;
  }

  static String _deriveTitle({
    String? title,
    required String text,
    String? url,
  }) {
    final explicit = title?.trim() ?? '';
    if (explicit.isNotEmpty) {
      return explicit.length > 120 ? explicit.substring(0, 120) : explicit;
    }
    final firstLine = text
        .split('\n')
        .map((line) => line.trim())
        .firstWhere((line) => line.isNotEmpty, orElse: () => '');
    if (firstLine.isNotEmpty) {
      final asUri = Uri.tryParse(firstLine);
      if (asUri != null &&
          (asUri.scheme == 'http' || asUri.scheme == 'https') &&
          asUri.host.isNotEmpty &&
          !firstLine.contains(RegExp(r'\s'))) {
        return asUri.host;
      }
      return firstLine.length > 80 ? firstLine.substring(0, 80) : firstLine;
    }
    if (url != null) {
      final host = Uri.tryParse(url)?.host;
      if (host != null && host.isNotEmpty) {
        return host;
      }
    }
    return AppStrings.tr('Captura rápida');
  }
}

class ShareTargetBridge {
  const ShareTargetBridge._();

  static const MethodChannel channel = MethodChannel(
    'forevernote/share_target',
  );

  static Future<String?> getSharedText() async {
    try {
      return await channel.invokeMethod<String>('getSharedText');
    } on MissingPluginException {
      return null;
    } on PlatformException {
      return null;
    }
  }

  static void setHandler(Future<void> Function(String text)? handler) {
    channel.setMethodCallHandler((call) async {
      if (call.method == 'onSharedText' && handler != null) {
        final text = call.arguments?.toString();
        if (text != null && text.trim().isNotEmpty) {
          await handler(text);
        }
      }
    });
  }
}

String quickCaptureFileName(DateTime time) =>
    '${AppConfig.backupFilePrefix}-capture-${time.millisecondsSinceEpoch}.txt';
