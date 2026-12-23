import 'dart:async';
import 'dart:convert';
import 'dart:typed_data';

import 'package:crypto/crypto.dart';
import 'package:drift/native.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:forevernote/core/delta_utils.dart';
import 'package:forevernote/core/note_table.dart';
import 'package:forevernote/data/app_database.dart';
import 'package:forevernote/data/database_lifecycle.dart';
import 'package:forevernote/data/vault_database_installer.dart';
import 'package:forevernote/providers.dart';
import 'package:forevernote/security/vault_crypto.dart';
import 'package:forevernote/security/vault_models.dart';
import 'package:forevernote/security/vault_storage.dart';
import 'package:forevernote/services/backup/google_auth.dart';
import 'package:forevernote/services/backup/google_drive_service.dart';
import 'package:forevernote/services/backup/recovery_point_service.dart';
import 'package:forevernote/services/backup/selective_export_service.dart';
import 'package:forevernote/services/backup/snapshot_document.dart';
import 'package:forevernote/services/backup/snapshot_file.dart';
import 'package:forevernote/services/backup/stream_digest.dart';
import 'package:forevernote/services/reminders/reminder_scheduler.dart';
import 'package:forevernote/services/reminders/reminder_service.dart';
import 'package:forevernote/services/sync/note_sync_baselines.dart';
import 'package:forevernote/services/sync/sync_manifest.dart';
import 'package:http/http.dart' as http;

String _delta(String text) {
  return jsonEncode([
    {'insert': '$text\n'},
  ]);
}

String _tableDelta(NoteTable table) {
  return jsonEncode([
    {'insert': 'Planejamento\n'},
    {
      'insert': {tableEmbedType: table.encode()},
    },
    {'insert': '\n'},
  ]);
}

class _FakeAuth implements GoogleAuthService {
  @override
  String? get accountEmail => 'teste@forevernote.local';

  @override
  bool get isConfigured => true;

  @override
  bool get requiresWebButton => false;

  @override
  Future<http.Client> client({bool interactive = false}) {
    throw UnimplementedError();
  }

  @override
  Future<bool> hasSavedSession() async => true;

  @override
  Future<void> restoreSession() async {}

  @override
  Future<void> signOut() async {}
}

class _FakeReminderScheduler implements ReminderScheduler {
  int cancelAllCalls = 0;
  final List<int> scheduled = [];

  @override
  Stream<int> get noteTapNoteIds => const Stream<int>.empty();

  @override
  bool get supportsBackgroundScheduling => true;

  @override
  Future<void> initialize() async {}

  @override
  Future<void> requestPermissions() async {}

  @override
  Future<void> schedule(
    Reminder reminder,
    String noteTitle, {
    bool showContent = false,
  }) async {
    scheduled.add(reminder.id);
  }

  @override
  Future<void> cancel(int reminderId) async {}

  @override
  Future<void> cancelAll() async {
    cancelAllCalls++;
    scheduled.clear();
  }
}

class _FakeDrive extends GoogleDriveService {
  _FakeDrive() : super(_FakeAuth());

  final Map<String, Uint8List> snapshots = {};
  final Map<String, Uint8List> deltas = {};
  final Map<String, Uint8List> blobs = {};
  final Map<String, Uint8List> noteSyncFiles = {};
  int blobUploadCalls = 0;
  int snapshotDownloadCalls = 0;
  final Map<String, DateTime> snapshotDates = {};
  final Map<String, DateTime> deltaDates = {};
  Uint8List? manifestBytes;
  VaultMetadata? uploadedMetadata;
  VaultMetadata? remoteMetadata;
  bool hasSavedSessionResult = true;
  bool failDeletes = false;
  int listSnapshotsCalls = 0;
  Object? listSnapshotsError;
  Object? uploadSyncManifestError;
  Future<void> Function()? beforeUploadVaultMetadata;
  Future<void> Function(Uint8List bytes)? afterUploadSyncManifest;

  @override
  bool get isConfigured => true;

  @override
  bool get requiresWebButton => false;

  @override
  String? get accountEmail => 'teste@forevernote.local';

  @override
  Future<bool> hasSavedSession() async => hasSavedSessionResult;

  @override
  Future<void> connect() async {}

  @override
  Future<void> disconnect() async {
    snapshots.clear();
    deltas.clear();
    noteSyncFiles.clear();
  }

  @override
  Future<void> uploadVaultMetadata(VaultMetadata metadata) async {
    uploadedMetadata = metadata;
    final callback = beforeUploadVaultMetadata;
    if (callback != null) {
      beforeUploadVaultMetadata = null;
      await callback();
    }
  }

  @override
  Future<VaultMetadata?> downloadVaultMetadata() async => remoteMetadata;

  @override
  Future<DriveBackupFile> uploadSnapshot({
    required String fileName,
    required Uint8List bytes,
  }) async {
    snapshots[fileName] = bytes;
    snapshotDates[fileName] = DateTime.now();
    return DriveBackupFile(
      id: fileName,
      name: fileName,
      size: bytes.length,
      createdAt: snapshotDates[fileName],
    );
  }

  @override
  Future<DriveUploadResult> uploadSnapshotStream({
    required String fileName,
    required Stream<List<int>> Function() bytes,
  }) async {
    final builder = BytesBuilder(copy: false);
    final digest = StreamDigest();
    await for (final chunk in bytes()) {
      builder.add(chunk);
      digest.add(chunk);
    }
    digest.close();
    final data = builder.takeBytes();
    snapshots[fileName] = data;
    snapshotDates[fileName] = DateTime.now();
    return DriveUploadResult(
      file: DriveBackupFile(
        id: fileName,
        name: fileName,
        size: data.length,
        createdAt: snapshotDates[fileName],
      ),
      sha256: digest.sha256Hex,
    );
  }

  @override
  Future<List<DriveBackupFile>> listSnapshots() async {
    listSnapshotsCalls++;
    final error = listSnapshotsError;
    if (error != null) {
      throw error;
    }
    return snapshots.entries
        .map(
          (entry) => DriveBackupFile(
            id: entry.key,
            name: entry.key,
            size: entry.value.length,
            createdAt: snapshotDates[entry.key] ?? DateTime.now(),
          ),
        )
        .toList()
      ..sort(
        (a, b) =>
            (b.createdAt ?? DateTime(0)).compareTo(a.createdAt ?? DateTime(0)),
      );
  }

  @override
  Future<Uint8List> downloadSnapshot(String fileId, {int? expectedSize}) async {
    final bytes = snapshots[fileId];
    if (bytes == null) {
      throw const DriveException('Snapshot não encontrado.');
    }
    return bytes;
  }

  @override
  Stream<List<int>> downloadSnapshotStream(
    String fileId, {
    int? expectedSize,
  }) async* {
    final noteBytes = noteSyncFiles[fileId];
    if (noteBytes != null) {
      for (var offset = 0; offset < noteBytes.length; offset += 29) {
        final end = offset + 29 < noteBytes.length
            ? offset + 29
            : noteBytes.length;
        yield Uint8List.sublistView(noteBytes, offset, end);
      }
      return;
    }
    snapshotDownloadCalls++;
    final bytes = snapshots[fileId];
    if (bytes == null) {
      throw const DriveException('Snapshot não encontrado.');
    }
    for (var offset = 0; offset < bytes.length; offset += 29) {
      final end = offset + 29 < bytes.length ? offset + 29 : bytes.length;
      yield Uint8List.sublistView(bytes, offset, end);
    }
  }

  @override
  Future<DriveBackupFile?> findNoteSyncFile(String syncId) async {
    final id = 'note_$syncId';
    final bytes = noteSyncFiles[id];
    if (bytes == null) {
      return null;
    }
    return DriveBackupFile(
      id: id,
      name: 'note_$syncId.fns',
      size: bytes.length,
      createdAt: DateTime.now(),
    );
  }

  @override
  Future<DriveUploadResult> uploadNoteSyncFile({
    required String syncId,
    required Uint8List bytes,
  }) async {
    final id = 'note_$syncId';
    noteSyncFiles[id] = bytes;
    return DriveUploadResult(
      file: DriveBackupFile(
        id: id,
        name: 'note_$syncId.fns',
        size: bytes.length,
        createdAt: DateTime.now(),
      ),
      sha256: sha256.convert(bytes).toString(),
    );
  }

  @override
  Future<void> deleteSnapshot(String fileId) async {
    if (failDeletes) {
      throw const DriveException('delete failed');
    }
    snapshots.remove(fileId);
  }

  @override
  Future<DriveBackupFile> uploadDelta({
    required String fileName,
    required Uint8List bytes,
  }) async {
    deltas[fileName] = bytes;
    deltaDates[fileName] = DateTime.now();
    return DriveBackupFile(
      id: fileName,
      name: fileName,
      size: bytes.length,
      createdAt: deltaDates[fileName],
    );
  }

  @override
  Future<DriveUploadResult> uploadDeltaStream({
    required String fileName,
    required Stream<List<int>> Function() bytes,
  }) async {
    final builder = BytesBuilder(copy: false);
    final digest = StreamDigest();
    await for (final chunk in bytes()) {
      builder.add(chunk);
      digest.add(chunk);
    }
    digest.close();
    final data = builder.takeBytes();
    deltas[fileName] = data;
    deltaDates[fileName] = DateTime.now();
    return DriveUploadResult(
      file: DriveBackupFile(
        id: fileName,
        name: fileName,
        size: data.length,
        createdAt: deltaDates[fileName],
      ),
      sha256: digest.sha256Hex,
    );
  }

  @override
  Future<void> uploadSyncManifest(Uint8List bytes) async {
    final error = uploadSyncManifestError;
    if (error != null) {
      uploadSyncManifestError = null;
      throw error;
    }
    manifestBytes = bytes;
    final callback = afterUploadSyncManifest;
    if (callback != null) {
      afterUploadSyncManifest = null;
      await callback(bytes);
    }
  }

  @override
  Future<Uint8List?> downloadSyncManifest() async => manifestBytes;

  @override
  Future<List<DriveBackupFile>> listDeltas() async {
    return deltas.entries
        .map(
          (entry) => DriveBackupFile(
            id: entry.key,
            name: entry.key,
            size: entry.value.length,
            createdAt: deltaDates[entry.key] ?? DateTime.now(),
          ),
        )
        .toList()
      ..sort(
        (a, b) =>
            (b.createdAt ?? DateTime(0)).compareTo(a.createdAt ?? DateTime(0)),
      );
  }

  @override
  Future<DriveBackupFile?> findBlob(String sha256Hex) async {
    final bytes = blobs[sha256Hex];
    if (bytes == null) {
      return null;
    }
    return DriveBackupFile(
      id: 'blob_$sha256Hex',
      name: 'blob_$sha256Hex.fnb',
      size: bytes.length,
      createdAt: DateTime.now(),
    );
  }

  @override
  Future<DriveBackupFile> uploadBlobStream({
    required String sha256Hex,
    required Stream<List<int>> Function() bytes,
  }) async {
    final builder = BytesBuilder(copy: false);
    await for (final chunk in bytes()) {
      builder.add(chunk);
    }
    final data = builder.takeBytes();
    blobUploadCalls++;
    blobs[sha256Hex] = data;
    return DriveBackupFile(
      id: 'blob_$sha256Hex',
      name: 'blob_$sha256Hex.fnb',
      size: data.length,
      createdAt: DateTime.now(),
    );
  }

  @override
  Stream<List<int>> downloadBlobStream(
    String fileId, {
    int? expectedSize,
  }) async* {
    final sha = fileId.startsWith('blob_')
        ? fileId.substring('blob_'.length)
        : fileId;
    final bytes = blobs[sha];
    if (bytes == null) {
      throw const DriveException('Blob não encontrado.');
    }
    for (var offset = 0; offset < bytes.length; offset += 29) {
      final end = offset + 29 < bytes.length ? offset + 29 : bytes.length;
      yield Uint8List.sublistView(bytes, offset, end);
    }
  }

  @override
  Future<Uint8List> downloadDelta(String fileId, {int? expectedSize}) async {
    final bytes = deltas[fileId];
    if (bytes == null) {
      throw const DriveException('Delta não encontrado.');
    }
    return bytes;
  }

  @override
  Stream<List<int>> downloadDeltaStream(
    String fileId, {
    int? expectedSize,
  }) async* {
    final bytes = deltas[fileId];
    if (bytes == null) {
      throw const DriveException('Delta não encontrado.');
    }
    for (var offset = 0; offset < bytes.length; offset += 29) {
      final end = offset + 29 < bytes.length ? offset + 29 : bytes.length;
      yield Uint8List.sublistView(bytes, offset, end);
    }
  }

  @override
  Future<void> deleteDelta(String fileId) async {
    if (failDeletes) {
      throw const DriveException('delete failed');
    }
    deltas.remove(fileId);
  }
}

class _FakeVaultStorage extends VaultStorage {
  _FakeVaultStorage() : super(namespace: 'forevernote.test.backup.vault');

  VaultMetadata? metadata;
  bool biometricsEnabled = false;
  int clearCachedCalls = 0;
  int clearMetadataCalls = 0;
  bool failWriteMetadata = false;

  @override
  Future<VaultMetadata?> readMetadata() async => metadata;

  @override
  Future<void> writeMetadata(VaultMetadata value) async {
    if (failWriteMetadata) {
      throw StateError('metadata write failed');
    }
    metadata = value;
  }

  @override
  Future<void> clearMetadata() async {
    clearMetadataCalls++;
    metadata = null;
  }

  @override
  Future<void> clearCachedMasterKey() async {
    clearCachedCalls++;
  }

  @override
  Future<bool> setBiometricsEnabled(bool enabled) async {
    biometricsEnabled = enabled;
    return true;
  }
}

class _FakeVaultDatabaseInstaller implements VaultDatabaseInstaller {
  _FakeVaultDatabaseInstaller({
    required this.requiresSeparateDatabase,
    this.canInstallSeparateDatabase = false,
  });

  @override
  final bool requiresSeparateDatabase;

  @override
  final bool canInstallSeparateDatabase;

  int installCalls = 0;
  int reloadCalls = 0;
  SnapshotDocument? installedDocument;
  VaultMetadata? installedMetadata;
  Uint8List? installedMasterKey;
  bool? installedSyncWithCloud;
  bool? installedAllowPartial;
  Object? installError;

  @override
  Future<void> installRestoredVault({
    required SnapshotDocument document,
    required VaultMetadata metadata,
    required Uint8List masterKey,
    bool syncWithCloud = false,
    bool allowPartial = false,
  }) async {
    installCalls++;
    final error = installError;
    if (error != null) {
      throw error;
    }
    installedDocument = document;
    installedMetadata = metadata;
    installedMasterKey = masterKey;
    installedSyncWithCloud = syncWithCloud;
    installedAllowPartial = allowPartial;
  }

  @override
  Future<void> reloadApp() async {
    reloadCalls++;
  }
}

class _SwitchableDatabase extends Notifier<AppDatabase> {
  late AppDatabase current;

  @override
  AppDatabase build() => current;

  void swap(AppDatabase next) {
    current = next;
    state = next;
  }
}

final _switchableDatabaseProvider =
    NotifierProvider<_SwitchableDatabase, AppDatabase>(_SwitchableDatabase.new);

Future<void> _waitUntilReady(ProviderContainer container) async {
  for (var attempt = 0; attempt < 200; attempt++) {
    final state = container.read(backupControllerProvider);
    if (state.connected && !state.busy) {
      return;
    }
    await Future<void>.delayed(const Duration(milliseconds: 10));
  }
  fail('BackupController não ficou pronto.');
}

Future<void> _waitForVaultMetadata(
  ProviderContainer container,
  String? vaultId,
) async {
  for (var attempt = 0; attempt < 200; attempt++) {
    final metadata = container.read(vaultControllerProvider).metadata;
    if (vaultId == null ? metadata == null : metadata?.vaultId == vaultId) {
      return;
    }
    await Future<void>.delayed(const Duration(milliseconds: 10));
  }
  fail('VaultController não carregou o cofre esperado.');
}

