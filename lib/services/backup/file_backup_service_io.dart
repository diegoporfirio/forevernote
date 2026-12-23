import 'dart:io';

import 'package:file_selector/file_selector.dart';
import 'package:flutter/foundation.dart';
import 'package:path/path.dart' as p;

import '../../core/safe_file_name.dart';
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
  }) {
    return saveStream(
      folder: folder,
      fileName: fileName,
      bytes: Stream<List<int>>.value(bytes),
      bookmark: bookmark,
    );
  }

  /// Writes [bytes] to a temporary file incrementally and atomically renames it
  /// to [fileName], so streaming backups do not buffer the whole file first.
  Future<String> saveStream({
    required String folder,
    required String fileName,
    required Stream<List<int>> bytes,
    String? bookmark,
  }) async {
    final access = await const FolderBookmarkService().startAccess(bookmark);
    final targetFolder = access?.path ?? folder;
    final file = File(p.join(targetFolder, safeAttachmentFileName(fileName)));
    // Unique temp name: a fixed `.tmp` name made concurrent same-name saves
    // collide on the same path and could publish a torn file.
    final temp = File(
      '${file.path}.${DateTime.now().microsecondsSinceEpoch}.tmp',
    );
    RandomAccessFile? output;
    try {
      output = await temp.open(mode: FileMode.write);
      await for (final chunk in bytes) {
        if (chunk.isNotEmpty) {
          await output.writeFrom(chunk);
        }
      }
      // Flush buffered bytes to the OS before the atomic rename so a crash
      // cannot publish a zero/torn file under the final backup name.
      await output.flush();
      await output.close();
      output = null;
      await temp.rename(file.path);
    } catch (_) {
      try {
        await output?.close();
      } catch (_) {
        // The temporary file is deleted below even if closing it fails.
      }
      try {
        if (await temp.exists()) {
          await temp.delete();
        }
      } catch (_) {
        // Preserve the original write/rename failure.
      }
      rethrow;
    } finally {
      await access?.release();
    }
    return file.path;
  }
}
