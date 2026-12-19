import 'dart:io';

import 'package:file_selector/file_selector.dart';
import 'package:flutter/foundation.dart';
import 'package:path/path.dart' as p;

import '../../l10n/app_strings.dart';
import 'folder_bookmark_service.dart';

/// Saves encrypted backups to a user-chosen folder (for example, a Google
/// Drive or OneDrive folder synced by the desktop client).
class FileBackupService {
  const FileBackupService();

  bool get supportsFolder =>
      defaultTargetPlatform == TargetPlatform.macOS ||
      defaultTargetPlatform == TargetPlatform.windows ||
      defaultTargetPlatform == TargetPlatform.linux;

  Future<String?> chooseFolder() {
    return getDirectoryPath(confirmButtonText: AppStrings.tr('Escolher pasta'));
  }

  Future<String> save({
    required String folder,
    required String fileName,
    required Uint8List bytes,
    String? bookmark,
  }) async {
    final access = await const FolderBookmarkService().startAccess(bookmark);
    final targetFolder = access?.path ?? folder;
    final file = File(p.join(targetFolder, fileName));
    final temp = File('${file.path}.tmp');
    try {
      await temp.writeAsBytes(bytes, flush: true);
      await temp.rename(file.path);
    } catch (_) {
      if (await temp.exists()) {
        await temp.delete();
      }
      rethrow;
    } finally {
      await access?.release();
    }
    return file.path;
  }
}
