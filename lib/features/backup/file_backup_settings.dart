import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../providers.dart';
import '../../services/backup/file_backup_service.dart';

class FileBackupSettings {
  const FileBackupSettings({
    this.folder,
    this.auto = false,
    this.lastBackupAt,
    this.bookmark,
    this.lastError,
  });

  final String? folder;
  final bool auto;
  final DateTime? lastBackupAt;
  final String? bookmark;
  final String? lastError;

  FileBackupSettings copyWith({
    String? folder,
    bool? auto,
    DateTime? lastBackupAt,
    String? bookmark,
    String? lastError,
    bool clearFolder = false,
    bool clearBookmark = false,
    bool clearLastError = false,
  }) {
    return FileBackupSettings(
      folder: clearFolder ? null : (folder ?? this.folder),
      auto: auto ?? this.auto,
      lastBackupAt: lastBackupAt ?? this.lastBackupAt,
      bookmark: clearBookmark ? null : (bookmark ?? this.bookmark),
      lastError: clearLastError ? null : (lastError ?? this.lastError),
    );
  }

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
  static const String _bookmarkKey = 'backupFolderBookmark';
  static const String _lastErrorKey = 'backupFolderLastError';

  @override
  Future<FileBackupSettings> build() async {
    // Watch so the settings reload when the bootstrap swaps in a fresh
    // database instance after unlock (a one-shot read that raced the
    // lock-time close would otherwise stick on the fallback forever).
    final database = ref.watch(databaseProvider);
    final folder = await database.getSetting(_folderKey);
    final auto = await database.getSetting(_autoKey);
    final last = await database.getSetting(_lastBackupKey);
    final bookmark = await database.getSetting(_bookmarkKey);
    final lastError = await database.getSetting(_lastErrorKey);
    return FileBackupSettings(
      folder: folder == null || folder.isEmpty ? null : folder,
      auto: auto == 'true',
      lastBackupAt: last == null ? null : DateTime.tryParse(last),
      bookmark: bookmark == null || bookmark.isEmpty ? null : bookmark,
      lastError: lastError == null || lastError.isEmpty ? null : lastError,
    );
  }

  Future<void> _writeSetting(String key, String value) {
    final database = ref.read(databaseProvider);
    return database.runInternalWrite(() => database.setSetting(key, value));
  }

  Future<void> setFolder(String? folder, {String? bookmark}) async {
    await _writeSetting(_folderKey, folder ?? '');
    await _writeSetting(_bookmarkKey, bookmark ?? '');
    await _writeSetting(_lastErrorKey, '');
    final current = state.value ?? const FileBackupSettings();
    state = AsyncData(
      FileBackupSettings(
        folder: folder,
        auto: current.auto,
        lastBackupAt: current.lastBackupAt,
        bookmark: bookmark,
      ),
    );
  }

  Future<void> setAuto(bool auto) async {
    await _writeSetting(_autoKey, auto ? 'true' : 'false');
    final current = state.value ?? const FileBackupSettings();
    state = AsyncData(
      FileBackupSettings(
        folder: current.folder,
        auto: auto,
        lastBackupAt: current.lastBackupAt,
        bookmark: current.bookmark,
        lastError: current.lastError,
      ),
    );
  }

  Future<void> markBackup(DateTime at) async {
    await _writeSetting(_lastBackupKey, at.toUtc().toIso8601String());
    await _writeSetting(_lastErrorKey, '');
    final current = state.value ?? const FileBackupSettings();
    state = AsyncData(
      FileBackupSettings(
        folder: current.folder,
        auto: current.auto,
        lastBackupAt: at,
        bookmark: current.bookmark,
      ),
    );
  }

  Future<void> markError(String message) async {
    await _writeSetting(_lastErrorKey, message);
    final current = state.value ?? const FileBackupSettings();
    state = AsyncData(
      FileBackupSettings(
        folder: current.folder,
        auto: current.auto,
        lastBackupAt: current.lastBackupAt,
        bookmark: current.bookmark,
        lastError: message,
      ),
    );
  }
}
