import 'dart:typed_data';

/// Folder backups are not available in the browser.
class FileBackupService {
  const FileBackupService();

  bool get supportsFolder => false;

  Future<String?> chooseFolder() async => null;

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

  Future<String> saveStream({
    required String folder,
    required String fileName,
    required Stream<List<int>> bytes,
    String? bookmark,
  }) async {
    throw UnsupportedError('Folder backups are not available on the web.');
  }
}
