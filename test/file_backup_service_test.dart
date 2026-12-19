import 'dart:io';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:forevernote/services/backup/file_backup_service.dart';

void main() {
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
}
