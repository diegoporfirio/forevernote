import 'dart:typed_data';
import 'dart:ui' show Rect;

import 'package:share_plus/share_plus.dart';

import '../core/safe_file_name.dart';
import '../l10n/app_strings.dart';

class ShareFileData {
  const ShareFileData({
    required this.name,
    required this.bytes,
    required this.mimeType,
  });

  final String name;
  final Uint8List bytes;
  final String mimeType;
}

abstract class ShareGateway {
  Future<void> shareText({
    required String text,
    String? subject,
    Rect? sharePositionOrigin,
  });

  Future<void> shareFiles({
    required List<ShareFileData> files,
    String? text,
    String? subject,
    Rect? sharePositionOrigin,
  });
}

class SharePlusGateway implements ShareGateway {
  const SharePlusGateway();

  @override
  Future<void> shareText({
    required String text,
    String? subject,
    Rect? sharePositionOrigin,
  }) async {
    await SharePlus.instance.share(
      ShareParams(
        text: text,
        subject: subject,
        sharePositionOrigin: sharePositionOrigin,
      ),
    );
  }

  @override
  Future<void> shareFiles({
    required List<ShareFileData> files,
    String? text,
    String? subject,
    Rect? sharePositionOrigin,
  }) async {
    await SharePlus.instance.share(
      ShareParams(
        files: files
            .map(
              (file) => XFile.fromData(
                file.bytes,
                mimeType: file.mimeType,
                // Attachment names may come from untrusted backups/imports;
                // never hand a path-bearing name to the share sheet.
                name: safeAttachmentFileName(file.name),
              ),
            )
            .toList(),
        fileNameOverrides: files
            .map((file) => safeAttachmentFileName(file.name))
            .toList(),
        text: text,
        subject: subject,
        sharePositionOrigin: sharePositionOrigin,
      ),
    );
  }
}

class ShareService {
  const ShareService(this.gateway);

  final ShareGateway gateway;

  String buildText({required String title, required String body}) {
    final cleanTitle = title.trim();
    final cleanBody = body.trim();
    return [
      if (cleanTitle.isNotEmpty) cleanTitle,
      if (cleanBody.isNotEmpty) cleanBody,
    ].join('\n\n');
  }

  Future<void> shareFile({
    required ShareFileData file,
    String? title,
    String? text,
    Rect? sharePositionOrigin,
  }) async {
    final cleanTitle = title?.trim();
    await gateway.shareFiles(
      files: [file],
      text: text,
      subject: cleanTitle == null || cleanTitle.isEmpty ? null : cleanTitle,
      sharePositionOrigin: sharePositionOrigin,
    );
  }

  Future<void> shareNote({
    required String title,
    required String body,
    Rect? sharePositionOrigin,
  }) async {
    final text = buildText(title: title, body: body);
    if (text.isEmpty) {
      throw FormatException(AppStrings.tr('A nota está vazia.'));
    }
    await gateway.shareText(
      text: text,
      subject: title.trim().isEmpty ? null : title.trim(),
      sharePositionOrigin: sharePositionOrigin,
    );
  }
}
