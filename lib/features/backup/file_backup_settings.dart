import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../providers.dart';
import '../../services/backup/file_backup_service.dart';

class FileBackupSettings {
  const FileBackupSettings({this.folder, this.auto = false, this.lastBackupAt});

  final String? folder;
  final bool auto;
  final DateTime? lastBackupAt;

  bool get hasFolder => folder != null && folder!.trim().isNotEmpty;
}

bool shouldRunAutoBackup({
  required bool auto,
  required String? folder,
  required DateTime? lastBackupAt,
  required DateTime now,
  Duration interval = const Duration(hours: 24),
}) {
  if (!auto || folder == null || folder.trim().isEmpty) {
    return false;
  }
  if (lastBackupAt == null) {
    return true;
  }
  return now.difference(lastBackupAt) >= interval;
}

final fileBackupServiceProvider = Provider<FileBackupService>((ref) {
  return const FileBackupService();
});

final fileBackupSettingsProvider =
    AsyncNotifierProvider<FileBackupSettingsController, FileBackupSettings>(
      FileBackupSettingsController.new,
    );

class FileBackupSettingsController extends AsyncNotifier<FileBackupSettings> {
  static const String _folderKey = 'backupFolderPath';
  static const String _autoKey = 'backupFolderAuto';
  static const String _lastBackupKey = 'lastFileBackupAt';

  @override
  Future<FileBackupSettings> build() async {
    final database = ref.read(databaseProvider);
    final folder = await database.getSetting(_folderKey);
    final auto = await database.getSetting(_autoKey);
    final last = await database.getSetting(_lastBackupKey);
    return FileBackupSettings(
      folder: folder == null || folder.isEmpty ? null : folder,
      auto: auto == 'true',
      lastBackupAt: last == null ? null : DateTime.tryParse(last),
    );
  }

  Future<void> setFolder(String? folder) async {
    final database = ref.read(databaseProvider);
    await database.setSetting(_folderKey, folder ?? '');
    final current = state.value ?? const FileBackupSettings();
    state = AsyncData(
      FileBackupSettings(
        folder: folder,
        auto: current.auto,
        lastBackupAt: current.lastBackupAt,
      ),
    );
  }

  Future<void> setAuto(bool auto) async {
    final database = ref.read(databaseProvider);
    await database.setSetting(_autoKey, auto ? 'true' : 'false');
    final current = state.value ?? const FileBackupSettings();
    state = AsyncData(
      FileBackupSettings(
        folder: current.folder,
        auto: auto,
        lastBackupAt: current.lastBackupAt,
      ),
    );
  }

  Future<void> markBackup(DateTime at) async {
    final database = ref.read(databaseProvider);
    await database.setSetting(_lastBackupKey, at.toUtc().toIso8601String());
    final current = state.value ?? const FileBackupSettings();
    state = AsyncData(
      FileBackupSettings(
        folder: current.folder,
        auto: current.auto,
        lastBackupAt: at,
      ),
    );
  }
}
