import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:forevernote/services/backup/file_backup_service.dart';
import 'package:forevernote/services/backup/folder_bookmark_service.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  const channel = MethodChannel('forevernote/folder_bookmark');
  final messenger =
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;

  tearDown(() {
    debugDefaultTargetPlatformOverride = null;
    messenger.setMockMethodCallHandler(channel, null);
  });

  test('saves an encrypted backup to the chosen folder', () async {
    final directory = await Directory.systemTemp.createTemp(
      'forevernote-file-backup-',
    );
    addTearDown(() => directory.delete(recursive: true));

    final service = const FileBackupService();
    final path = await service.save(
      folder: directory.path,
      fileName: 'backup.fnec',
      bytes: Uint8List.fromList([1, 2, 3, 4]),
    );

    expect(path, endsWith('backup.fnec'));
    expect(await File(path).readAsBytes(), [1, 2, 3, 4]);
    expect(await File('$path.tmp').exists(), isFalse);
    expect(directory.listSync().map((entry) => entry.path), [path]);
  });

  test(
    'creates, resolves, and releases a macOS security-scoped bookmark',
    () async {
      debugDefaultTargetPlatformOverride = TargetPlatform.macOS;
      final directory = await Directory.systemTemp.createTemp(
        'forevernote-bookmark-',
      );
      addTearDown(() => directory.delete(recursive: true));
      var stopped = false;
      messenger.setMockMethodCallHandler(channel, (call) async {
        switch (call.method) {
          case 'createBookmark':
            expect((call.arguments as Map)['path'], directory.path);
            return 'Ym9va21hcms=';
          case 'startAccess':
            expect((call.arguments as Map)['bookmark'], 'Ym9va21hcms=');
            return directory.path;
          case 'stopAccess':
            stopped = true;
            expect((call.arguments as Map)['bookmark'], 'Ym9va21hcms=');
            return null;
        }
        return null;
      });

      const bookmarks = FolderBookmarkService();
      expect(await bookmarks.createBookmark(directory.path), 'Ym9va21hcms=');
      final access = await bookmarks.startAccess('Ym9va21hcms=');
      expect(access?.path, directory.path);
      await access?.release();
      expect(stopped, isTrue);

      final path = await const FileBackupService().save(
        folder: '/nonexistent-fallback',
        fileName: 'backup.fnec',
        bytes: Uint8List.fromList([5, 6]),
        bookmark: 'Ym9va21hcms=',
      );
      expect(path, endsWith('backup.fnec'));
      expect(await File(path).readAsBytes(), [5, 6]);
    },
  );

  test('macOS runner implements security-scoped bookmark channel', () {
    final swift = File('macos/Runner/MainFlutterWindow.swift')
        .readAsStringSync();
    expect(swift, contains('forevernote/folder_bookmark'));
    expect(swift, contains('.withSecurityScope'));
    expect(swift, contains('startAccessingSecurityScopedResource'));
    expect(swift, contains('stopAccessingSecurityScopedResource'));
    expect(swift, contains('case "createBookmark"'));
  });
}