void main() {
  test('performs an encrypted backup and updates the state', () async {
    final database = AppDatabase(NativeDatabase.memory());
    final drive = _FakeDrive();
    addTearDown(database.close);
    final container = ProviderContainer(
      overrides: [
        databaseProvider.overrideWithValue(database),
        googleDriveServiceProvider.overrideWithValue(drive),
      ],
    );
    addTearDown(container.dispose);

    final crypto = VaultCrypto(
      memoryKib: 16 * 1024,
      iterations: 2,
      parallelism: 1,
    );
    final creation = await crypto.createVault(password: 'senha-backup');
    final session = VaultSession(
      metadata: creation.metadata,
      masterKey: creation.masterKey,
    );

    await _waitUntilReady(container);
    final controller = container.read(backupControllerProvider.notifier);
    final ok = await controller.createBackup(session);
    expect(ok, isTrue);
    expect(drive.snapshots.length, 1);
    expect(drive.uploadedMetadata?.vaultId, creation.metadata.vaultId);
    expect(container.read(backupControllerProvider).lastBackupAt, isNotNull);

    final bytes = drive.snapshots.values.single;
    final parsed = SnapshotFile.parse(bytes);
    final document = await parsed.decrypt(creation.masterKey);
    expect(document.noteCount, 1);
  });

  test('reports monotonic sync progress and clears it when done', () async {
    final database = AppDatabase(NativeDatabase.memory());
    final drive = _FakeDrive();
    addTearDown(database.close);
    final container = ProviderContainer(
      overrides: [
        databaseProvider.overrideWithValue(database),
        googleDriveServiceProvider.overrideWithValue(drive),
      ],
    );
    addTearDown(container.dispose);

    final crypto = VaultCrypto(
      memoryKib: 16 * 1024,
      iterations: 2,
      parallelism: 1,
    );
    final creation = await crypto.createVault(password: 'senha-progresso');
    final session = VaultSession(
      metadata: creation.metadata,
      masterKey: creation.masterKey,
    );
    await _waitUntilReady(container);
    final progress = <double>[];
    final subscription = container.listen<BackupState>(
      backupControllerProvider,
      (previous, next) {
        final value = next.progress;
        if (value != null) {
          progress.add(value);
        }
      },
    );
    addTearDown(subscription.close);

    final ok = await container
        .read(backupControllerProvider.notifier)
        .syncNow(session);

    expect(ok, isTrue);
    expect(progress, isNotEmpty);
    expect(progress.first, 0);
    expect(progress.last, 1);
    expect(progress.any((value) => value > 0 && value < 1), isTrue);
    for (var index = 1; index < progress.length; index++) {
      expect(progress[index], greaterThanOrEqualTo(progress[index - 1]));
    }
    final state = container.read(backupControllerProvider);
    expect(state.busy, isFalse);
    expect(state.progress, isNull);
  });

  test('reports progress during backup and clears it on failure', () async {
    final database = AppDatabase(NativeDatabase.memory());
    final drive = _FakeDrive();
    addTearDown(database.close);
    final container = ProviderContainer(
      overrides: [
        databaseProvider.overrideWithValue(database),
        googleDriveServiceProvider.overrideWithValue(drive),
      ],
    );
    addTearDown(container.dispose);

    final crypto = VaultCrypto(
      memoryKib: 16 * 1024,
      iterations: 2,
      parallelism: 1,
    );
    final creation = await crypto.createVault(password: 'senha-progresso-2');
    final session = VaultSession(
      metadata: creation.metadata,
      masterKey: creation.masterKey,
    );
    await _waitUntilReady(container);
    final progress = <double>[];
    final subscription = container.listen<BackupState>(
      backupControllerProvider,
      (previous, next) {
        final value = next.progress;
        if (value != null) {
          progress.add(value);
        }
      },
    );
    addTearDown(subscription.close);

    final ok = await container
        .read(backupControllerProvider.notifier)
        .createBackup(session);

    expect(ok, isTrue);
    expect(progress.first, 0);
    expect(progress.last, 1);
    expect(progress.any((value) => value > 0 && value < 1), isTrue);
    final afterBackup = container.read(backupControllerProvider);
    expect(afterBackup.busy, isFalse);
    expect(afterBackup.progress, isNull);

    drive.listSnapshotsError = const DriveException('falha simulada');
    final failed = await container
        .read(backupControllerProvider.notifier)
        .syncNow(session);
    expect(failed, isFalse);
    final afterFailure = container.read(backupControllerProvider);
    expect(afterFailure.busy, isFalse);
    expect(afterFailure.progress, isNull);
    expect(afterFailure.error, isNotNull);
  });

  test(
    'builds a streaming backup that decrypts to the local snapshot',
    () async {
      final database = AppDatabase(NativeDatabase.memory());
      final drive = _FakeDrive();
      addTearDown(database.close);
      final container = ProviderContainer(
        overrides: [
          databaseProvider.overrideWithValue(database),
          googleDriveServiceProvider.overrideWithValue(drive),
        ],
      );
      addTearDown(container.dispose);
      await database.createNote(title: 'Stream', content: _delta('conteúdo'));

      final crypto = VaultCrypto(
        memoryKib: 16 * 1024,
        iterations: 2,
        parallelism: 1,
      );
      final creation = await crypto.createVault(password: 'senha-stream');
      final session = VaultSession(
        metadata: creation.metadata,
        masterKey: creation.masterKey,
      );
      await _waitUntilReady(container);
      final controller = container.read(backupControllerProvider.notifier);
      final localUpdates = <Object>[];
      final updatesSubscription = database.localTableUpdates().listen(
        localUpdates.add,
      );
      addTearDown(updatesSubscription.cancel);
      final builder = BytesBuilder(copy: false);
      var chunks = 0;
      await for (final chunk in controller.buildBackupStream(session)) {
        chunks++;
        builder.add(chunk);
      }
      expect(chunks, greaterThan(1));
      await controller.markLocalBackup(999);
      await Future<void>.delayed(Duration.zero);
      expect(
        localUpdates,
        isEmpty,
        reason: 'backup bookkeeping must not mark local changes for sync',
      );

      final parsed = SnapshotFile.parse(builder.takeBytes());
      final document = await parsed.decrypt(creation.masterKey);
      expect(document.notes.map((row) => row['title']), contains('Stream'));
    },
  );

  test('syncs and merges a remote snapshot', () async {
    final database = AppDatabase(NativeDatabase.memory());
    final remoteDatabase = AppDatabase(NativeDatabase.memory());
    final drive = _FakeDrive();
    addTearDown(database.close);
    addTearDown(remoteDatabase.close);
    final container = ProviderContainer(
      overrides: [
        databaseProvider.overrideWithValue(database),
        googleDriveServiceProvider.overrideWithValue(drive),
      ],
    );
    addTearDown(container.dispose);

    final crypto = VaultCrypto(
      memoryKib: 16 * 1024,
      iterations: 2,
      parallelism: 1,
    );
    final creation = await crypto.createVault(password: 'senha-sync');
    final session = VaultSession(
      metadata: creation.metadata,
      masterKey: creation.masterKey,
    );

    await database.createNote(
      title: 'Nota local',
      content: '[{"insert":"local\\n"}]',
    );
    await remoteDatabase.createNote(
      title: 'Nota remota',
      content: '[{"insert":"remota\\n"}]',
    );
    final remoteSnapshot = await SnapshotDocument.capture(remoteDatabase);
    drive.snapshots['remoto.fnec'] = await SnapshotFile.seal(
      document: remoteSnapshot,
      metadata: creation.metadata,
      masterKey: creation.masterKey,
    );
    drive.snapshotDates['remoto.fnec'] = DateTime.now().subtract(
      const Duration(hours: 30),
    );

    await _waitUntilReady(container);
    final controller = container.read(backupControllerProvider.notifier);
    final ok = await controller.syncNow(session);
    expect(ok, isTrue);

    final titles = (await database.allNotes()).map((note) => note.title);
    expect(titles, contains('Nota local'));
    expect(titles, contains('Nota remota'));
    expect(container.read(backupControllerProvider).lastSyncAt, isNotNull);
    expect(drive.snapshots.length, 2);
    final points = await database.allRecoveryPoints();
    expect(points, isNotEmpty);
    expect(points.first.reason, 'Antes de sincronizar');
  });

  test('creates a recovery point before restoring a backup', () async {
    final database = AppDatabase(NativeDatabase.memory());
    final remote = AppDatabase(NativeDatabase.memory());
    final drive = _FakeDrive();
    addTearDown(database.close);
    addTearDown(remote.close);
    final container = ProviderContainer(
      overrides: [
        databaseProvider.overrideWithValue(database),
        googleDriveServiceProvider.overrideWithValue(drive),
      ],
    );
    addTearDown(container.dispose);

    final crypto = VaultCrypto(
      memoryKib: 16 * 1024,
      iterations: 2,
      parallelism: 1,
    );
    final creation = await crypto.createVault(password: 'senha-restore');
    final session = VaultSession(
      metadata: creation.metadata,
      masterKey: creation.masterKey,
    );

    await database.createNote(
      title: 'Antes da restauração',
      content: '[{"insert":"local\\n"}]',
    );
    await remote.createNote(
      title: 'Veio do backup',
      content: '[{"insert":"remoto\\n"}]',
    );
    final bytes = await SnapshotFile.seal(
      document: await SnapshotDocument.capture(remote),
      metadata: creation.metadata,
      masterKey: creation.masterKey,
    );

    await _waitUntilReady(container);
    final controller = container.read(backupControllerProvider.notifier);
    final outcome = await controller.restoreBytes(
      bytes: bytes,
      session: session,
    );

    expect(outcome.noteCount, greaterThan(0));
    final titles = (await database.allNotes()).map((note) => note.title);
    expect(titles, contains('Veio do backup'));
    expect(titles, isNot(contains('Antes da restauração')));
    final points = await database.allRecoveryPoints();
    expect(points, isNotEmpty);
    expect(points.first.reason, 'Antes de restaurar backup');
  });

  test('a sync after restoring an older backup does not reapply pre-restore '
      'remote state', () async {
    final database = AppDatabase(NativeDatabase.memory());
    final remote = AppDatabase(NativeDatabase.memory());
    final drive = _FakeDrive();
    addTearDown(database.close);
    addTearDown(remote.close);
    final container = ProviderContainer(
      overrides: [
        databaseProvider.overrideWithValue(database),
        googleDriveServiceProvider.overrideWithValue(drive),
      ],
    );
    addTearDown(container.dispose);

    final crypto = VaultCrypto(
      memoryKib: 16 * 1024,
      iterations: 2,
      parallelism: 1,
    );
    final creation = await crypto.createVault(password: 'senha-restore-sync');
    final session = VaultSession(
      metadata: creation.metadata,
      masterKey: creation.masterKey,
    );

    // Older remote state that must not come back after the restore.
    await remote.createNote(
      title: 'Antigo',
      content: '[{"insert":"antigo\\n"}]',
    );
    final oldSnapshot = await SnapshotFile.seal(
      document: await SnapshotDocument.capture(remote),
      metadata: creation.metadata,
      masterKey: creation.masterKey,
    );
    drive.snapshots['old_snapshot.fnec'] = oldSnapshot;
    drive.snapshotDates['old_snapshot.fnec'] = DateTime.utc(2025, 1, 2);
    final oldDeltaDoc = await SnapshotDocument.captureDelta(remote);
    if (oldDeltaDoc != null) {
      drive.deltas['outro_old_delta.fnec'] = await SnapshotFile.seal(
        document: oldDeltaDoc,
        metadata: creation.metadata,
        masterKey: creation.masterKey,
      );
      drive.deltaDates['outro_old_delta.fnec'] = DateTime.utc(2025, 1, 3);
    }

    final backupDb = AppDatabase(NativeDatabase.memory());
    addTearDown(backupDb.close);
    await backupDb.createNote(
      title: 'Restaurado',
      content: '[{"insert":"restaurado\\n"}]',
    );
    final backupBytes = await SnapshotFile.seal(
      document: await SnapshotDocument.capture(backupDb),
      metadata: creation.metadata,
      masterKey: creation.masterKey,
    );

    await _waitUntilReady(container);
    final controller = container.read(backupControllerProvider.notifier);
    await controller.restoreBytes(bytes: backupBytes, session: session);
    expect(await database.getSetting('syncRestoreWatermarkAt'), isNotNull);

    final synced = await controller.syncNow(session);
    expect(synced, isTrue);
    final titles = (await database.allNotes()).map((note) => note.title);
    expect(titles, contains('Restaurado'));
    expect(titles, isNot(contains('Antigo')));
    expect(
      (await database.getSetting('lastCloudSnapshotAt')) ?? '',
      isNotEmpty,
    );
  });

  test(
    'onboarding cloud restore merges deltas captured after the snapshot',
    () async {
      final database = AppDatabase(NativeDatabase.memory());
      final remote = AppDatabase(NativeDatabase.memory());
      final drive = _FakeDrive();
      final storage = _FakeVaultStorage();
      addTearDown(database.close);
      addTearDown(remote.close);
      final container = ProviderContainer(
        overrides: [
          databaseProvider.overrideWithValue(database),
          googleDriveServiceProvider.overrideWithValue(drive),
          vaultStorageProvider.overrideWithValue(storage),
        ],
      );
      addTearDown(container.dispose);

      final crypto = VaultCrypto(
        memoryKib: 16 * 1024,
        iterations: 2,
        parallelism: 1,
      );
      final creation = await crypto.createVault(
        password: 'senha-bootstrap-cloud',
      );
      final base = DateTime.now().toUtc().subtract(const Duration(hours: 12));
      final remoteNoteId = await remote.createNote(
        title: 'Nota sincronizada',
        content: _delta('versao antiga'),
        createdAt: base,
        updatedAt: base,
      );

      // A delta already listed as covered by the snapshot must be skipped.
      await remote.recordAppliedDelta(
        fileId: 'coberto_delta.fnec',
        fileName: 'coberto_delta.fnec',
      );
      final coveredDb = AppDatabase(NativeDatabase.memory());
      addTearDown(coveredDb.close);
      await coveredDb.createNote(
        title: 'Nao deve aparecer',
        content: _delta('coberto'),
      );
      final coveredDoc = (await SnapshotDocument.captureDelta(coveredDb))!;
      drive.deltas['coberto_delta.fnec'] = await SnapshotFile.seal(
        document: coveredDoc,
        metadata: creation.metadata,
        masterKey: creation.masterKey,
      );
      drive.deltaDates['coberto_delta.fnec'] = base.subtract(
        const Duration(minutes: 5),
      );

      final snapshotDoc = await SnapshotDocument.capture(remote);
      expect(snapshotDoc.coversDeltaIds, contains('coberto_delta.fnec'));
      drive.snapshots['forevernote-ontem.fnec'] = await SnapshotFile.seal(
        document: snapshotDoc,
        metadata: creation.metadata,
        masterKey: creation.masterKey,
      );
      drive.snapshotDates['forevernote-ontem.fnec'] = base;

      final deltaAt = base.add(const Duration(hours: 2));
      await remote.updateNoteContent(
        remoteNoteId,
        _delta('versao nova'),
        updatedAt: deltaAt,
      );
      final deltaDoc = await SnapshotDocument.captureDelta(remote, since: base);
      expect(deltaDoc, isNotNull);
      drive.deltas['outro_delta.fnec'] = await SnapshotFile.seal(
        document: deltaDoc!,
        metadata: creation.metadata,
        masterKey: creation.masterKey,
      );
      drive.deltaDates['outro_delta.fnec'] = deltaAt;

      await _waitUntilReady(container);
      final controller = container.read(backupControllerProvider.notifier);
      final outcome = await controller.restoreBytes(
        bytes: drive.snapshots['forevernote-ontem.fnec']!,
        password: 'senha-bootstrap-cloud',
        syncWithCloud: true,
      );
      expect(outcome.adoptedVault, isTrue);
      final restoredNote = (await database.allNotes()).singleWhere(
        (note) => note.title == 'Nota sincronizada',
      );
      expect(restoredNote.plainText, contains('versao antiga'));
      expect(await database.getSetting('restoreSyncPending'), 'true');

      final session = VaultSession(
        metadata: creation.metadata,
        masterKey: creation.masterKey,
      );
      expect(await controller.syncNow(session), isTrue);

      final notes = await database.allNotes();
      expect(
        notes.map((note) => note.title),
        isNot(contains('Nao deve aparecer')),
      );
      final synced = notes.singleWhere(
        (note) => note.title == 'Nota sincronizada',
      );
      expect(synced.plainText, contains('versao nova'));
      expect(await database.appliedDeltaIds(), contains('coberto_delta.fnec'));
      expect(await database.getSetting('restoreSyncPending'), '');
      expect(await database.getSetting('syncRestoreWatermarkAt'), '');
    },
  );

  test(
    'a sync after restoring a recovery point does not replay old cloud state',
    () async {
      final database = AppDatabase(NativeDatabase.memory());
      final remote = AppDatabase(NativeDatabase.memory());
      final drive = _FakeDrive();
      addTearDown(database.close);
      addTearDown(remote.close);
      final container = ProviderContainer(
        overrides: [
          databaseProvider.overrideWithValue(database),
          googleDriveServiceProvider.overrideWithValue(drive),
        ],
      );
      addTearDown(container.dispose);

      final crypto = VaultCrypto(
        memoryKib: 16 * 1024,
        iterations: 2,
        parallelism: 1,
      );
      final creation = await crypto.createVault(password: 'senha-ponto-sync');
      final session = VaultSession(
        metadata: creation.metadata,
        masterKey: creation.masterKey,
      );

      final base = DateTime.utc(2025, 1, 1, 10);
      final remoteId = await remote.createNote(
        title: 'Novembro/Dezembro - 26',
        content: _delta('r0'),
        createdAt: base,
        updatedAt: base,
      );
      drive.snapshots['old_snapshot.fnec'] = await SnapshotFile.seal(
        document: await SnapshotDocument.capture(remote),
        metadata: creation.metadata,
        masterKey: creation.masterKey,
      );
      drive.snapshotDates['old_snapshot.fnec'] = base;
      for (var index = 1; index <= 3; index++) {
        await remote.updateNoteContent(
          remoteId,
          _delta('r$index'),
          updatedAt: base.add(Duration(minutes: index)),
        );
        final delta = await SnapshotDocument.captureDelta(
          remote,
          since: base.add(Duration(minutes: index - 1)),
        );
        final name = 'outro_delta_$index.fnec';
        drive.deltas[name] = await SnapshotFile.seal(
          document: delta!,
          metadata: creation.metadata,
          masterKey: creation.masterKey,
        );
        drive.deltaDates[name] = base.add(Duration(minutes: index));
      }

      // Local vault holds a diverged, newer version of the same note and
      // captures a recovery point of it.
      final localNoteId = await database.createNote(
        title: 'Novembro/Dezembro - 26',
        content: _delta('versão local'),
        updatedAt: base.add(const Duration(hours: 2)),
      );
      final remoteSyncId = await remote.ensureSyncId('note', remoteId);
      await database
          .into(database.syncIds)
          .insertOnConflictUpdate(
            SyncIdsCompanion.insert(
              entity: 'note',
              localId: localNoteId,
              syncId: remoteSyncId,
            ),
          );
      final service = RecoveryPointService(database);
      final point = await service.capture('Antes de sincronizar');
      await database.updateNoteContent(
        localNoteId,
        _delta('alterada depois do ponto'),
        updatedAt: base.add(const Duration(hours: 3)),
      );

      await _waitUntilReady(container);
      await service.restore(point);
      final synced = await container
          .read(backupControllerProvider.notifier)
          .syncNow(session);

      expect(synced, isTrue);
      expect(await database.unresolvedConflictCount(), 0);
      final notes = await database.allNotes();
      expect(notes.where((note) => note.title.contains('(conflito')), isEmpty);
      final restored = notes.singleWhere(
        (note) => note.title == 'Novembro/Dezembro - 26',
      );
      expect(restored.plainText, contains('versão local'));
      expect(
        (await database.getSetting('lastCloudSnapshotAt')) ?? '',
        isNotEmpty,
      );
    },
  );

  test('restoring another vault into a separate database never touches the open vault database', () async {
    final database = AppDatabase(NativeDatabase.memory());
    final remote = AppDatabase(NativeDatabase.memory());
    final drive = _FakeDrive();
    final storage = _FakeVaultStorage();
    final installer = _FakeVaultDatabaseInstaller(
      requiresSeparateDatabase: true,
    );
    addTearDown(database.close);
    addTearDown(remote.close);
    final container = ProviderContainer(
      overrides: [
        databaseProvider.overrideWithValue(database),
        googleDriveServiceProvider.overrideWithValue(drive),
        vaultStorageProvider.overrideWithValue(storage),
        vaultDatabaseInstallerProvider.overrideWithValue(installer),
      ],
    );
    addTearDown(container.dispose);

    final crypto = VaultCrypto(
      memoryKib: 16 * 1024,
      iterations: 2,
      parallelism: 1,
    );
    final vaultA = await crypto.createVault(password: 'senha-cofre-a');
    final vaultB = await crypto.createVault(password: 'senha-cofre-b');

    await database.createNote(
      title: 'Nota do cofre A',
      content: '[{"insert":"local\\n"}]',
    );
    await remote.createNote(
      title: 'Nota do cofre B',
      content: '[{"insert":"restaurada\\n"}]',
    );
    final bytes = await SnapshotFile.seal(
      document: await SnapshotDocument.capture(remote),
      metadata: vaultB.metadata,
      masterKey: vaultB.masterKey,
    );

    await _waitUntilReady(container);
    final controller = container.read(backupControllerProvider.notifier);
    final outcome = await controller.restoreBytes(
      bytes: bytes,
      password: 'senha-cofre-b',
    );

    expect(outcome.adoptedVault, isTrue);
    expect(outcome.metadata.vaultId, vaultB.metadata.vaultId);
    expect(installer.installCalls, 1);
    expect(installer.reloadCalls, 1);
    expect(installer.installedMetadata?.vaultId, vaultB.metadata.vaultId);
    expect(installer.installedMasterKey, vaultB.masterKey);
    expect(
      installer.installedDocument!.notes.map((row) => row['title']),
      contains('Nota do cofre B'),
    );
    expect(storage.metadata?.vaultId, vaultB.metadata.vaultId);
    expect(vaultA.metadata.vaultId, isNot(vaultB.metadata.vaultId));

    // Vault A's open database is left untouched.
    final titles = (await database.allNotes()).map((note) => note.title);
    expect(titles, contains('Nota do cofre A'));
    expect(titles, isNot(contains('Nota do cofre B')));
    expect(await database.allRecoveryPoints(), isEmpty);
  });

  test('onboarding restore with a closed current database installs separately instead of touching it', () async {
    // Regression: on the web, first-run restore runs while the current
    // database is suspended (its lazy opener waits for the vault key
    // that only adoption supplies). Reading it before installing would
    // spin forever; the restore must go through the separate-database
    // installer without touching the closed database.
    final database = AppDatabase(NativeDatabase.memory());
    final remote = AppDatabase(NativeDatabase.memory());
    final drive = _FakeDrive();
    final storage = _FakeVaultStorage();
    final installer = _FakeVaultDatabaseInstaller(
      requiresSeparateDatabase: false,
      canInstallSeparateDatabase: true,
    );
    addTearDown(remote.close);
    final container = ProviderContainer(
      overrides: [
        databaseProvider.overrideWithValue(database),
        googleDriveServiceProvider.overrideWithValue(drive),
        vaultStorageProvider.overrideWithValue(storage),
        vaultDatabaseInstallerProvider.overrideWithValue(installer),
      ],
    );
    addTearDown(container.dispose);

    final crypto = VaultCrypto(
      memoryKib: 16 * 1024,
      iterations: 2,
      parallelism: 1,
    );
    final vaultB = await crypto.createVault(password: 'senha-cofre-b');

    await remote.createNote(
      title: 'Nota restaurada no onboarding',
      content: '[{"insert":"restaurada\\n"}]',
    );
    final bytes = await SnapshotFile.seal(
      document: await SnapshotDocument.capture(remote),
      metadata: vaultB.metadata,
      masterKey: vaultB.masterKey,
    );

    // Suspended like VaultController does when no vault exists yet.
    await database.close();
    expect(database.isClosed, isTrue);
    await Future<void>.delayed(Duration.zero);

    final controller = container.read(backupControllerProvider.notifier);
    final outcome = await controller
        .restoreBytes(bytes: bytes, password: 'senha-cofre-b')
        .timeout(const Duration(seconds: 20));

    expect(outcome.adoptedVault, isTrue);
    expect(outcome.metadata.vaultId, vaultB.metadata.vaultId);
    expect(installer.installCalls, 1);
    expect(installer.reloadCalls, 1);
    expect(installer.installedMetadata?.vaultId, vaultB.metadata.vaultId);
    expect(
      installer.installedDocument!.notes.map((row) => row['title']),
      contains('Nota restaurada no onboarding'),
    );
    expect(storage.metadata?.vaultId, vaultB.metadata.vaultId);
  });

  test(
    'native cross-vault restore keeps writing into the current database',
    () async {
      final database = AppDatabase(NativeDatabase.memory());
      final remote = AppDatabase(NativeDatabase.memory());
      final drive = _FakeDrive();
      final storage = _FakeVaultStorage();
      final installer = _FakeVaultDatabaseInstaller(
        requiresSeparateDatabase: false,
      );
      addTearDown(database.close);
      addTearDown(remote.close);
      final container = ProviderContainer(
        overrides: [
          databaseProvider.overrideWithValue(database),
          googleDriveServiceProvider.overrideWithValue(drive),
          vaultStorageProvider.overrideWithValue(storage),
          vaultDatabaseInstallerProvider.overrideWithValue(installer),
        ],
      );
      addTearDown(container.dispose);

      final crypto = VaultCrypto(
        memoryKib: 16 * 1024,
        iterations: 2,
        parallelism: 1,
      );
      final vaultA = await crypto.createVault(password: 'senha-cofre-a');
      final vaultB = await crypto.createVault(password: 'senha-cofre-b');
      storage.metadata = vaultA.metadata;
      await database.createNote(
        title: 'Nota do cofre A',
        content: '[{"insert":"local\\n"}]',
      );
      await database.addRecoveryPoint(
        reason: 'Ponto do cofre A',
        data: Uint8List.fromList([1, 2, 3]),
        noteCount: 1,
        attachmentCount: 0,
      );
      await remote.createNote(
        title: 'Nota do cofre B',
        content: '[{"insert":"restaurada\\n"}]',
      );
      final bytes = await SnapshotFile.seal(
        document: await SnapshotDocument.capture(remote),
        metadata: vaultB.metadata,
        masterKey: vaultB.masterKey,
      );

      await _waitUntilReady(container);
      await _waitForVaultMetadata(container, vaultA.metadata.vaultId);
      final controller = container.read(backupControllerProvider.notifier);
      final outcome = await controller.restoreBytes(
        bytes: bytes,
        password: 'senha-cofre-b',
      );

      expect(outcome.adoptedVault, isTrue);
      expect(installer.installCalls, 0);
      expect(installer.reloadCalls, 0);
      expect(storage.metadata?.vaultId, vaultB.metadata.vaultId);
      expect(vaultA.metadata.vaultId, isNot(vaultB.metadata.vaultId));
      expect(
        container.read(vaultControllerProvider).metadata?.vaultId,
        vaultB.metadata.vaultId,
      );
      expect(container.read(vaultControllerProvider).isUnlocked, isTrue);
      expect(storage.clearCachedCalls, 1);
      expect(storage.biometricsEnabled, isFalse);
      final titles = (await database.allNotes()).map((note) => note.title);
      expect(titles, contains('Nota do cofre B'));
      expect(titles, isNot(contains('Nota do cofre A')));
      expect(await database.allRecoveryPoints(), isEmpty);
      final manifest = await SyncManifestFile.parse(drive.manifestBytes!)
          .open(vaultB.masterKey);
      expect(manifest.vaultId, vaultB.metadata.vaultId);
      expect(manifest.formatVersion, SyncManifest.currentFormatVersion);
    },
  );

  test(
    'native cross-vault restore rejects a future schema without changes',
    () async {
      final database = AppDatabase(NativeDatabase.memory());
      final remote = AppDatabase(NativeDatabase.memory());
      final drive = _FakeDrive();
      final storage = _FakeVaultStorage();
      addTearDown(database.close);
      addTearDown(remote.close);
      final container = ProviderContainer(
        overrides: [
          databaseProvider.overrideWithValue(database),
          googleDriveServiceProvider.overrideWithValue(drive),
          vaultStorageProvider.overrideWithValue(storage),
        ],
      );
      addTearDown(container.dispose);

      final crypto = VaultCrypto(
        memoryKib: 16 * 1024,
        iterations: 2,
        parallelism: 1,
      );
      final vaultA = await crypto.createVault(password: 'senha-cofre-a');
      final vaultB = await crypto.createVault(password: 'senha-cofre-b');
      storage.metadata = vaultA.metadata;
      await database.createNote(
        title: 'Nota do cofre A',
        content: _delta('local'),
      );
      await database.addRecoveryPoint(
        reason: 'Ponto do cofre A',
        data: Uint8List.fromList([1]),
        noteCount: 1,
        attachmentCount: 0,
      );
      await remote.createNote(title: 'Nota do cofre B', content: _delta('b'));
      final captured = await SnapshotDocument.capture(remote);
      final future = SnapshotDocument(
        schemaVersion: SnapshotDocument.currentSchemaVersion + 1,
        createdAt: captured.createdAt,
        deviceId: captured.deviceId,
        appVersion: captured.appVersion,
        notebooks: captured.notebooks,
        notes: captured.notes,
        tags: captured.tags,
        noteTags: captured.noteTags,
        attachments: captured.attachments,
        settings: captured.settings,
        syncIds: captured.syncIds,
        tombstones: captured.tombstones,
        templates: captured.templates,
        noteVersions: captured.noteVersions,
        reminders: captured.reminders,
      );
      final bytes = await SnapshotFile.seal(
        document: future,
        metadata: vaultB.metadata,
        masterKey: vaultB.masterKey,
      );

      await _waitUntilReady(container);
      await _waitForVaultMetadata(container, vaultA.metadata.vaultId);
      await expectLater(
        container
            .read(backupControllerProvider.notifier)
            .restoreBytes(bytes: bytes, password: 'senha-cofre-b'),
        throwsA(isA<FormatException>()),
      );

      final titles = (await database.allNotes()).map((note) => note.title);
      expect(titles, contains('Nota do cofre A'));
      expect(titles, isNot(contains('Nota do cofre B')));
      expect(await database.allRecoveryPoints(), hasLength(1));
      expect(storage.metadata?.vaultId, vaultA.metadata.vaultId);
      expect(
        container.read(vaultControllerProvider).metadata?.vaultId,
        vaultA.metadata.vaultId,
      );
      expect(storage.clearCachedCalls, 0);
      expect(drive.manifestBytes, isNull);
      expect(drive.uploadedMetadata, isNull);
    },
  );

  test(
    'native cross-vault restore rejects a mid-restore failure without changes',
    () async {
      final database = AppDatabase(NativeDatabase.memory());
      final remote = AppDatabase(NativeDatabase.memory());
      final drive = _FakeDrive();
      final storage = _FakeVaultStorage();
      addTearDown(database.close);
      addTearDown(remote.close);
      final container = ProviderContainer(
        overrides: [
          databaseProvider.overrideWithValue(database),
          googleDriveServiceProvider.overrideWithValue(drive),
          vaultStorageProvider.overrideWithValue(storage),
        ],
      );
      addTearDown(container.dispose);

      final crypto = VaultCrypto(
        memoryKib: 16 * 1024,
        iterations: 2,
        parallelism: 1,
      );
      final vaultA = await crypto.createVault(password: 'senha-cofre-a');
      final vaultB = await crypto.createVault(password: 'senha-cofre-b');
      storage.metadata = vaultA.metadata;
      await database.createNote(
        title: 'Nota do cofre A',
        content: _delta('local'),
      );
      await database.addRecoveryPoint(
        reason: 'Ponto do cofre A',
        data: Uint8List.fromList([1]),
        noteCount: 1,
        attachmentCount: 0,
      );
      await remote.createNote(title: 'Nota do cofre B', content: _delta('b'));
      final captured = await SnapshotDocument.capture(remote);
      final duplicateNotes = <Map<String, dynamic>>[
        ...captured.notes,
        {...captured.notes.first, 'title': 'Nota duplicada'},
      ];
      final broken = SnapshotDocument(
        schemaVersion: captured.schemaVersion,
        createdAt: captured.createdAt,
        deviceId: captured.deviceId,
        appVersion: captured.appVersion,
        notebooks: captured.notebooks,
        notes: duplicateNotes,
        tags: captured.tags,
        noteTags: captured.noteTags,
        attachments: captured.attachments,
        settings: captured.settings,
        syncIds: captured.syncIds,
        tombstones: captured.tombstones,
        templates: captured.templates,
        noteVersions: captured.noteVersions,
        reminders: captured.reminders,
      );
      final bytes = await SnapshotFile.seal(
        document: broken,
        metadata: vaultB.metadata,
        masterKey: vaultB.masterKey,
      );

      await _waitUntilReady(container);
      await _waitForVaultMetadata(container, vaultA.metadata.vaultId);
      await expectLater(
        container
            .read(backupControllerProvider.notifier)
            .restoreBytes(bytes: bytes, password: 'senha-cofre-b'),
        throwsA(
          anyOf(
            isA<VaultUnlockException>(),
            isA<StateError>(),
            isA<Exception>(),
          ),
        ),
      );

      final titles = (await database.allNotes()).map((note) => note.title);
      expect(titles, contains('Nota do cofre A'));
      expect(titles, isNot(contains('Nota do cofre B')));
      expect(await database.allRecoveryPoints(), hasLength(1));
      expect(storage.metadata?.vaultId, vaultA.metadata.vaultId);
      expect(
        container.read(vaultControllerProvider).metadata?.vaultId,
        vaultA.metadata.vaultId,
      );
      expect(storage.clearCachedCalls, 0);
      expect(drive.manifestBytes, isNull);
    },
  );

  test(
    'cross-vault restore does not overwrite a manifest from another vault',
    () async {
      final database = AppDatabase(NativeDatabase.memory());
      final remote = AppDatabase(NativeDatabase.memory());
      final drive = _FakeDrive();
      final storage = _FakeVaultStorage();
      addTearDown(database.close);
      addTearDown(remote.close);
      final container = ProviderContainer(
        overrides: [
          databaseProvider.overrideWithValue(database),
          googleDriveServiceProvider.overrideWithValue(drive),
          vaultStorageProvider.overrideWithValue(storage),
        ],
      );
      addTearDown(container.dispose);

      final crypto = VaultCrypto(
        memoryKib: 16 * 1024,
        iterations: 2,
        parallelism: 1,
      );
      final vaultA = await crypto.createVault(password: 'senha-cofre-a');
      final vaultB = await crypto.createVault(password: 'senha-cofre-b');
      storage.metadata = vaultA.metadata;
      await database.createNote(
        title: 'Nota do cofre A',
        content: _delta('local'),
      );
      await remote.createNote(title: 'Nota do cofre B', content: _delta('b'));
      final bytes = await SnapshotFile.seal(
        document: await SnapshotDocument.capture(remote),
        metadata: vaultB.metadata,
        masterKey: vaultB.masterKey,
      );
      final foreignManifest = await SyncManifestFile.seal(
        manifest: SyncManifest(
          vaultId: vaultA.metadata.vaultId,
          sequence: 5,
          updatedAt: DateTime.now(),
          deviceId: 'outro',
          snapshotCount: 0,
          deltaCount: 0,
        ),
        masterKey: vaultA.masterKey,
      );
      drive.manifestBytes = foreignManifest;

      await _waitUntilReady(container);
      await _waitForVaultMetadata(container, vaultA.metadata.vaultId);
      await container
          .read(backupControllerProvider.notifier)
          .restoreBytes(bytes: bytes, password: 'senha-cofre-b');

      expect(drive.manifestBytes, same(foreignManifest));
      expect(drive.uploadedMetadata, isNull);
      expect(storage.metadata?.vaultId, vaultB.metadata.vaultId);
    },
  );

  test(
    'native restore rolls back the database when vault adoption fails',
    () async {
      final database = AppDatabase(NativeDatabase.memory());
      final remote = AppDatabase(NativeDatabase.memory());
      final drive = _FakeDrive();
      final storage = _FakeVaultStorage();
      addTearDown(database.close);
      addTearDown(remote.close);
      final container = ProviderContainer(
        overrides: [
          databaseProvider.overrideWithValue(database),
          googleDriveServiceProvider.overrideWithValue(drive),
          vaultStorageProvider.overrideWithValue(storage),
        ],
      );
      addTearDown(container.dispose);

      final crypto = VaultCrypto(
        memoryKib: 16 * 1024,
        iterations: 2,
        parallelism: 1,
      );
      final vaultA = await crypto.createVault(password: 'senha-cofre-a');
      final vaultB = await crypto.createVault(password: 'senha-cofre-b');
      storage.metadata = vaultA.metadata;
      await database.createNote(
        title: 'Nota do cofre A',
        content: _delta('local'),
      );
      await database.addRecoveryPoint(
        reason: 'Ponto do cofre A',
        data: Uint8List.fromList([1]),
        noteCount: 1,
        attachmentCount: 0,
      );
      await remote.createNote(title: 'Nota do cofre B', content: _delta('b'));
      final bytes = await SnapshotFile.seal(
        document: await SnapshotDocument.capture(remote),
        metadata: vaultB.metadata,
        masterKey: vaultB.masterKey,
      );

      await _waitUntilReady(container);
      await _waitForVaultMetadata(container, vaultA.metadata.vaultId);
      storage.failWriteMetadata = true;
      await expectLater(
        container
            .read(backupControllerProvider.notifier)
            .restoreBytes(bytes: bytes, password: 'senha-cofre-b'),
        throwsA(
          anyOf(
            isA<VaultUnlockException>(),
            isA<StateError>(),
            isA<Exception>(),
          ),
        ),
      );

      final titles = (await database.allNotes()).map((note) => note.title);
      expect(titles, contains('Nota do cofre A'));
      expect(titles, isNot(contains('Nota do cofre B')));
      expect(await database.allRecoveryPoints(), hasLength(1));
      expect(storage.metadata?.vaultId, vaultA.metadata.vaultId);
      expect(
        container.read(vaultControllerProvider).metadata?.vaultId,
        vaultA.metadata.vaultId,
      );
      expect(drive.manifestBytes, isNull);
    },
  );

  test('a local backup does not delay the cloud snapshot after 24h', () async {
    final database = AppDatabase(NativeDatabase.memory());
    final drive = _FakeDrive();
    addTearDown(database.close);
    final container = ProviderContainer(
      overrides: [
        databaseProvider.overrideWithValue(database),
        googleDriveServiceProvider.overrideWithValue(drive),
      ],
    );
    addTearDown(container.dispose);

    final crypto = VaultCrypto(
      memoryKib: 16 * 1024,
      iterations: 2,
      parallelism: 1,
    );
    final creation = await crypto.createVault(password: 'senha-local');
    final session = VaultSession(
      metadata: creation.metadata,
      masterKey: creation.masterKey,
    );
    await _waitUntilReady(container);
    final controller = container.read(backupControllerProvider.notifier);
    expect(await controller.createBackup(session), isTrue);

    final oldName = drive.snapshots.keys.single;
    final oldBytes = drive.snapshots.remove(oldName)!;
    drive.snapshotDates.remove(oldName);
    drive.snapshots['old.fnec'] = oldBytes;
    drive.snapshotDates['old.fnec'] = DateTime.now().subtract(
      const Duration(hours: 30),
    );
    await database.setSetting(
      'lastCloudSnapshotAt',
      DateTime.now()
          .subtract(const Duration(hours: 30))
          .toUtc()
          .toIso8601String(),
    );
    await database.setSetting(
      'lastSyncAt',
      DateTime.now().toUtc().toIso8601String(),
    );
    await controller.markLocalBackup(128);
    expect(await controller.syncNow(session), isTrue);
    expect(drive.snapshots, hasLength(2));
  });

  test('createBackup does not overwrite another vault manifest', () async {
    final database = AppDatabase(NativeDatabase.memory());
    final drive = _FakeDrive();
    addTearDown(database.close);
    final container = ProviderContainer(
      overrides: [
        databaseProvider.overrideWithValue(database),
        googleDriveServiceProvider.overrideWithValue(drive),
      ],
    );
    addTearDown(container.dispose);

    final crypto = VaultCrypto(
      memoryKib: 16 * 1024,
      iterations: 2,
      parallelism: 1,
    );
    final creation = await crypto.createVault(password: 'senha-a');
    final other = await crypto.createVault(password: 'senha-b');
    final session = VaultSession(
      metadata: creation.metadata,
      masterKey: creation.masterKey,
    );
    final foreignManifest = await SyncManifestFile.seal(
      manifest: SyncManifest(
        vaultId: other.metadata.vaultId,
        sequence: 5,
        updatedAt: DateTime.now(),
        deviceId: 'outro',
        snapshotCount: 0,
        deltaCount: 0,
      ),
      masterKey: other.masterKey,
    );
    drive.manifestBytes = foreignManifest;
    await _waitUntilReady(container);

    final ok = await container
        .read(backupControllerProvider.notifier)
        .createBackup(session);
    expect(ok, isFalse);
    expect(container.read(backupControllerProvider).error, isNotNull);
    expect(drive.snapshots, isEmpty);
    expect(drive.uploadedMetadata, isNull);
    expect(drive.manifestBytes, same(foreignManifest));
  });

  test('createBackup repairs a corrupt manifest', () async {
    final database = AppDatabase(NativeDatabase.memory());
    final drive = _FakeDrive()..manifestBytes = Uint8List.fromList([1, 2, 3]);
    addTearDown(database.close);
    final container = ProviderContainer(
      overrides: [
        databaseProvider.overrideWithValue(database),
        googleDriveServiceProvider.overrideWithValue(drive),
      ],
    );
    addTearDown(container.dispose);

    final crypto = VaultCrypto(
      memoryKib: 16 * 1024,
      iterations: 2,
      parallelism: 1,
    );
    final creation = await crypto.createVault(password: 'senha-corrompido');
    final session = VaultSession(
      metadata: creation.metadata,
      masterKey: creation.masterKey,
    );
    await _waitUntilReady(container);

    expect(
      await container
          .read(backupControllerProvider.notifier)
          .createBackup(session),
      isTrue,
    );
    expect(drive.snapshots, hasLength(1));
    final manifest = await SyncManifestFile.parse(drive.manifestBytes!)
        .open(creation.masterKey);
    expect(manifest.vaultId, creation.metadata.vaultId);
  });

  test('reschedules reminders merged from a remote sync', () async {
    final database = AppDatabase(NativeDatabase.memory());
    final remote = AppDatabase(NativeDatabase.memory());
    final drive = _FakeDrive();
    final scheduler = _FakeReminderScheduler();
    addTearDown(database.close);
    addTearDown(remote.close);
    final container = ProviderContainer(
      overrides: [
        databaseProvider.overrideWithValue(database),
        googleDriveServiceProvider.overrideWithValue(drive),
        reminderServiceProvider.overrideWithValue(
          ReminderService(database: database, scheduler: scheduler),
        ),
      ],
    );
    addTearDown(container.dispose);

    final crypto = VaultCrypto(
      memoryKib: 16 * 1024,
      iterations: 2,
      parallelism: 1,
    );
    final creation = await crypto.createVault(password: 'senha-lembrete');
    final session = VaultSession(
      metadata: creation.metadata,
      masterKey: creation.masterKey,
    );
    final remoteNote = await remote.createNote(
      title: 'Lembrete remoto',
      content: '[{"insert":"texto\\n"}]',
    );
    await remote.createReminder(
      noteId: remoteNote,
      remindAt: DateTime.utc(2027, 5, 1),
      message: 'Revisar',
    );
    drive.snapshots['remoto.fnec'] = await SnapshotFile.seal(
      document: await SnapshotDocument.capture(remote),
      metadata: creation.metadata,
      masterKey: creation.masterKey,
    );

    await _waitUntilReady(container);
    expect(
      await container.read(backupControllerProvider.notifier).syncNow(session),
      isTrue,
    );
    expect(scheduler.cancelAllCalls, greaterThan(0));
    expect(scheduler.scheduled, hasLength(1));
    expect((await database.allReminders()).single.message, 'Revisar');
  });

  test('downloads the snapshot when it is newer than the last sync', () async {
    final database = AppDatabase(NativeDatabase.memory());
    final remote = AppDatabase(NativeDatabase.memory());
    final drive = _FakeDrive();
    addTearDown(database.close);
    addTearDown(remote.close);
    final container = ProviderContainer(
      overrides: [
        databaseProvider.overrideWithValue(database),
        googleDriveServiceProvider.overrideWithValue(drive),
      ],
    );
    addTearDown(container.dispose);

    final crypto = VaultCrypto(
      memoryKib: 16 * 1024,
      iterations: 2,
      parallelism: 1,
    );
    final creation = await crypto.createVault(password: 'senha-bootstrap');
    final session = VaultSession(
      metadata: creation.metadata,
      masterKey: creation.masterKey,
    );

    await database.createNote(
      title: 'Local',
      content: '[{"insert":"local\\n"}]',
    );
    await remote.createNote(
      title: 'Veio do snapshot',
      content: '[{"insert":"remoto\\n"}]',
    );
    drive.snapshots['novo.fnec'] = await SnapshotFile.seal(
      document: await SnapshotDocument.capture(remote),
      metadata: creation.metadata,
      masterKey: creation.masterKey,
    );
    drive.snapshotDates['novo.fnec'] = DateTime.now();
    await database.setSetting(
      'lastSyncAt',
      DateTime.now()
          .subtract(const Duration(hours: 2))
          .toUtc()
          .toIso8601String(),
    );

    await _waitUntilReady(container);
    expect(
      await container.read(backupControllerProvider.notifier).syncNow(session),
      isTrue,
    );
    final titles = (await database.allNotes()).map((note) => note.title);
    expect(titles, contains('Veio do snapshot'));
  });

  test('removes only old deltas covered by a snapshot', () async {
    final database = AppDatabase(NativeDatabase.memory());
    final drive = _FakeDrive();
    addTearDown(database.close);
    final container = ProviderContainer(
      overrides: [
        databaseProvider.overrideWithValue(database),
        googleDriveServiceProvider.overrideWithValue(drive),
      ],
    );
    addTearDown(container.dispose);

    final crypto = VaultCrypto(
      memoryKib: 16 * 1024,
      iterations: 2,
      parallelism: 1,
    );
    final creation = await crypto.createVault(password: 'senha-deltas');
    final session = VaultSession(
      metadata: creation.metadata,
      masterKey: creation.masterKey,
    );

    final now = DateTime.now();
    await database.setSetting('deltaRetentionDays', '30');
    await database.setSetting('lastSyncAt', now.toUtc().toIso8601String());
    await database.setSetting(
      'appliedDeltaFiles',
      jsonEncode(['old.fnec', 'recent.fnec']),
    );
    drive.snapshots['snap.fnec'] = Uint8List(0);
    drive.snapshotDates['snap.fnec'] = now.subtract(const Duration(days: 40));
    drive.deltas['old.fnec'] = Uint8List(0);
    drive.deltaDates['old.fnec'] = now.subtract(const Duration(days: 35));
    drive.deltas['recent.fnec'] = Uint8List(0);
    drive.deltaDates['recent.fnec'] = now.subtract(const Duration(days: 1));

    await _waitUntilReady(container);
    expect(
      await container.read(backupControllerProvider.notifier).syncNow(session),
      isTrue,
    );

    expect(drive.deltas.containsKey('old.fnec'), isFalse);
    expect(drive.deltas.containsKey('recent.fnec'), isTrue);
  });

  test('does not prune old deltas no snapshot covers', () async {
    final database = AppDatabase(NativeDatabase.memory());
    final drive = _FakeDrive();
    addTearDown(database.close);
    final container = ProviderContainer(
      overrides: [
        databaseProvider.overrideWithValue(database),
        googleDriveServiceProvider.overrideWithValue(drive),
      ],
    );
    addTearDown(container.dispose);

    final crypto = VaultCrypto(
      memoryKib: 16 * 1024,
      iterations: 2,
      parallelism: 1,
    );
    final creation = await crypto.createVault(password: 'senha-cobertura');
    final session = VaultSession(
      metadata: creation.metadata,
      masterKey: creation.masterKey,
    );
    final deviceId = await database.getOrCreateDeviceId();
    final ownDelta = '${deviceId}_old.fnec';

    final now = DateTime.now();
    await database.setSetting('deltaRetentionDays', '30');
    await database.setSetting('lastSyncAt', now.toUtc().toIso8601String());
    // Only the covered delta was applied before the snapshot capture that
    // this sync uploads; the own old delta was never applied anywhere.
    await database.setSetting(
      'appliedDeltaFiles',
      jsonEncode(['covered.fnec']),
    );
    drive.snapshots['snap.fnec'] = Uint8List(0);
    drive.snapshotDates['snap.fnec'] = now.subtract(const Duration(days: 40));
    drive.deltas['covered.fnec'] = Uint8List(0);
    drive.deltaDates['covered.fnec'] = now.subtract(const Duration(days: 35));
    drive.deltas[ownDelta] = Uint8List(0);
    drive.deltaDates[ownDelta] = now.subtract(const Duration(days: 35));

    await _waitUntilReady(container);
    expect(
      await container.read(backupControllerProvider.notifier).syncNow(session),
      isTrue,
    );

    // Covered + old enough: pruned. Old but uncovered: retained, because
    // no snapshot proves its changes are contained anywhere else.
    expect(drive.deltas.containsKey('covered.fnec'), isFalse);
    expect(drive.deltas.containsKey(ownDelta), isTrue);
  });

  test(
    'manifest is published before pruning and prune failures warn',
    () async {
      final database = AppDatabase(NativeDatabase.memory());
      final drive = _FakeDrive();
      addTearDown(database.close);
      final container = ProviderContainer(
        overrides: [
          databaseProvider.overrideWithValue(database),
          googleDriveServiceProvider.overrideWithValue(drive),
        ],
      );
      addTearDown(container.dispose);

      final crypto = VaultCrypto(
        memoryKib: 16 * 1024,
        iterations: 2,
        parallelism: 1,
      );
      final creation = await crypto.createVault(password: 'senha-prune');
      final session = VaultSession(
        metadata: creation.metadata,
        masterKey: creation.masterKey,
      );

      await database.setSetting('backupRetentionCount', '1');
      final now = DateTime.now();
      // Valid sealed snapshots, so they are listed in the manifest and
      // retention pruning actually attempts (and fails) to delete.
      final oldDocument = await SnapshotDocument.capture(database);
      for (var i = 0; i < 3; i++) {
        drive.snapshots['old$i.fnec'] = await SnapshotFile.seal(
          document: oldDocument,
          metadata: creation.metadata,
          masterKey: creation.masterKey,
        );
        drive.snapshotDates['old$i.fnec'] = now.subtract(Duration(days: i + 1));
      }
      drive.failDeletes = true;

      await _waitUntilReady(container);
      final ok = await container
          .read(backupControllerProvider.notifier)
          .createBackup(session);
      expect(ok, isTrue);
      // The manifest went out first, so other devices can see the new backup
      // even though every retention delete failed.
      expect(drive.manifestBytes, isNotNull);
      expect(
        container.read(backupControllerProvider).message,
        contains('cleanup failed'),
      );
    },
  );

  test('createBackup refuses to overwrite another vault on Drive', () async {
    final database = AppDatabase(NativeDatabase.memory());
    final drive = _FakeDrive();
    addTearDown(database.close);
    final container = ProviderContainer(
      overrides: [
        databaseProvider.overrideWithValue(database),
        googleDriveServiceProvider.overrideWithValue(drive),
      ],
    );
    addTearDown(container.dispose);

    final crypto = VaultCrypto(
      memoryKib: 16 * 1024,
      iterations: 2,
      parallelism: 1,
    );
    final creation = await crypto.createVault(password: 'senha-dono');
    final other = await crypto.createVault(password: 'senha-outro');
    final session = VaultSession(
      metadata: creation.metadata,
      masterKey: creation.masterKey,
    );
    drive.remoteMetadata = other.metadata;

    await _waitUntilReady(container);
    final ok = await container
        .read(backupControllerProvider.notifier)
        .createBackup(session);
    expect(ok, isFalse);
    expect(drive.uploadedMetadata, isNull);
    expect(
      container.read(backupControllerProvider).error,
      contains('outro cofre'),
    );
  });

  test(
    'createBackup does not repair a manifest sealed for another vault',
    () async {
      final database = AppDatabase(NativeDatabase.memory());
      final drive = _FakeDrive();
      addTearDown(database.close);
      final container = ProviderContainer(
        overrides: [
          databaseProvider.overrideWithValue(database),
          googleDriveServiceProvider.overrideWithValue(drive),
        ],
      );
      addTearDown(container.dispose);

      final crypto = VaultCrypto(
        memoryKib: 16 * 1024,
        iterations: 2,
        parallelism: 1,
      );
      final creation = await crypto.createVault(password: 'senha-dono');
      final other = await crypto.createVault(password: 'senha-outro');
      final session = VaultSession(
        metadata: creation.metadata,
        masterKey: creation.masterKey,
      );
      drive.manifestBytes = await SyncManifestFile.seal(
        manifest: SyncManifest(
          vaultId: other.metadata.vaultId,
          sequence: 3,
          updatedAt: DateTime.now(),
          deviceId: 'other-device',
          snapshotCount: 0,
          deltaCount: 0,
        ),
        masterKey: other.masterKey,
      );
      final originalManifest = drive.manifestBytes;

      await _waitUntilReady(container);
      final ok = await container
          .read(backupControllerProvider.notifier)
          .createBackup(session);
      expect(ok, isFalse);
      expect(drive.manifestBytes, originalManifest);
    },
  );

  test('refuses to sync when the cloud appears to have rolled back', () async {
    final database = AppDatabase(NativeDatabase.memory());
    final drive = _FakeDrive();
    addTearDown(database.close);
    final container = ProviderContainer(
      overrides: [
        databaseProvider.overrideWithValue(database),
        googleDriveServiceProvider.overrideWithValue(drive),
      ],
    );
    addTearDown(container.dispose);

    final crypto = VaultCrypto(
      memoryKib: 16 * 1024,
      iterations: 2,
      parallelism: 1,
    );
    final creation = await crypto.createVault(password: 'senha-rollback');
    final session = VaultSession(
      metadata: creation.metadata,
      masterKey: creation.masterKey,
    );

    await database.createNote(
      title: 'Local segura',
      content: '[{"insert":"local\\n"}]',
    );
    await database.setSetting('syncManifestSequence', '200');
    drive.manifestBytes = await SyncManifestFile.seal(
      manifest: SyncManifest(
        vaultId: creation.metadata.vaultId,
        sequence: 100,
        updatedAt: DateTime.now(),
        deviceId: 'outro',
        snapshotCount: 0,
        deltaCount: 0,
      ),
      masterKey: creation.masterKey,
    );

    await _waitUntilReady(container);
    expect(
      await container.read(backupControllerProvider.notifier).syncNow(session),
      isFalse,
    );
    expect(container.read(backupControllerProvider).error, isNotNull);
    expect(
      (await database.allNotes()).any((note) => note.title == 'Local segura'),
      isTrue,
    );
    expect(drive.snapshots, isEmpty);
    expect(drive.deltas, isEmpty);
  });

  test('refuses to sync when the manifest has disappeared', () async {
    final database = AppDatabase(NativeDatabase.memory());
    final drive = _FakeDrive();
    addTearDown(database.close);
    final container = ProviderContainer(
      overrides: [
        databaseProvider.overrideWithValue(database),
        googleDriveServiceProvider.overrideWithValue(drive),
      ],
    );
    addTearDown(container.dispose);

    final crypto = VaultCrypto(
      memoryKib: 16 * 1024,
      iterations: 2,
      parallelism: 1,
    );
    final creation = await crypto.createVault(password: 'senha-sem-manifesto');
    final session = VaultSession(
      metadata: creation.metadata,
      masterKey: creation.masterKey,
    );
    await database.setSetting('syncManifestSequence', '10');

    await _waitUntilReady(container);
    expect(
      await container.read(backupControllerProvider.notifier).syncNow(session),
      isFalse,
    );
    expect(container.read(backupControllerProvider).error, isNotNull);
  });

  test('writes an authenticated manifest after syncing', () async {
    final database = AppDatabase(NativeDatabase.memory());
    final drive = _FakeDrive();
    addTearDown(database.close);
    final container = ProviderContainer(
      overrides: [
        databaseProvider.overrideWithValue(database),
        googleDriveServiceProvider.overrideWithValue(drive),
      ],
    );
    addTearDown(container.dispose);

    final crypto = VaultCrypto(
      memoryKib: 16 * 1024,
      iterations: 2,
      parallelism: 1,
    );
    final creation = await crypto.createVault(password: 'senha-manifesto');
    final session = VaultSession(
      metadata: creation.metadata,
      masterKey: creation.masterKey,
    );

    await _waitUntilReady(container);
    expect(
      await container.read(backupControllerProvider.notifier).syncNow(session),
      isTrue,
    );
    final bytes = drive.manifestBytes;
    expect(bytes, isNotNull);
    final manifest = await SyncManifestFile.parse(bytes!)
        .open(creation.masterKey);
    expect(manifest.vaultId, creation.metadata.vaultId);
    expect(manifest.sequence, greaterThan(0));
    expect(manifest.formatVersion, SyncManifest.currentFormatVersion);
    expect(manifest.artifacts, isNotEmpty);
    expect(
      manifest.artifacts.every(
        (artifact) => RegExp(r'^[0-9a-f]{64}$').hasMatch(artifact.sha256),
      ),
      isTrue,
    );
    expect(
      int.parse(await database.getSetting('syncManifestSequence') ?? '0'),
      manifest.sequence,
    );
  });

  test('manifest records the vault metadata hash and version', () async {
    final database = AppDatabase(NativeDatabase.memory());
    final drive = _FakeDrive();
    addTearDown(database.close);
    final container = ProviderContainer(
      overrides: [
        databaseProvider.overrideWithValue(database),
        googleDriveServiceProvider.overrideWithValue(drive),
      ],
    );
    addTearDown(container.dispose);

    final crypto = VaultCrypto(
      memoryKib: 16 * 1024,
      iterations: 2,
      parallelism: 1,
    );
    final creation = await crypto.createVault(password: 'senha-meta');
    final session = VaultSession(
      metadata: creation.metadata,
      masterKey: creation.masterKey,
    );

    await _waitUntilReady(container);
    expect(
      await container.read(backupControllerProvider.notifier).syncNow(session),
      isTrue,
    );
    final manifest = await SyncManifestFile.parse(drive.manifestBytes!)
        .open(creation.masterKey);
    expect(
      manifest.vaultMetadataSha256,
      vaultMetadataSha256(creation.metadata),
    );
    expect(manifest.vaultMetadataVersion, creation.metadata.metadataVersion);
  });

  test('sync refuses a rolled-back vault.json', () async {
    final database = AppDatabase(NativeDatabase.memory());
    final drive = _FakeDrive();
    addTearDown(database.close);
    final container = ProviderContainer(
      overrides: [
        databaseProvider.overrideWithValue(database),
        googleDriveServiceProvider.overrideWithValue(drive),
      ],
    );
    addTearDown(container.dispose);

    final crypto = VaultCrypto(
      memoryKib: 16 * 1024,
      iterations: 2,
      parallelism: 1,
    );
    final creation = await crypto.createVault(password: 'senha-antiga-1');
    final rotated = await crypto.rewrapPassword(
      metadata: creation.metadata,
      masterKey: creation.masterKey,
      newPassword: 'senha-nova-123',
    );
    expect(rotated.metadataVersion, creation.metadata.metadataVersion + 1);
    final session = VaultSession(
      metadata: rotated,
      masterKey: creation.masterKey,
    );

    // Drive holds the pre-rotation vault.json; the manifest records the
    // rotated metadata that a later sync (on another device) published.
    drive.remoteMetadata = creation.metadata;
    drive.manifestBytes = await SyncManifestFile.seal(
      manifest: SyncManifest(
        vaultId: rotated.vaultId,
        sequence: 10,
        updatedAt: DateTime.utc(2026, 1, 1),
        deviceId: 'outro-aparelho',
        snapshotCount: 0,
        deltaCount: 0,
        vaultMetadataSha256: vaultMetadataSha256(rotated),
        vaultMetadataVersion: rotated.metadataVersion,
      ),
      masterKey: creation.masterKey,
    );

    await _waitUntilReady(container);
    final ok = await container
        .read(backupControllerProvider.notifier)
        .syncNow(session);
    expect(ok, isFalse);
    expect(drive.uploadedMetadata, isNull);
    expect(
      container.read(backupControllerProvider).error,
      contains('old copy of the vault metadata'),
    );
  });

  test(
    'createBackup refuses when Drive metadata is newer than this device',
    () async {
      final database = AppDatabase(NativeDatabase.memory());
      final drive = _FakeDrive();
      addTearDown(database.close);
      final container = ProviderContainer(
        overrides: [
          databaseProvider.overrideWithValue(database),
          googleDriveServiceProvider.overrideWithValue(drive),
        ],
      );
      addTearDown(container.dispose);

      final crypto = VaultCrypto(
        memoryKib: 16 * 1024,
        iterations: 2,
        parallelism: 1,
      );
      final creation = await crypto.createVault(password: 'senha-atual-1');
      final rotated = await crypto.rewrapPassword(
        metadata: creation.metadata,
        masterKey: creation.masterKey,
        newPassword: 'senha-trocada-1',
      );
      final session = VaultSession(
        metadata: creation.metadata,
        masterKey: creation.masterKey,
      );
      drive.remoteMetadata = rotated;

      await _waitUntilReady(container);
      final ok = await container
          .read(backupControllerProvider.notifier)
          .createBackup(session);
      expect(ok, isFalse);
      expect(drive.uploadedMetadata, isNull);
      expect(
        container.read(backupControllerProvider).error,
        contains('is newer than on this device'),
      );
    },
  );

  test('deletes a remote backup', () async {
    final database = AppDatabase(NativeDatabase.memory());
    final drive = _FakeDrive();
    addTearDown(database.close);
    final container = ProviderContainer(
      overrides: [
        databaseProvider.overrideWithValue(database),
        googleDriveServiceProvider.overrideWithValue(drive),
      ],
    );
    addTearDown(container.dispose);

    drive.snapshots['antigo.fnec'] = Uint8List.fromList([1, 2, 3]);
    await _waitUntilReady(container);
    final controller = container.read(backupControllerProvider.notifier);
    expect(await controller.deleteBackup('antigo.fnec'), isTrue);
    expect(drive.snapshots, isEmpty);
  });

  test('syncs incremental deltas between two devices', () async {
    final dbA = AppDatabase(NativeDatabase.memory());
    final dbB = AppDatabase(NativeDatabase.memory());
    final drive = _FakeDrive();
    addTearDown(dbA.close);
    addTearDown(dbB.close);
    final containerA = ProviderContainer(
      overrides: [
        databaseProvider.overrideWithValue(dbA),
        googleDriveServiceProvider.overrideWithValue(drive),
      ],
    );
    final containerB = ProviderContainer(
      overrides: [
        databaseProvider.overrideWithValue(dbB),
        googleDriveServiceProvider.overrideWithValue(drive),
      ],
    );
    addTearDown(containerA.dispose);
    addTearDown(containerB.dispose);

    final crypto = VaultCrypto(
      memoryKib: 16 * 1024,
      iterations: 2,
      parallelism: 1,
    );
    final creation = await crypto.createVault(password: 'senha-delta');
    final session = VaultSession(
      metadata: creation.metadata,
      masterKey: creation.masterKey,
    );

    await dbA.createNote(title: 'Nota do A', content: '[{"insert":"A\\n"}]');
    await _waitUntilReady(containerA);
    expect(
      await containerA.read(backupControllerProvider.notifier).syncNow(session),
      isTrue,
    );
    expect(drive.deltas, isNotEmpty);

    await _waitUntilReady(containerB);
    expect(
      await containerB.read(backupControllerProvider.notifier).syncNow(session),
      isTrue,
    );
    expect(
      (await dbB.allNotes()).any((note) => note.title == 'Nota do A'),
      isTrue,
    );

    await dbB.createNote(title: 'Nota do B', content: '[{"insert":"B\\n"}]');
    expect(
      await containerB.read(backupControllerProvider.notifier).syncNow(session),
      isTrue,
    );
    expect(
      await containerA.read(backupControllerProvider.notifier).syncNow(session),
      isTrue,
    );
    expect(
      (await dbA.allNotes()).any((note) => note.title == 'Nota do B'),
      isTrue,
    );
  });

  test('keeps only the configured number of full backups', () async {
    final database = AppDatabase(NativeDatabase.memory());
    final drive = _FakeDrive();
    addTearDown(database.close);
    final container = ProviderContainer(
      overrides: [
        databaseProvider.overrideWithValue(database),
        googleDriveServiceProvider.overrideWithValue(drive),
      ],
    );
    addTearDown(container.dispose);

    await database.setSetting('backupRetentionCount', '2');

    final crypto = VaultCrypto(
      memoryKib: 16 * 1024,
      iterations: 2,
      parallelism: 1,
    );
    final creation = await crypto.createVault(password: 'senha-retencao');
    final session = VaultSession(
      metadata: creation.metadata,
      masterKey: creation.masterKey,
    );

    // Old backups are valid sealed snapshots: a garbage/unverifiable
    // file is never blessed into the manifest, so it is (deliberately)
    // never pruned either.
    final oldDocument = await SnapshotDocument.capture(database);
    for (var index = 0; index < 3; index++) {
      drive.snapshots['antigo_$index.fnec'] = await SnapshotFile.seal(
        document: oldDocument,
        metadata: creation.metadata,
        masterKey: creation.masterKey,
      );
      drive.snapshotDates['antigo_$index.fnec'] = DateTime.now().subtract(
        Duration(days: index + 1),
      );
    }

    await _waitUntilReady(container);
    expect(
      await container
          .read(backupControllerProvider.notifier)
          .createBackup(session),
      isTrue,
    );
    expect(drive.snapshots.length, 2);
  });

  test(
    'does not refresh on startup without a saved Drive authorization',
    () async {
      final database = AppDatabase(NativeDatabase.memory());
      final drive = _FakeDrive()..hasSavedSessionResult = false;
      addTearDown(database.close);
      final container = ProviderContainer(
        overrides: [
          databaseProvider.overrideWithValue(database),
          googleDriveServiceProvider.overrideWithValue(drive),
        ],
      );
      addTearDown(container.dispose);

      container.read(backupControllerProvider);
      await Future<void>.delayed(const Duration(milliseconds: 50));

      final state = container.read(backupControllerProvider);
      expect(state.connected, isFalse);
      expect(state.accountEmail, isNull);
      expect(drive.listSnapshotsCalls, 0);
    },
  );

  test(
    'repeated syncs on the same device do not create false conflicts',
    () async {
      final database = AppDatabase(NativeDatabase.memory());
      final drive = _FakeDrive();
      addTearDown(database.close);
      final container = ProviderContainer(
        overrides: [
          databaseProvider.overrideWithValue(database),
          googleDriveServiceProvider.overrideWithValue(drive),
        ],
      );
      addTearDown(container.dispose);

      final crypto = VaultCrypto(
        memoryKib: 16 * 1024,
        iterations: 2,
        parallelism: 1,
      );
      final creation = await crypto.createVault(password: 'senha-mesmo');
      final session = VaultSession(
        metadata: creation.metadata,
        masterKey: creation.masterKey,
      );
      final noteId = await database.createNote(
        title: 'Mesmo aparelho',
        content: '[{"insert":"v0\\n"}]',
      );
      await _waitUntilReady(container);
      final controller = container.read(backupControllerProvider.notifier);

      for (var version = 1; version <= 3; version++) {
        await database.updateNoteContent(noteId, '[{"insert":"v$version\\n"}]');
        expect(await controller.syncNow(session), isTrue);
      }

      expect(await database.unresolvedConflictCount(), 0);
      final notes = await database.allNotes();
      expect(notes.where((note) => note.title.contains('conflito')), isEmpty);
      expect((await database.getNote(noteId))?.content, contains('v3'));
    },
  );

  test(
    'returns to disconnected state when Drive authorization is lost',
    () async {
      final database = AppDatabase(NativeDatabase.memory());
      final drive = _FakeDrive();
      addTearDown(database.close);
      final container = ProviderContainer(
        overrides: [
          databaseProvider.overrideWithValue(database),
          googleDriveServiceProvider.overrideWithValue(drive),
        ],
      );
      addTearDown(container.dispose);

      await _waitUntilReady(container);
      expect(container.read(backupControllerProvider).connected, isTrue);
      drive.listSnapshotsError = const GoogleAuthException(
        'A sessão do Google expirou. Entre novamente.',
      );

      await container.read(backupControllerProvider.notifier).refresh();

      final state = container.read(backupControllerProvider);
      expect(state.connected, isFalse);
      expect(state.accountEmail, isNull);
      expect(state.error, isNotNull);
    },
  );

  test(
    'keeps a table created on Android after syncing Mac and Android',
    () async {
      final android = AppDatabase(NativeDatabase.memory());
      final mac = AppDatabase(NativeDatabase.memory());
      final drive = _FakeDrive();
      addTearDown(android.close);
      addTearDown(mac.close);
      final androidContainer = ProviderContainer(
        overrides: [
          databaseProvider.overrideWithValue(android),
          googleDriveServiceProvider.overrideWithValue(drive),
        ],
      );
      final macContainer = ProviderContainer(
        overrides: [
          databaseProvider.overrideWithValue(mac),
          googleDriveServiceProvider.overrideWithValue(drive),
        ],
      );
      addTearDown(androidContainer.dispose);
      addTearDown(macContainer.dispose);

      final crypto = VaultCrypto(
        memoryKib: 16 * 1024,
        iterations: 2,
        parallelism: 1,
      );
      final creation = await crypto.createVault(password: 'senha-tabela');
      final session = VaultSession(
        metadata: creation.metadata,
        masterKey: creation.masterKey,
      );
      await _waitUntilReady(androidContainer);
      await _waitUntilReady(macContainer);
      final androidController = androidContainer.read(
        backupControllerProvider.notifier,
      );
      final macController = macContainer.read(
        backupControllerProvider.notifier,
      );

      final noteId = await android.createNote(
        title: 'Planejamento',
        content: _delta('versão inicial'),
      );
      expect(await androidController.syncNow(session), isTrue);
      expect(await macController.syncNow(session), isTrue);
      expect(
        (await mac.allNotes()).any(
          (note) =>
              note.title == 'Planejamento' &&
              note.content.contains('versão inicial'),
        ),
        isTrue,
      );

      // Two edits/syncs on Android before Mac syncs again: the older delta
      // must not be applied after the newer one and roll the note back.
      await android.updateNoteContent(noteId, _delta('versão intermediária'));
      expect(await androidController.syncNow(session), isTrue);
      final table = NoteTable.empty(rows: 2, columns: 2)
          .withCell(0, 0, 'Nome')
          .withCell(0, 1, 'Valor')
          .withCell(1, 0, 'Ana')
          .withCell(1, 1, '42');
      await android.updateNoteContent(noteId, _tableDelta(table));
      expect(await androidController.syncNow(session), isTrue);

      expect(await macController.syncNow(session), isTrue);
      final macNote = (await mac.allNotes()).firstWhere(
        (note) => note.title == 'Planejamento',
      );
      expect(macNote.content, contains(tableEmbedType));
      expect(macNote.content, contains('Nome'));
      expect(macNote.content, contains('Ana'));
      expect(await mac.unresolvedConflictCount(), 0);
      expect(
        (await mac.allNotes()).where((note) => note.title.contains('conflito')),
        isEmpty,
      );

      expect(await androidController.syncNow(session), isTrue);
      final androidNote = await android.getNote(noteId);
      expect(androidNote?.content, contains(tableEmbedType));
      expect(androidNote?.content, contains('Nome'));
      expect(androidNote?.content, contains('Ana'));
      expect(await android.unresolvedConflictCount(), 0);
      expect(
        (await android.allNotes()).where(
          (note) => note.title.contains('conflito'),
        ),
        isEmpty,
      );
    },
  );

  test(
    'uploads a local edit whose timestamp is older than the last sync',
    () async {
      final first = AppDatabase(NativeDatabase.memory());
      final second = AppDatabase(NativeDatabase.memory());
      final drive = _FakeDrive();
      addTearDown(first.close);
      addTearDown(second.close);
      final firstContainer = ProviderContainer(
        overrides: [
          databaseProvider.overrideWithValue(first),
          googleDriveServiceProvider.overrideWithValue(drive),
        ],
      );
      final secondContainer = ProviderContainer(
        overrides: [
          databaseProvider.overrideWithValue(second),
          googleDriveServiceProvider.overrideWithValue(drive),
        ],
      );
      addTearDown(firstContainer.dispose);
      addTearDown(secondContainer.dispose);

      final crypto = VaultCrypto(
        memoryKib: 16 * 1024,
        iterations: 2,
        parallelism: 1,
      );
      final creation = await crypto.createVault(password: 'senha-relogio');
      final session = VaultSession(
        metadata: creation.metadata,
        masterKey: creation.masterKey,
      );
      await _waitUntilReady(firstContainer);
      await _waitUntilReady(secondContainer);
      final firstController = firstContainer.read(
        backupControllerProvider.notifier,
      );
      final secondController = secondContainer.read(
        backupControllerProvider.notifier,
      );

      final noteId = await first.createNote(
        title: 'Relógio atrasado',
        content: _delta('original'),
      );
      expect(await firstController.syncNow(session), isTrue);
      expect(await secondController.syncNow(session), isTrue);

      await first.updateNoteContent(
        noteId,
        _delta('editada com relógio atrasado'),
        updatedAt: DateTime.now().subtract(const Duration(days: 1)),
      );
      expect(await firstController.syncNow(session), isTrue);
      expect(await secondController.syncNow(session), isTrue);

      final synced = (await second.allNotes()).firstWhere(
        (note) => note.title == 'Relógio atrasado',
      );
      expect(synced.content, contains('editada com relógio atrasado'));
      expect(await second.unresolvedConflictCount(), 0);
    },
  );

  test(
    'separate-database restore failure leaves the previous vault intact',
    () async {
      final database = AppDatabase(NativeDatabase.memory());
      final remote = AppDatabase(NativeDatabase.memory());
      final drive = _FakeDrive();
      final storage = _FakeVaultStorage();
      final installer = _FakeVaultDatabaseInstaller(
        requiresSeparateDatabase: true,
      )..installError = StateError('install failed');
      addTearDown(database.close);
      addTearDown(remote.close);
      final container = ProviderContainer(
        overrides: [
          databaseProvider.overrideWithValue(database),
          googleDriveServiceProvider.overrideWithValue(drive),
          vaultStorageProvider.overrideWithValue(storage),
          vaultDatabaseInstallerProvider.overrideWithValue(installer),
        ],
      );
      addTearDown(container.dispose);

      final crypto = VaultCrypto(
        memoryKib: 16 * 1024,
        iterations: 2,
        parallelism: 1,
      );
      final vaultA = await crypto.createVault(password: 'senha-cofre-a');
      final vaultB = await crypto.createVault(password: 'senha-cofre-b');
      storage.metadata = vaultA.metadata;
      await database.createNote(
        title: 'Nota do cofre A',
        content: _delta('local'),
      );
      await database.addRecoveryPoint(
        reason: 'Ponto do cofre A',
        data: Uint8List.fromList([1]),
        noteCount: 1,
        attachmentCount: 0,
      );
      await remote.createNote(title: 'Nota do cofre B', content: _delta('b'));
      final bytes = await SnapshotFile.seal(
        document: await SnapshotDocument.capture(remote),
        metadata: vaultB.metadata,
        masterKey: vaultB.masterKey,
      );

      await _waitUntilReady(container);
      await _waitForVaultMetadata(container, vaultA.metadata.vaultId);
      await expectLater(
        container
            .read(backupControllerProvider.notifier)
            .restoreBytes(bytes: bytes, password: 'senha-cofre-b'),
        throwsA(
          anyOf(
            isA<VaultUnlockException>(),
            isA<StateError>(),
            isA<Exception>(),
          ),
        ),
      );

      final titles = (await database.allNotes()).map((note) => note.title);
      expect(titles, contains('Nota do cofre A'));
      expect(titles, isNot(contains('Nota do cofre B')));
      expect(await database.allRecoveryPoints(), hasLength(1));
      expect(storage.metadata?.vaultId, vaultA.metadata.vaultId);
      expect(
        container.read(vaultControllerProvider).metadata?.vaultId,
        vaultA.metadata.vaultId,
      );
      expect(storage.clearCachedCalls, 0);
      expect(installer.installCalls, 1);
      expect(installer.reloadCalls, 0);
      expect(drive.manifestBytes, isNull);
    },
  );

  test('rejects a sync delta when restoring a full backup', () async {
    final database = AppDatabase(NativeDatabase.memory());
    final remote = AppDatabase(NativeDatabase.memory());
    final drive = _FakeDrive();
    addTearDown(database.close);
    addTearDown(remote.close);
    final container = ProviderContainer(
      overrides: [
        databaseProvider.overrideWithValue(database),
        googleDriveServiceProvider.overrideWithValue(drive),
      ],
    );
    addTearDown(container.dispose);

    final crypto = VaultCrypto(
      memoryKib: 16 * 1024,
      iterations: 2,
      parallelism: 1,
    );
    final creation = await crypto.createVault(password: 'senha-delta-restore');
    final session = VaultSession(
      metadata: creation.metadata,
      masterKey: creation.masterKey,
    );
    await database.createNote(
      title: 'Nota local',
      content: _delta('preservar'),
    );
    await remote.createNote(title: 'Nota remota', content: _delta('remota'));
    final delta = await SnapshotDocument.captureDelta(remote, since: null);
    final bytes = await SnapshotFile.seal(
      document: delta!,
      metadata: creation.metadata,
      masterKey: creation.masterKey,
    );

    await _waitUntilReady(container);
    await expectLater(
      container
          .read(backupControllerProvider.notifier)
          .restoreBytes(bytes: bytes, session: session),
      throwsA(isA<FormatException>()),
    );

    final titles = (await database.allNotes()).map((note) => note.title);
    expect(titles, contains('Nota local'));
    expect(titles, isNot(contains('Nota remota')));
    expect(await database.allRecoveryPoints(), isEmpty);
    expect(drive.manifestBytes, isNull);
    expect(drive.uploadedMetadata, isNull);
  });

  test('rejects a full snapshot in the incremental delta path', () async {
    final database = AppDatabase(NativeDatabase.memory());
    final remote = AppDatabase(NativeDatabase.memory());
    final drive = _FakeDrive();
    addTearDown(database.close);
    addTearDown(remote.close);
    final container = ProviderContainer(
      overrides: [
        databaseProvider.overrideWithValue(database),
        googleDriveServiceProvider.overrideWithValue(drive),
      ],
    );
    addTearDown(container.dispose);

    final crypto = VaultCrypto(
      memoryKib: 16 * 1024,
      iterations: 2,
      parallelism: 1,
    );
    final creation = await crypto.createVault(password: 'senha-snap-delta');
    final session = VaultSession(
      metadata: creation.metadata,
      masterKey: creation.masterKey,
    );
    await database.createNote(
      title: 'Nota local',
      content: _delta('preservar'),
    );
    await remote.createNote(title: 'Nota remota', content: _delta('remota'));
    final bytes = await SnapshotFile.seal(
      document: await SnapshotDocument.capture(remote),
      metadata: creation.metadata,
      masterKey: creation.masterKey,
    );
    drive.deltas['remote_delta.fnec'] = bytes;
    drive.deltaDates['remote_delta.fnec'] = DateTime.now();

    await _waitUntilReady(container);
    final ok = await container
        .read(backupControllerProvider.notifier)
        .syncNow(session);
    expect(ok, isFalse);
    expect(container.read(backupControllerProvider).error, isNotNull);

    final titles = (await database.allNotes()).map((note) => note.title);
    expect(titles, contains('Nota local'));
    expect(titles, isNot(contains('Nota remota')));
    expect(await database.allRecoveryPoints(), isEmpty);
    expect(await database.getSetting('appliedDeltaFiles'), isNull);
    expect(drive.snapshots, isEmpty);
    expect(drive.manifestBytes, isNull);
  });

  test(
    'imports legacy applied delta names beyond one thousand entries',
    () async {
      final database = AppDatabase(NativeDatabase.memory());
      final drive = _FakeDrive();
      addTearDown(database.close);
      final container = ProviderContainer(
        overrides: [
          databaseProvider.overrideWithValue(database),
          googleDriveServiceProvider.overrideWithValue(drive),
        ],
      );
      addTearDown(container.dispose);

      final crypto = VaultCrypto(
        memoryKib: 16 * 1024,
        iterations: 2,
        parallelism: 1,
      );
      final creation = await crypto.createVault(password: 'senha-cursor');
      final session = VaultSession(
        metadata: creation.metadata,
        masterKey: creation.masterKey,
      );
      final existing = List.generate(1001, (index) => 'delta_$index.fnec');
      // The legacy names resolve against files that exist on Drive, so the
      // import converts them to file IDs in the applied_deltas table.
      for (final name in existing) {
        drive.deltas[name] = Uint8List.fromList([1, 2, 3]);
        drive.deltaDates[name] = DateTime.now();
      }
      await database.setSetting('appliedDeltaFiles', jsonEncode(existing));
      await database.createNote(
        title: 'Nova alteração',
        content: _delta('conteúdo'),
      );
      await _waitUntilReady(container);
      expect(
        await container
            .read(backupControllerProvider.notifier)
            .syncNow(session),
        isTrue,
      );
      final appliedIds = await database.appliedDeltaIds();
      expect(appliedIds, contains('delta_0.fnec'));
      expect(appliedIds.length, greaterThan(1001));
      // All legacy names were resolved (or expired), leaving an empty setting.
      final legacy = jsonDecode(
        await database.getSetting('appliedDeltaFiles') ?? '[]',
      ) as List;
      expect(legacy, isEmpty);
    },
  );

  test('refuses to restore a selective export as a full backup', () async {
    final database = AppDatabase(NativeDatabase.memory());
    final drive = _FakeDrive();
    addTearDown(database.close);
    final container = ProviderContainer(
      overrides: [
        databaseProvider.overrideWithValue(database),
        googleDriveServiceProvider.overrideWithValue(drive),
      ],
    );
    addTearDown(container.dispose);

    final crypto = VaultCrypto(
      memoryKib: 16 * 1024,
      iterations: 2,
      parallelism: 1,
    );
    final creation = await crypto.createVault(password: 'senha-parcial');
    final session = VaultSession(
      metadata: creation.metadata,
      masterKey: creation.masterKey,
    );
    final exportedId = await database.createNote(
      title: 'Exportada',
      content: _delta('vai no subconjunto'),
    );
    await database.createNote(
      title: 'Fica para trás',
      content: _delta('não vai na exportação'),
    );
    final bytes = await SelectiveExportService(database)
        .exportFnec(session: session, noteIds: [exportedId]);
    expect(SnapshotFile.parse(bytes).partial, isTrue);

    await _waitUntilReady(container);
    final controller = container.read(backupControllerProvider.notifier);
    await expectLater(
      controller.restoreBytes(bytes: bytes, session: session),
      throwsA(isA<FormatException>()),
    );
    // Nothing was replaced.
    expect(
      (await database.allNotes()).map((note) => note.title),
      containsAll(['Exportada', 'Fica para trás']),
    );

    final outcome = await controller.restoreBytes(
      bytes: bytes,
      session: session,
      allowPartial: true,
    );
    expect(outcome.noteCount, 1);
    final titles = (await database.allNotes()).map((note) => note.title);
    expect(titles, contains('Exportada'));
    expect(titles, isNot(contains('Fica para trás')));
  });

  test(
    'manifest rejects a replaced snapshot before any local mutation',
    () async {
      final database = AppDatabase(NativeDatabase.memory());
      final currentRemote = AppDatabase(NativeDatabase.memory());
      final oldRemote = AppDatabase(NativeDatabase.memory());
      final drive = _FakeDrive();
      addTearDown(database.close);
      addTearDown(currentRemote.close);
      addTearDown(oldRemote.close);
      final container = ProviderContainer(
        overrides: [
          databaseProvider.overrideWithValue(database),
          googleDriveServiceProvider.overrideWithValue(drive),
        ],
      );
      addTearDown(container.dispose);

      final crypto = VaultCrypto(
        memoryKib: 16 * 1024,
        iterations: 2,
        parallelism: 1,
      );
      final creation = await crypto.createVault(password: 'senha-replay');
      final session = VaultSession(
        metadata: creation.metadata,
        masterKey: creation.masterKey,
      );
      await database.createNote(
        title: 'Nota local',
        content: _delta('preservar'),
      );
      await currentRemote.createNote(
        title: 'Snapshot atual',
        content: _delta('atual'),
      );
      await oldRemote.createNote(
        title: 'Snapshot antigo',
        content: _delta('antigo'),
      );
      final currentBytes = await SnapshotFile.seal(
        document: await SnapshotDocument.capture(currentRemote),
        metadata: creation.metadata,
        masterKey: creation.masterKey,
      );
      final oldBytes = await SnapshotFile.seal(
        document: await SnapshotDocument.capture(oldRemote),
        metadata: creation.metadata,
        masterKey: creation.masterKey,
      );
      drive.snapshots['snap.fnec'] = currentBytes;
      drive.snapshotDates['snap.fnec'] = DateTime.now();
      drive.manifestBytes = await SyncManifestFile.seal(
        manifest: SyncManifest(
          vaultId: creation.metadata.vaultId,
          sequence: 10,
          updatedAt: DateTime.now(),
          deviceId: 'outro',
          snapshotCount: 1,
          deltaCount: 0,
          artifacts: [
            SyncManifestArtifact(
              id: 'snap.fnec',
              name: 'snap.fnec',
              kind: SnapshotDocumentKind.snapshot,
              sha256: sha256.convert(currentBytes).toString(),
              sequence: 10,
            ),
          ],
        ),
        masterKey: creation.masterKey,
      );
      final manifestBefore = drive.manifestBytes!;
      // A malicious provider swaps the valid ciphertext while keeping the
      // authenticated manifest untouched.
      drive.snapshots['snap.fnec'] = oldBytes;

      await _waitUntilReady(container);
      final ok = await container
          .read(backupControllerProvider.notifier)
          .syncNow(session);
      expect(ok, isFalse);
      expect(container.read(backupControllerProvider).error, isNotNull);

      final titles = (await database.allNotes()).map((note) => note.title);
      expect(titles, contains('Nota local'));
      expect(titles, isNot(contains('Snapshot antigo')));
      expect(titles, isNot(contains('Snapshot atual')));
      expect(await database.allRecoveryPoints(), isEmpty);
      expect(await database.getSetting('lastSyncAt'), isNull);
      expect(await database.getSetting('syncManifestSequence'), isNull);
      expect(drive.manifestBytes, same(manifestBefore));
      expect(drive.uploadedMetadata, isNull);
      expect(drive.snapshots['snap.fnec'], same(oldBytes));
    },
  );

  test(
    'tracks backup health across success, failure, and space refresh',
    () async {
      final database = AppDatabase(NativeDatabase.memory());
      final drive = _FakeDrive();
      addTearDown(database.close);
      final container = ProviderContainer(
        overrides: [
          databaseProvider.overrideWithValue(database),
          googleDriveServiceProvider.overrideWithValue(drive),
        ],
      );
      addTearDown(container.dispose);
      final crypto = VaultCrypto(
        memoryKib: 16 * 1024,
        iterations: 2,
        parallelism: 1,
      );
      final creation = await crypto.createVault(password: 'senha-saude');
      final session = VaultSession(
        metadata: creation.metadata,
        masterKey: creation.masterKey,
      );
      await _waitUntilReady(container);
      final controller = container.read(backupControllerProvider.notifier);

      expect(await controller.createBackup(session), isTrue);
      var state = container.read(backupControllerProvider);
      expect(state.lastAttemptAt, isNotNull);
      expect(state.lastSuccessAt, isNotNull);
      expect(state.lastHealthError, isNull);
      expect(state.lastHealthOperation, 'backup');
      expect(await database.getSetting('backupHealthLastOperation'), 'backup');

      await controller.refresh();
      state = container.read(backupControllerProvider);
      expect(state.spaceSnapshotBytes, greaterThan(0));

      drive.listSnapshotsError = const DriveException('Drive indisponível');
      await controller.refresh();
      state = container.read(backupControllerProvider);
      expect(state.lastHealthError, contains('Drive indisponível'));
      expect(state.lastSuccessAt, isNotNull);
      expect(
        await database.getSetting('backupHealthLastError'),
        contains('Drive indisponível'),
      );
    },
  );

  test(
    'testLatestRestore validates a backup without touching the real vault',
    () async {
      final database = AppDatabase(NativeDatabase.memory());
      final remote = AppDatabase(NativeDatabase.memory());
      final drive = _FakeDrive();
      addTearDown(database.close);
      addTearDown(remote.close);
      final container = ProviderContainer(
        overrides: [
          databaseProvider.overrideWithValue(database),
          googleDriveServiceProvider.overrideWithValue(drive),
        ],
      );
      addTearDown(container.dispose);
      final crypto = VaultCrypto(
        memoryKib: 16 * 1024,
        iterations: 2,
        parallelism: 1,
      );
      final creation = await crypto.createVault(
        password: 'senha-teste-restore',
      );
      final session = VaultSession(
        metadata: creation.metadata,
        masterKey: creation.masterKey,
      );
      await _waitUntilReady(container);
      final controller = container.read(backupControllerProvider.notifier);

      final empty = await controller.testLatestRestore(session);
      expect(empty.success, isFalse);
      expect(empty.message, contains('Drive'));

      await remote.createNote(
        title: 'Nota do backup',
        content: '[{"insert":"backup\\n"}]',
      );
      drive.snapshots['backup.fnec'] = await SnapshotFile.seal(
        document: await SnapshotDocument.capture(remote),
        metadata: creation.metadata,
        masterKey: creation.masterKey,
      );
      drive.snapshotDates['backup.fnec'] = DateTime.now();
      await database.createNote(
        title: 'Nota local atual',
        content: '[{"insert":"local\\n"}]',
      );
      final before = (await database.allNotes())
          .map((note) => note.title)
          .toList();

      final result = await controller.testLatestRestore(session);
      expect(result.success, isTrue);
      expect(result.noteCount, greaterThan(0));
      expect(result.message, isNotEmpty);
      expect(result.duration, isNotNull);
      final after = (await database.allNotes())
          .map((note) => note.title)
          .toList();
      expect(after, before);
      expect(drive.snapshots.keys, ['backup.fnec']);
    },
  );

  test(
    'ignores unlisted remote artifacts without applying or failing sync',
    () async {
      final database = AppDatabase(NativeDatabase.memory());
      final remote = AppDatabase(NativeDatabase.memory());
      final drive = _FakeDrive();
      addTearDown(database.close);
      addTearDown(remote.close);
      final container = ProviderContainer(
        overrides: [
          databaseProvider.overrideWithValue(database),
          googleDriveServiceProvider.overrideWithValue(drive),
        ],
      );
      addTearDown(container.dispose);

      final crypto = VaultCrypto(
        memoryKib: 16 * 1024,
        iterations: 2,
        parallelism: 1,
      );
      final creation = await crypto.createVault(password: 'senha-ignora');
      final session = VaultSession(
        metadata: creation.metadata,
        masterKey: creation.masterKey,
      );
      await database.createNote(title: 'Nota local', content: _delta('local'));
      await remote.createNote(title: 'Nota remota', content: _delta('remota'));
      final remoteDelta = await SnapshotDocument.captureDelta(
        remote,
        since: null,
      );
      final deltaBytes = await SnapshotFile.seal(
        document: remoteDelta!,
        metadata: creation.metadata,
        masterKey: creation.masterKey,
      );
      drive.deltas['outro_delta.fnec'] = deltaBytes;
      drive.deltaDates['outro_delta.fnec'] = DateTime.now();
      final snapshotBytes = await SnapshotFile.seal(
        document: await SnapshotDocument.capture(remote),
        metadata: creation.metadata,
        masterKey: creation.masterKey,
      );
      drive.snapshots['outro_snap.fnec'] = snapshotBytes;
      drive.snapshotDates['outro_snap.fnec'] = DateTime.now();
      drive.manifestBytes = await SyncManifestFile.seal(
        manifest: SyncManifest(
          vaultId: creation.metadata.vaultId,
          sequence: 50,
          updatedAt: DateTime.now(),
          deviceId: 'outro',
          snapshotCount: 1,
          deltaCount: 1,
          artifacts: const [],
        ),
        masterKey: creation.masterKey,
      );
      await database.setSetting(
        'lastCloudSnapshotAt',
        DateTime.now().toUtc().toIso8601String(),
      );

      await _waitUntilReady(container);
      final controller = container.read(backupControllerProvider.notifier);
      expect(await controller.syncNow(session), isTrue);
      expect(container.read(backupControllerProvider).error, isNull);

      final titles = (await database.allNotes()).map((note) => note.title);
      expect(titles, contains('Nota local'));
      expect(titles, isNot(contains('Nota remota')));

      final manifest = await SyncManifestFile.parse(drive.manifestBytes!)
          .open(creation.masterKey);
      final ids = manifest.artifacts.map((artifact) => artifact.id).toSet();
      expect(ids, isNot(contains('outro_delta.fnec')));
      expect(ids, isNot(contains('outro_snap.fnec')));
      final localDelta = drive.deltas.keys.firstWhere(
        (name) => name != 'outro_delta.fnec',
      );
      expect(ids, contains(localDelta));
    },
  );

  test('publishes pending artifacts after a failed manifest write', () async {
    final dbA = AppDatabase(NativeDatabase.memory());
    final dbB = AppDatabase(NativeDatabase.memory());
    final drive = _FakeDrive();
    addTearDown(dbA.close);
    addTearDown(dbB.close);
    final containerA = ProviderContainer(
      overrides: [
        databaseProvider.overrideWithValue(dbA),
        googleDriveServiceProvider.overrideWithValue(drive),
      ],
    );
    final containerB = ProviderContainer(
      overrides: [
        databaseProvider.overrideWithValue(dbB),
        googleDriveServiceProvider.overrideWithValue(drive),
      ],
    );
    addTearDown(containerA.dispose);
    addTearDown(containerB.dispose);

    final crypto = VaultCrypto(
      memoryKib: 16 * 1024,
      iterations: 2,
      parallelism: 1,
    );
    final creation = await crypto.createVault(password: 'senha-pendente');
    final session = VaultSession(
      metadata: creation.metadata,
      masterKey: creation.masterKey,
    );
    await dbA.createNote(title: 'Inicial', content: _delta('inicial'));
    await _waitUntilReady(containerA);
    final controllerA = containerA.read(backupControllerProvider.notifier);
    expect(await controllerA.syncNow(session), isTrue);
    await _waitUntilReady(containerB);
    final controllerB = containerB.read(backupControllerProvider.notifier);
    expect(await controllerB.syncNow(session), isTrue);
    // Snapshot filenames have one-second resolution; let it change so the
    // fake Drive does not overwrite the previous snapshot entry.
    await Future<void>.delayed(const Duration(milliseconds: 1100));

    await dbA.setSetting(
      'lastCloudSnapshotAt',
      DateTime.now()
          .subtract(const Duration(hours: 30))
          .toUtc()
          .toIso8601String(),
    );
    await dbA.createNote(title: 'Pendente', content: _delta('pendente'));
    for (final name in drive.snapshotDates.keys.toList()) {
      drive.snapshotDates[name] = DateTime.now().subtract(
        const Duration(hours: 30),
      );
    }
    final oldManifest = drive.manifestBytes!;
    final deltaCountBefore = drive.deltas.length;
    final snapshotCountBefore = drive.snapshots.length;
    drive.uploadSyncManifestError = const DriveException(
      'falha simulada ao gravar o manifesto',
    );

    expect(await controllerA.syncNow(session), isFalse);
    expect(drive.manifestBytes, same(oldManifest));
    expect(containerA.read(backupControllerProvider).error, isNotNull);
    expect(drive.deltas.length, greaterThan(deltaCountBefore));
    expect(drive.snapshots.length, greaterThan(snapshotCountBefore));
    final pendingRaw = await dbA.getSetting('pendingManifestArtifacts');
    expect(pendingRaw, isNotNull);
    expect(pendingRaw, isNot('[]'));

    expect(await controllerA.syncNow(session), isTrue);
    expect(containerA.read(backupControllerProvider).error, isNull);
    final manifest = await SyncManifestFile.parse(drive.manifestBytes!)
        .open(creation.masterKey);
    final ids = manifest.artifacts.map((artifact) => artifact.id).toSet();
    expect(ids, containsAll(drive.deltas.keys));
    expect(ids, containsAll(drive.snapshots.keys));
    expect(await dbA.getSetting('pendingManifestArtifacts'), '[]');

    expect(await controllerB.syncNow(session), isTrue);
    final titles = (await dbB.allNotes()).map((note) => note.title);
    expect(titles, contains('Pendente'));
  });

  test('concurrent sync keeps artifacts committed by another device', () async {
    final dbA = AppDatabase(NativeDatabase.memory());
    final dbB = AppDatabase(NativeDatabase.memory());
    final drive = _FakeDrive();
    addTearDown(dbA.close);
    addTearDown(dbB.close);
    final containerA = ProviderContainer(
      overrides: [
        databaseProvider.overrideWithValue(dbA),
        googleDriveServiceProvider.overrideWithValue(drive),
      ],
    );
    final containerB = ProviderContainer(
      overrides: [
        databaseProvider.overrideWithValue(dbB),
        googleDriveServiceProvider.overrideWithValue(drive),
      ],
    );
    addTearDown(containerA.dispose);
    addTearDown(containerB.dispose);

    final crypto = VaultCrypto(
      memoryKib: 16 * 1024,
      iterations: 2,
      parallelism: 1,
    );
    final creation = await crypto.createVault(password: 'senha-corrida');
    final session = VaultSession(
      metadata: creation.metadata,
      masterKey: creation.masterKey,
    );
    await dbA.createNote(title: 'Base', content: _delta('base'));
    await _waitUntilReady(containerA);
    final controllerA = containerA.read(backupControllerProvider.notifier);
    expect(await controllerA.syncNow(session), isTrue);
    await _waitUntilReady(containerB);
    final controllerB = containerB.read(backupControllerProvider.notifier);
    expect(await controllerB.syncNow(session), isTrue);

    await dbA.createNote(title: 'Nota A concorrente', content: _delta('a'));
    await dbB.createNote(title: 'Nota B concorrente', content: _delta('b'));
    final reached = Completer<void>();
    final release = Completer<void>();
    drive.beforeUploadVaultMetadata = () async {
      if (!reached.isCompleted) {
        reached.complete();
      }
      await release.future;
    };

    final syncA = controllerA.syncNow(session);
    await reached.future;
    expect(await controllerB.syncNow(session), isTrue);
    release.complete();
    expect(await syncA, isTrue);

    final manifest = await SyncManifestFile.parse(drive.manifestBytes!)
        .open(creation.masterKey);
    final ids = manifest.artifacts.map((artifact) => artifact.id).toSet();
    expect(ids, containsAll(drive.deltas.keys));
    expect(ids, containsAll(drive.snapshots.keys));

    expect(await controllerA.syncNow(session), isTrue);
    expect(await controllerB.syncNow(session), isTrue);
    expect(
      (await dbA.allNotes()).map((note) => note.title),
      contains('Nota B concorrente'),
    );
    expect(
      (await dbB.allNotes()).map((note) => note.title),
      contains('Nota A concorrente'),
    );
  });

  test(
    'retries the manifest write when another device replaces it during upload',
    () async {
      final dbA = AppDatabase(NativeDatabase.memory());
      final dbB = AppDatabase(NativeDatabase.memory());
      final drive = _FakeDrive();
      addTearDown(dbA.close);
      addTearDown(dbB.close);
      final containerA = ProviderContainer(
        overrides: [
          databaseProvider.overrideWithValue(dbA),
          googleDriveServiceProvider.overrideWithValue(drive),
        ],
      );
      final containerB = ProviderContainer(
        overrides: [
          databaseProvider.overrideWithValue(dbB),
          googleDriveServiceProvider.overrideWithValue(drive),
        ],
      );
      addTearDown(containerA.dispose);
      addTearDown(containerB.dispose);

      final crypto = VaultCrypto(
        memoryKib: 16 * 1024,
        iterations: 2,
        parallelism: 1,
      );
      final creation = await crypto.createVault(password: 'senha-retry');
      final session = VaultSession(
        metadata: creation.metadata,
        masterKey: creation.masterKey,
      );
      await dbA.createNote(title: 'Base', content: _delta('base'));
      await _waitUntilReady(containerA);
      final controllerA = containerA.read(backupControllerProvider.notifier);
      expect(await controllerA.syncNow(session), isTrue);
      await _waitUntilReady(containerB);
      final controllerB = containerB.read(backupControllerProvider.notifier);
      expect(await controllerB.syncNow(session), isTrue);

      await dbA.createNote(title: 'Nota A retry', content: _delta('a'));
      await dbB.createNote(title: 'Nota B retry', content: _delta('b'));
      var replaced = false;
      drive.afterUploadSyncManifest = (bytes) async {
        if (replaced) {
          return;
        }
        replaced = true;
        expect(await controllerB.syncNow(session), isTrue);
      };

      expect(await controllerA.syncNow(session), isTrue);
      expect(replaced, isTrue);
      final manifest = await SyncManifestFile.parse(drive.manifestBytes!)
          .open(creation.masterKey);
      final ids = manifest.artifacts.map((artifact) => artifact.id).toSet();
      expect(ids, containsAll(drive.deltas.keys));
      expect(ids, containsAll(drive.snapshots.keys));

      expect(await controllerA.syncNow(session), isTrue);
      expect(await controllerB.syncNow(session), isTrue);
      expect(
        (await dbA.allNotes()).map((note) => note.title),
        contains('Nota B retry'),
      );
      expect(
        (await dbB.allNotes()).map((note) => note.title),
        contains('Nota A retry'),
      );
    },
  );

  test(
    'republishes its own unlisted applied delta from before the manifest fix',
    () async {
      final database = AppDatabase(NativeDatabase.memory());
      final drive = _FakeDrive();
      addTearDown(database.close);
      final container = ProviderContainer(
        overrides: [
          databaseProvider.overrideWithValue(database),
          googleDriveServiceProvider.overrideWithValue(drive),
        ],
      );
      addTearDown(container.dispose);

      final crypto = VaultCrypto(
        memoryKib: 16 * 1024,
        iterations: 2,
        parallelism: 1,
      );
      final creation = await crypto.createVault(password: 'senha-orfa');
      final session = VaultSession(
        metadata: creation.metadata,
        masterKey: creation.masterKey,
      );
      await database.createNote(title: 'Base', content: _delta('base'));
      await _waitUntilReady(container);
      final controller = container.read(backupControllerProvider.notifier);
      expect(await controller.syncNow(session), isTrue);

      await database.createNote(title: 'Órfã', content: _delta('orfa'));
      final delta = await SnapshotDocument.captureDelta(database, since: null);
      final deviceId = await database.getOrCreateDeviceId();
      final fileName =
          '${deviceId}_${DateTime.now().millisecondsSinceEpoch}.fnec';
      final bytes = await SnapshotFile.seal(
        document: delta!,
        metadata: creation.metadata,
        masterKey: creation.masterKey,
      );
      drive.deltas[fileName] = bytes;
      drive.deltaDates[fileName] = DateTime.now();
      final appliedRaw = await database.getSetting('appliedDeltaFiles') ?? '[]';
      final applied = (jsonDecode(appliedRaw) as List).cast<String>()
        ..add(fileName);
      await database.setSetting('appliedDeltaFiles', jsonEncode(applied));
      await database.setSetting(
        'lastSyncAt',
        DateTime.now()
            .add(const Duration(minutes: 1))
            .toUtc()
            .toIso8601String(),
      );

      final before = await SyncManifestFile.parse(drive.manifestBytes!)
          .open(creation.masterKey);
      expect(
        before.artifacts.any((artifact) => artifact.id == fileName),
        isFalse,
      );

      expect(await controller.syncNow(session), isTrue);
      final manifest = await SyncManifestFile.parse(drive.manifestBytes!)
          .open(creation.masterKey);
      final entry = manifest.artifacts.firstWhere(
        (artifact) => artifact.id == fileName,
      );
      expect(entry.sha256, sha256.convert(bytes).toString());
    },
  );

  test(
    'republishes its own unlisted snapshot when it matches the last upload',
    () async {
      final database = AppDatabase(NativeDatabase.memory());
      final drive = _FakeDrive();
      addTearDown(database.close);
      final container = ProviderContainer(
        overrides: [
          databaseProvider.overrideWithValue(database),
          googleDriveServiceProvider.overrideWithValue(drive),
        ],
      );
      addTearDown(container.dispose);

      final crypto = VaultCrypto(
        memoryKib: 16 * 1024,
        iterations: 2,
        parallelism: 1,
      );
      final creation = await crypto.createVault(password: 'senha-snap-orfa');
      final session = VaultSession(
        metadata: creation.metadata,
        masterKey: creation.masterKey,
      );
      await database.createNote(title: 'Base', content: _delta('base'));
      await _waitUntilReady(container);
      final controller = container.read(backupControllerProvider.notifier);
      expect(await controller.syncNow(session), isTrue);

      await database.createNote(title: 'Nova', content: _delta('nova'));
      final uploadTime = DateTime.now();
      final bytes = await SnapshotFile.seal(
        document: await SnapshotDocument.capture(database),
        metadata: creation.metadata,
        masterKey: creation.masterKey,
      );
      drive.snapshots['own_snap.fnec'] = bytes;
      drive.snapshotDates['own_snap.fnec'] = uploadTime;
      await database.setSetting('lastOwnSnapshotId', 'own_snap.fnec');
      await database.setSetting(
        'lastCloudSnapshotAt',
        uploadTime.toUtc().toIso8601String(),
      );
      await database.setSetting(
        'lastSyncAt',
        DateTime.now()
            .add(const Duration(minutes: 1))
            .toUtc()
            .toIso8601String(),
      );

      expect(await controller.syncNow(session), isTrue);
      final manifest = await SyncManifestFile.parse(drive.manifestBytes!)
          .open(creation.masterKey);
      final entry = manifest.artifacts.firstWhere(
        (artifact) => artifact.id == 'own_snap.fnec',
      );
      expect(entry.sha256, sha256.convert(bytes).toString());
    },
  );

  test('sync uploads content-addressed blobs once and merges them as lazy placeholders', () async {
    const tinyPng =
        'data:image/png;base64,iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAYAAAAfFcSJAAAADUlEQVR42mP8z8BQDwAEhQGAhKmMIQAAAABJRU5ErkJggg==';
    final dbA = AppDatabase(NativeDatabase.memory());
    final dbB = AppDatabase(NativeDatabase.memory());
    final drive = _FakeDrive();
    final storageB = _FakeVaultStorage();
    addTearDown(dbA.close);
    addTearDown(dbB.close);
    final containerA = ProviderContainer(
      overrides: [
        databaseProvider.overrideWithValue(dbA),
        googleDriveServiceProvider.overrideWithValue(drive),
      ],
    );
    final containerB = ProviderContainer(
      overrides: [
        databaseProvider.overrideWithValue(dbB),
        googleDriveServiceProvider.overrideWithValue(drive),
        vaultStorageProvider.overrideWithValue(storageB),
      ],
    );
    addTearDown(containerA.dispose);
    addTearDown(containerB.dispose);

    final crypto = VaultCrypto(
      memoryKib: 16 * 1024,
      iterations: 2,
      parallelism: 1,
    );
    final creation = await crypto.createVault(password: 'senha-blobs');
    final session = VaultSession(
      metadata: creation.metadata,
      masterKey: creation.masterKey,
    );

    final noteId = await dbA.createNote(
      title: 'Nota com mídia',
      content: jsonEncode([
        {'insert': 'foto\n'},
        {
          'insert': {'image': tinyPng},
        },
        {'insert': '\n'},
      ]),
    );
    final attachmentBytes = Uint8List.fromList(List.generate(2048, (i) => i));
    final attachmentSha = sha256.convert(attachmentBytes).toString();
    await dbA.insertAttachment(
      AttachmentsCompanion.insert(
        id: 'att-blob',
        noteId: noteId,
        name: 'dados.bin',
        mimeType: 'application/octet-stream',
        size: attachmentBytes.length,
        sha256: attachmentSha,
        bytes: attachmentBytes,
      ),
    );
    await dbA.mergeAttachmentText(
      attachmentId: 'att-blob',
      noteId: noteId,
      content: 'texto pesquisável do anexo',
      status: 'done',
      source: 'text',
    );
    final mediaHash = inlineImageHash(tinyPng);

    await _waitUntilReady(containerA);
    final controllerA = containerA.read(backupControllerProvider.notifier);
    expect(await controllerA.syncNow(session), isTrue);
    expect(drive.blobs.keys, containsAll([attachmentSha, mediaHash]));
    expect(drive.blobUploadCalls, 2);

    // Cloud delta/snapshot documents carry metadata only (no blob bytes).
    final deltaName = drive.deltas.keys.firstWhere(
      (name) =>
          name.contains(creation.metadata.vaultId) || !name.startsWith('outro'),
    );
    final deltaFile = SnapshotFile.parse(drive.deltas[deltaName]!);
    final deltaDocument = await deltaFile.decrypt(creation.masterKey);
    expect(deltaDocument.externalBlobs, isTrue);
    expect(deltaDocument.attachments, isNotEmpty);
    expect(deltaDocument.attachments.single.containsKey('bytes'), isFalse);
    expect(deltaDocument.media.single.containsKey('bytes'), isFalse);
    expect(
      deltaDocument.attachmentTexts.single['content'],
      'texto pesquisável do anexo',
    );

    // Second device syncs the external snapshot/delta.
    storageB.metadata = creation.metadata;
    await _waitUntilReady(containerB);
    await _waitForVaultMetadata(containerB, creation.metadata.vaultId);
    await containerB
        .read(vaultControllerProvider.notifier)
        .unlockWithPassword('senha-blobs');
    expect(containerB.read(vaultControllerProvider).isUnlocked, isTrue);
    final controllerB = containerB.read(backupControllerProvider.notifier);
    expect(await controllerB.syncNow(session), isTrue);

    final remoteAttachment = await dbB.getAttachment(
      'att-blob',
      allowRemoteFetch: false,
    );
    expect(remoteAttachment, isNotNull);
    expect(remoteAttachment!.cached, isFalse);
    expect(remoteAttachment.bytes, isEmpty);
    expect(remoteAttachment.size, attachmentBytes.length);
    expect(
      (await dbB.getAttachmentText('att-blob'))?.content,
      'texto pesquisável do anexo',
    );
    final noteB = (await dbB.allNotes()).singleWhere(
      (note) => note.title == 'Nota com mídia',
    );
    expect(noteB.content, contains(mediaReferencePrefix));
    expect(await dbB.isBlobSynced(attachmentSha), isTrue);
    expect(await dbB.isBlobSynced(mediaHash), isTrue);

    // Opening/loading on demand downloads and verifies the blob once.
    final fetched = await dbB.getAttachment('att-blob');
    expect(fetched?.cached, isTrue);
    expect(fetched?.bytes, attachmentBytes);

    final hydrated = await dbB.hydrateContentMedia(noteB.content);
    expect(hydrated, contains(tinyPng));
    final cachedMedia = await dbB.getMediaDataUri(mediaHash);
    expect(cachedMedia, tinyPng);

    // Editing only the title must not re-upload unchanged blobs.
    await dbA.updateNoteTitle(noteId, 'Título alterado');
    await dbA.setSetting(
      'lastSyncAt',
      DateTime.now()
          .subtract(const Duration(minutes: 1))
          .toUtc()
          .toIso8601String(),
    );
    expect(await controllerA.syncNow(session), isTrue);
    expect(drive.blobUploadCalls, 2);
  });

  test(
    'sync skips a newer snapshot whose covered deltas are already applied',
    () async {
      final dbA = AppDatabase(NativeDatabase.memory());
      final dbB = AppDatabase(NativeDatabase.memory());
      final drive = _FakeDrive();
      addTearDown(dbA.close);
      addTearDown(dbB.close);
      final containerA = ProviderContainer(
        overrides: [
          databaseProvider.overrideWithValue(dbA),
          googleDriveServiceProvider.overrideWithValue(drive),
        ],
      );
      final containerB = ProviderContainer(
        overrides: [
          databaseProvider.overrideWithValue(dbB),
          googleDriveServiceProvider.overrideWithValue(drive),
        ],
      );
      addTearDown(containerA.dispose);
      addTearDown(containerB.dispose);
      final crypto = VaultCrypto(
        memoryKib: 16 * 1024,
        iterations: 2,
        parallelism: 1,
      );
      final creation = await crypto.createVault(password: 'senha-skip-snap');
      final session = VaultSession(
        metadata: creation.metadata,
        masterKey: creation.masterKey,
      );

      await _waitUntilReady(containerA);
      await _waitUntilReady(containerB);
      final controllerA = containerA.read(backupControllerProvider.notifier);
      final controllerB = containerB.read(backupControllerProvider.notifier);
      // B establishes its lastSyncAt and a snapshot on Drive.
      expect(await controllerB.syncNow(session), isTrue);
      for (final name in drive.snapshotDates.keys.toList()) {
        drive.snapshotDates[name] = DateTime.now().subtract(
          const Duration(hours: 30),
        );
      }
      // Snapshot filenames have one-second resolution; avoid overwriting the
      // previous snapshot file with the new one.
      await Future<void>.delayed(const Duration(milliseconds: 1100));
      final snapshotCountBefore = drive.snapshots.length;

      // A adds a note and syncs: creates a delta and a snapshot covering it.
      await dbA.createNote(
        title: 'Delta sem snapshot',
        content: _delta('conteúdo vindo do delta'),
      );
      expect(await controllerA.syncNow(session), isTrue);
      expect(drive.snapshots.length, greaterThan(snapshotCountBefore));
      expect(drive.deltas.length, greaterThanOrEqualTo(1));
      final snapshotDownloadsAfterA = drive.snapshotDownloadCalls;

      // B sees the newer snapshot but the manifest coverage proves its only
      // change is the pending delta it is about to apply, so it must skip the
      // full snapshot download.
      expect(await controllerB.syncNow(session), isTrue);
      expect(drive.snapshotDownloadCalls, snapshotDownloadsAfterA);
      final titles = (await dbB.allNotes()).map((note) => note.title);
      expect(titles, contains('Delta sem snapshot'));
      final syncedNote = (await dbB.allNotes()).singleWhere(
        (note) => note.title == 'Delta sem snapshot',
      );
      expect(syncedNote.plainText, contains('delta'));
      expect(await dbB.unresolvedConflictCount(), 0);
    },
  );

  test(
    'device does not upload a second full snapshot within 24 hours',
    () async {
      final dbA = AppDatabase(NativeDatabase.memory());
      final dbB = AppDatabase(NativeDatabase.memory());
      final drive = _FakeDrive();
      addTearDown(dbA.close);
      addTearDown(dbB.close);
      final containerA = ProviderContainer(
        overrides: [
          databaseProvider.overrideWithValue(dbA),
          googleDriveServiceProvider.overrideWithValue(drive),
        ],
      );
      final containerB = ProviderContainer(
        overrides: [
          databaseProvider.overrideWithValue(dbB),
          googleDriveServiceProvider.overrideWithValue(drive),
        ],
      );
      addTearDown(containerA.dispose);
      addTearDown(containerB.dispose);
      final crypto = VaultCrypto(
        memoryKib: 16 * 1024,
        iterations: 2,
        parallelism: 1,
      );
      final creation = await crypto.createVault(password: 'senha-um-snap');
      final session = VaultSession(
        metadata: creation.metadata,
        masterKey: creation.masterKey,
      );
      await _waitUntilReady(containerA);
      await _waitUntilReady(containerB);
      final controllerA = containerA.read(backupControllerProvider.notifier);
      final controllerB = containerB.read(backupControllerProvider.notifier);
      expect(await controllerA.syncNow(session), isTrue);
      expect(drive.snapshots, hasLength(1));
      await dbB.createNote(title: 'Só em B', content: _delta('b'));
      expect(await controllerB.syncNow(session), isTrue);
      expect(drive.snapshots, hasLength(1));
    },
  );

  test(
    'backup progress advances through blob and snapshot upload bytes',
    () async {
      final database = AppDatabase(NativeDatabase.memory());
      final drive = _FakeDrive();
      addTearDown(database.close);
      final container = ProviderContainer(
        overrides: [
          databaseProvider.overrideWithValue(database),
          googleDriveServiceProvider.overrideWithValue(drive),
        ],
      );
      addTearDown(container.dispose);

      final noteId = await database.createNote(
        title: 'Nota grande',
        content: _delta('x' * 200000),
      );
      final attachmentBytes = Uint8List.fromList(
        List.generate(600 * 1024, (index) => index % 251),
      );
      final attachmentSha = sha256.convert(attachmentBytes).toString();
      await database.insertAttachment(
        AttachmentsCompanion.insert(
          id: 'att-progress',
          noteId: noteId,
          name: 'grande.bin',
          mimeType: 'application/octet-stream',
          size: attachmentBytes.length,
          sha256: attachmentSha,
          bytes: attachmentBytes,
        ),
      );
      final crypto = VaultCrypto(
        memoryKib: 16 * 1024,
        iterations: 2,
        parallelism: 1,
      );
      final creation = await crypto.createVault(
        password: 'senha-progresso-fino',
      );
      final session = VaultSession(
        metadata: creation.metadata,
        masterKey: creation.masterKey,
      );
      await _waitUntilReady(container);
      final progress = <double>[];
      final subscription = container.listen<BackupState>(
        backupControllerProvider,
        (previous, next) {
          final value = next.progress;
          if (value != null) {
            progress.add(value);
          }
        },
      );
      addTearDown(subscription.close);

      expect(
        await container
            .read(backupControllerProvider.notifier)
            .createBackup(session),
        isTrue,
      );
      expect(drive.blobUploadCalls, 1);
      expect(progress.first, 0);
      expect(progress.last, 1);
      for (var index = 1; index < progress.length; index++) {
        expect(progress[index], greaterThanOrEqualTo(progress[index - 1]));
      }
      // Blob bytes 0.16..0.45 advance in several steps (not one jump).
      final blobSteps = progress
          .where((value) => value > 0.16 && value < 0.45)
          .toSet();
      expect(blobSteps.length, greaterThanOrEqualTo(2));
      // Snapshot JSON chunks advance 0.48..0.80 smoothly.
      final snapshotSteps = progress
          .where((value) => value > 0.48 && value < 0.80)
          .toSet();
      expect(snapshotSteps.length, greaterThanOrEqualTo(4));
    },
  );

  test(
    'sync progress advances through local delta and snapshot uploads',
    () async {
      final database = AppDatabase(NativeDatabase.memory());
      final drive = _FakeDrive();
      addTearDown(database.close);
      final container = ProviderContainer(
        overrides: [
          databaseProvider.overrideWithValue(database),
          googleDriveServiceProvider.overrideWithValue(drive),
        ],
      );
      addTearDown(container.dispose);
      await database.createNote(
        title: 'Nota sincronizada',
        content: _delta('y' * 200000),
      );
      final crypto = VaultCrypto(
        memoryKib: 16 * 1024,
        iterations: 2,
        parallelism: 1,
      );
      final creation = await crypto.createVault(password: 'senha-sync-fino');
      final session = VaultSession(
        metadata: creation.metadata,
        masterKey: creation.masterKey,
      );
      await _waitUntilReady(container);
      final progress = <double>[];
      final subscription = container.listen<BackupState>(
        backupControllerProvider,
        (previous, next) {
          final value = next.progress;
          if (value != null) {
            progress.add(value);
          }
        },
      );
      addTearDown(subscription.close);

      expect(
        await container
            .read(backupControllerProvider.notifier)
            .syncNow(session),
        isTrue,
      );
      expect(progress.first, 0);
      expect(progress.last, 1);
      for (var index = 1; index < progress.length; index++) {
        expect(progress[index], greaterThanOrEqualTo(progress[index - 1]));
      }
      expect(
        progress.where((value) => value > 0.78 && value < 0.86).toSet().length,
        greaterThanOrEqualTo(3),
      );
      expect(
        progress.where((value) => value > 0.86 && value < 0.94).toSet().length,
        greaterThanOrEqualTo(3),
      );
    },
  );

  test(
    'native onboarding restore reopens a suspended bootstrap database',
    () async {
      final lifecycle = DatabaseLifecycle.instance;
      lifecycle.resetForTest();
      addTearDown(lifecycle.resetForTest);
      final initial = AppDatabase(NativeDatabase.memory());
      AppDatabase? fresh;
      addTearDown(() async {
        if (!initial.isClosed) {
          await initial.close();
        }
        if (fresh != null && !fresh!.isClosed) {
          await fresh!.close();
        }
      });
      final remote = AppDatabase(NativeDatabase.memory());
      addTearDown(remote.close);
      final drive = _FakeDrive();
      final storage = _FakeVaultStorage();
      final installer = _FakeVaultDatabaseInstaller(
        requiresSeparateDatabase: false,
        canInstallSeparateDatabase: false,
      );
      final notifier = _SwitchableDatabase()..current = initial;
      var reopenCalls = 0;
      lifecycle.register(
        close: () async {
          if (!initial.isClosed) {
            await initial.close();
          }
        },
        reopen: () async {
          reopenCalls++;
          fresh = AppDatabase(NativeDatabase.memory());
          notifier.swap(fresh!);
        },
      );
      final container = ProviderContainer(
        overrides: [
          _switchableDatabaseProvider.overrideWith(() => notifier),
          databaseProvider.overrideWith(
            (ref) => ref.watch(_switchableDatabaseProvider),
          ),
          googleDriveServiceProvider.overrideWithValue(drive),
          vaultStorageProvider.overrideWithValue(storage),
          vaultDatabaseInstallerProvider.overrideWithValue(installer),
        ],
      );
      addTearDown(container.dispose);

      final crypto = VaultCrypto(
        memoryKib: 16 * 1024,
        iterations: 2,
        parallelism: 1,
      );
      final vaultB = await crypto.createVault(password: 'senha-onboarding');
      await remote.createNote(
        title: 'Restaurada no Android',
        content: '[{"insert":"conteúdo restaurado\\n"}]',
      );
      final bytes = await SnapshotFile.seal(
        document: await SnapshotDocument.capture(remote),
        metadata: vaultB.metadata,
        masterKey: vaultB.masterKey,
      );

      // Simulate the startup state when the vault is absent: VaultController
      // suspends (closes) the bootstrap database until a vault exists.
      await lifecycle.suspend();
      expect(initial.isClosed, isTrue);
      expect(reopenCalls, 0);

      final outcome = await container
          .read(backupControllerProvider.notifier)
          .restoreBytes(bytes: bytes, password: 'senha-onboarding')
          .timeout(const Duration(seconds: 20));

      expect(outcome.adoptedVault, isTrue);
      expect(reopenCalls, 1);
      expect(fresh, isNotNull);
      expect(fresh!.isClosed, isFalse);
      expect(
        (await fresh!.allNotes()).map((note) => note.title),
        contains('Restaurada no Android'),
      );
      expect(storage.metadata?.vaultId, vaultB.metadata.vaultId);
    },
  );

  test('createBackup recreates a missing sync manifest', () async {
    final database = AppDatabase(NativeDatabase.memory());
    final drive = _FakeDrive();
    addTearDown(database.close);
    final container = ProviderContainer(
      overrides: [
        databaseProvider.overrideWithValue(database),
        googleDriveServiceProvider.overrideWithValue(drive),
      ],
    );
    addTearDown(container.dispose);

    final crypto = VaultCrypto(
      memoryKib: 16 * 1024,
      iterations: 2,
      parallelism: 1,
    );
    final creation = await crypto.createVault(password: 'senha-manifesto');
    final session = VaultSession(
      metadata: creation.metadata,
      masterKey: creation.masterKey,
    );
    await database.setSetting('syncManifestSequence', '5');
    await database.createNote(
      title: 'Nota preservada',
      content: _delta('conteudo'),
    );
    await _waitUntilReady(container);
    final controller = container.read(backupControllerProvider.notifier);

    expect(await controller.syncNow(session), isFalse);
    expect(
      container.read(backupControllerProvider).error,
      contains('sync manifest is missing'),
    );
    expect(drive.manifestBytes, isNull);

    expect(await controller.createBackup(session), isTrue);
    expect(drive.manifestBytes, isNotNull);
    expect(drive.snapshots, hasLength(1));
    final manifest = await SyncManifestFile.parse(drive.manifestBytes!)
        .open(creation.masterKey);
    expect(manifest.sequence, greaterThan(5));
    expect(await controller.syncNow(session), isTrue);
  });

  test('syncNote applies a newer remote note latest-wins without snapshot or conflict copy', () async {
    final database = AppDatabase(NativeDatabase.memory());
    final remote = AppDatabase(NativeDatabase.memory());
    final drive = _FakeDrive();
    addTearDown(database.close);
    addTearDown(remote.close);
    final container = ProviderContainer(
      overrides: [
        databaseProvider.overrideWithValue(database),
        googleDriveServiceProvider.overrideWithValue(drive),
      ],
    );
    addTearDown(container.dispose);

    final crypto = VaultCrypto(
      memoryKib: 16 * 1024,
      iterations: 2,
      parallelism: 1,
    );
    final creation = await crypto.createVault(password: 'senha-nota-remota');
    final session = VaultSession(
      metadata: creation.metadata,
      masterKey: creation.masterKey,
    );
    final base = DateTime.now().toUtc().subtract(const Duration(hours: 2));
    final localId = await database.createNote(
      title: 'Local',
      content: _delta('versao antiga'),
      createdAt: base,
      updatedAt: base,
    );
    final syncId = await database.ensureSyncId('note', localId);
    await NoteSyncBaselines(database).recordCurrentState();
    await database.updateNoteContent(
      localId,
      _delta('versao local'),
      updatedAt: base.add(const Duration(minutes: 30)),
    );

    final remoteId = await remote.createNote(
      title: 'Remota',
      content: _delta('versao remota'),
      createdAt: base,
      updatedAt: base.add(const Duration(hours: 1)),
    );
    await remote
        .into(remote.syncIds)
        .insertOnConflictUpdate(
          SyncIdsCompanion.insert(
            entity: 'note',
            localId: remoteId,
            syncId: syncId,
          ),
        );
    final remoteDoc = await SnapshotDocument.captureNote(remote, remoteId);
    drive.noteSyncFiles['note_$syncId'] = await SnapshotFile.seal(
      document: remoteDoc,
      metadata: creation.metadata,
      masterKey: creation.masterKey,
    );

    await _waitUntilReady(container);
    final controller = container.read(backupControllerProvider.notifier);
    expect(await controller.syncNote(session, localId), isTrue);

    final note = await database.getNote(localId);
    expect(note?.title, 'Remota');
    expect(note?.plainText, contains('versao remota'));
    expect(await database.unresolvedConflictCount(), 0);
    expect(
      (await database.allNotes()).where(
        (item) => item.title.contains('(conflito'),
      ),
      isEmpty,
    );
    expect(drive.snapshotDownloadCalls, 0);
    expect(drive.snapshots, isEmpty);
    expect(drive.deltas, isEmpty);
    expect(
      container.read(backupControllerProvider).message,
      contains('updated from Google Drive'),
    );
  });

  test('syncNote uploads only the edited note and replaces a stale remote note file', () async {
    final database = AppDatabase(NativeDatabase.memory());
    final remote = AppDatabase(NativeDatabase.memory());
    final drive = _FakeDrive();
    addTearDown(database.close);
    addTearDown(remote.close);
    final container = ProviderContainer(
      overrides: [
        databaseProvider.overrideWithValue(database),
        googleDriveServiceProvider.overrideWithValue(drive),
      ],
    );
    addTearDown(container.dispose);

    final crypto = VaultCrypto(
      memoryKib: 16 * 1024,
      iterations: 2,
      parallelism: 1,
    );
    final creation = await crypto.createVault(password: 'senha-nota-local');
    final session = VaultSession(
      metadata: creation.metadata,
      masterKey: creation.masterKey,
    );
    final now = DateTime.now().toUtc();
    final base = now.subtract(const Duration(hours: 1));
    final localId = await database.createNote(
      title: 'Atualizada',
      content: _delta('versao nova'),
      createdAt: now,
      updatedAt: now,
    );
    await database.createNote(
      title: 'Outra nota',
      content: _delta('outra'),
      createdAt: now,
      updatedAt: now,
    );
    final syncId = await database.ensureSyncId('note', localId);

    final remoteId = await remote.createNote(
      title: 'Antiga',
      content: _delta('versao antiga'),
      createdAt: base,
      updatedAt: base,
    );
    await remote
        .into(remote.syncIds)
        .insertOnConflictUpdate(
          SyncIdsCompanion.insert(
            entity: 'note',
            localId: remoteId,
            syncId: syncId,
          ),
        );
    final remoteDoc = await SnapshotDocument.captureNote(remote, remoteId);
    final staleBytes = await SnapshotFile.seal(
      document: remoteDoc,
      metadata: creation.metadata,
      masterKey: creation.masterKey,
    );
    drive.noteSyncFiles['note_$syncId'] = staleBytes;

    await _waitUntilReady(container);
    final controller = container.read(backupControllerProvider.notifier);
    expect(await controller.syncNote(session, localId), isTrue);

    expect(drive.snapshots, isEmpty);
    expect(drive.snapshotDownloadCalls, 0);
    expect(drive.deltas, hasLength(1));
    final deltaDoc = await SnapshotFile.parse(drive.deltas.values.single)
        .decrypt(creation.masterKey, expectedKind: SnapshotDocumentKind.delta);
    expect(deltaDoc.notes, hasLength(1));
    expect(deltaDoc.notes.single['title'], 'Atualizada');
    expect((await database.getNote(localId))?.revision, 2);
    final updatedNoteBytes = drive.noteSyncFiles['note_$syncId'];
    expect(updatedNoteBytes, isNotNull);
    expect(updatedNoteBytes, isNot(staleBytes));
    final updatedDoc = await SnapshotFile.parse(updatedNoteBytes!)
        .decrypt(creation.masterKey, expectedKind: SnapshotDocumentKind.delta);
    expect(updatedDoc.notes.single['title'], 'Atualizada');
    final manifest = await SyncManifestFile.parse(drive.manifestBytes!)
        .open(creation.masterKey);
    expect(manifest.artifacts, hasLength(1));
    expect(manifest.artifacts.single.kind, SnapshotDocumentKind.delta);
  });

  test(
    'syncNote applies a newer remote tombstone without conflict copy',
    () async {
      final database = AppDatabase(NativeDatabase.memory());
      final drive = _FakeDrive();
      addTearDown(database.close);
      final container = ProviderContainer(
        overrides: [
          databaseProvider.overrideWithValue(database),
          googleDriveServiceProvider.overrideWithValue(drive),
        ],
      );
      addTearDown(container.dispose);

      final crypto = VaultCrypto(
        memoryKib: 16 * 1024,
        iterations: 2,
        parallelism: 1,
      );
      final creation = await crypto.createVault(password: 'senha-nota-lixeira');
      final session = VaultSession(
        metadata: creation.metadata,
        masterKey: creation.masterKey,
      );
      final base = DateTime.now().toUtc().subtract(const Duration(hours: 2));
      final localId = await database.createNote(
        title: 'Para lixeira',
        content: _delta('conteudo'),
        createdAt: base,
        updatedAt: base,
      );
      final syncId = await database.ensureSyncId('note', localId);
      final tombstoneDoc = SnapshotDocument(
        schemaVersion: SnapshotDocument.currentSchemaVersion,
        createdAt: base,
        deviceId: 'remote-device',
        appVersion: '0.22.42',
        notebooks: const [],
        notes: const [],
        tags: const [],
        noteTags: const [],
        attachments: const [],
        settings: const [],
        syncIds: const [],
        tombstones: [
          <String, dynamic>{
            'entity': 'note',
            'syncId': syncId,
            'deletedAt': base.add(const Duration(hours: 1)).toIso8601String(),
          },
        ],
        externalBlobs: true,
        partial: true,
        documentKind: SnapshotDocumentKind.delta,
      );
      drive.noteSyncFiles['note_$syncId'] = await SnapshotFile.seal(
        document: tombstoneDoc,
        metadata: creation.metadata,
        masterKey: creation.masterKey,
      );

      await _waitUntilReady(container);
      final controller = container.read(backupControllerProvider.notifier);
      expect(await controller.syncNote(session, localId), isTrue);
      final note = await database.getNote(localId);
      expect(note?.isTrashed, isTrue);
      expect(await database.unresolvedConflictCount(), 0);
      expect(
        (await database.allNotes()).where(
          (item) => item.title.contains('(conflito'),
        ),
        isEmpty,
      );
    },
  );

  test('full sync publishes per-note files for changed notes', () async {
    final database = AppDatabase(NativeDatabase.memory());
    final drive = _FakeDrive();
    addTearDown(database.close);
    final container = ProviderContainer(
      overrides: [
        databaseProvider.overrideWithValue(database),
        googleDriveServiceProvider.overrideWithValue(drive),
      ],
    );
    addTearDown(container.dispose);

    final crypto = VaultCrypto(
      memoryKib: 16 * 1024,
      iterations: 2,
      parallelism: 1,
    );
    final creation = await crypto.createVault(password: 'senha-nota-full');
    final session = VaultSession(
      metadata: creation.metadata,
      masterKey: creation.masterKey,
    );
    final noteId = await database.createNote(
      title: 'Nota publicada',
      content: _delta('conteudo full'),
    );
    final syncId = await database.ensureSyncId('note', noteId);

    await _waitUntilReady(container);
    final controller = container.read(backupControllerProvider.notifier);
    expect(await controller.syncNow(session), isTrue);

    final bytes = drive.noteSyncFiles['note_$syncId'];
    expect(bytes, isNotNull);
    final noteDoc = await SnapshotFile.parse(bytes!)
        .decrypt(creation.masterKey, expectedKind: SnapshotDocumentKind.delta);
    expect(noteDoc.notes.single['title'], 'Nota publicada');
  });

  test('syncNote rejects a note file from another vault', () async {
    final database = AppDatabase(NativeDatabase.memory());
    final remote = AppDatabase(NativeDatabase.memory());
    final drive = _FakeDrive();
    addTearDown(database.close);
    addTearDown(remote.close);
    final container = ProviderContainer(
      overrides: [
        databaseProvider.overrideWithValue(database),
        googleDriveServiceProvider.overrideWithValue(drive),
      ],
    );
    addTearDown(container.dispose);

    final crypto = VaultCrypto(
      memoryKib: 16 * 1024,
      iterations: 2,
      parallelism: 1,
    );
    final creation = await crypto.createVault(password: 'senha-cofre-a-nota');
    final otherCreation = await crypto.createVault(
      password: 'senha-cofre-b-nota',
    );
    final session = VaultSession(
      metadata: creation.metadata,
      masterKey: creation.masterKey,
    );
    final localId = await database.createNote(
      title: 'Minha nota',
      content: _delta('local'),
    );
    final syncId = await database.ensureSyncId('note', localId);
    final remoteId = await remote.createNote(
      title: 'Outra nota',
      content: _delta('outra'),
    );
    await remote
        .into(remote.syncIds)
        .insertOnConflictUpdate(
          SyncIdsCompanion.insert(
            entity: 'note',
            localId: remoteId,
            syncId: syncId,
          ),
        );
    final foreignDoc = await SnapshotDocument.captureNote(remote, remoteId);
    drive.noteSyncFiles['note_$syncId'] = await SnapshotFile.seal(
      document: foreignDoc,
      metadata: otherCreation.metadata,
      masterKey: otherCreation.masterKey,
    );

    await _waitUntilReady(container);
    final controller = container.read(backupControllerProvider.notifier);
    expect(await controller.syncNote(session, localId), isFalse);
    expect(
      container.read(backupControllerProvider).error,
      contains('another vault'),
    );
    final note = await database.getNote(localId);
    expect(note?.title, 'Minha nota');
  });
}
