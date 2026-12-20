import 'dart:async';
import 'dart:typed_data';

import 'package:drift/native.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:forevernote/data/app_database.dart';
import 'package:forevernote/providers.dart';
import 'package:forevernote/security/vault_controller.dart';
import 'package:forevernote/security/vault_crypto.dart';
import 'package:forevernote/security/vault_models.dart';
import 'package:forevernote/security/vault_storage.dart';
import 'package:forevernote/services/backup/google_auth.dart';
import 'package:forevernote/services/backup/google_drive_service.dart';
import 'package:forevernote/services/backup/snapshot_document.dart';
import 'package:forevernote/services/backup/snapshot_file.dart';
import 'package:forevernote/services/backup/stream_digest.dart';
import 'package:forevernote/services/maintenance/delete_all_data_service.dart';
import 'package:forevernote/services/maintenance/vault_operation_coordinator.dart';
import 'package:forevernote/services/reminders/reminder_scheduler.dart';
import 'package:forevernote/services/service_providers.dart';
import 'package:http/http.dart' as http;

class _MemorySecureStorage extends FlutterSecureStorage {
  _MemorySecureStorage();

  final Map<String, String> values = {};

  @override
  Future<String?> read({
    required String key,
    AppleOptions? iOptions,
    AndroidOptions? aOptions,
    LinuxOptions? lOptions,
    WebOptions? webOptions,
    AppleOptions? mOptions,
    WindowsOptions? wOptions,
  }) async => values[key];

  @override
  Future<void> write({
    required String key,
    required String? value,
    AppleOptions? iOptions,
    AndroidOptions? aOptions,
    LinuxOptions? lOptions,
    WebOptions? webOptions,
    AppleOptions? mOptions,
    WindowsOptions? wOptions,
  }) async {
    if (value == null) {
      values.remove(key);
    } else {
      values[key] = value;
    }
  }

  @override
  Future<void> delete({
    required String key,
    AppleOptions? iOptions,
    AndroidOptions? aOptions,
    LinuxOptions? lOptions,
    WebOptions? webOptions,
    AppleOptions? mOptions,
    WindowsOptions? wOptions,
  }) async {
    values.remove(key);
  }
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

class _RaceDrive extends GoogleDriveService {
  _RaceDrive() : super(_FakeAuth());

  final Map<String, Uint8List> snapshots = {};
  final Map<String, Uint8List> deltas = {};
  final Map<String, DateTime> snapshotDates = {};
  final Map<String, DateTime> deltaDates = {};
  Uint8List? manifestBytes;

  final Completer<void> downloadStarted = Completer<void>();
  final Completer<void> releaseDownload = Completer<void>();
  Completer<void>? deleteStarted;
  Completer<void>? releaseDelete;

  int uploadSnapshotCalls = 0;
  int uploadDeltaCalls = 0;
  int uploadMetadataCalls = 0;
  int uploadManifestCalls = 0;
  int listSnapshotsCalls = 0;
  bool deleted = false;
  bool verified = false;

  @override
  Future<bool> hasSavedSession() async => true;

  @override
  Future<void> uploadVaultMetadata(VaultMetadata metadata) async {
    uploadMetadataCalls++;
  }

  @override
  Future<DriveBackupFile> uploadSnapshot({
    required String fileName,
    required Uint8List bytes,
  }) async {
    uploadSnapshotCalls++;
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
    uploadSnapshotCalls++;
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
    return snapshots.entries
        .map(
          (entry) => DriveBackupFile(
            id: entry.key,
            name: entry.key,
            size: entry.value.length,
            createdAt: snapshotDates[entry.key],
          ),
        )
        .toList();
  }

  @override
  Future<Uint8List> downloadSnapshot(String fileId, {int? expectedSize}) async {
    if (fileId == 'remote.fnec') {
      if (!downloadStarted.isCompleted) {
        downloadStarted.complete();
      }
      await releaseDownload.future;
    }
    return snapshots[fileId]!;
  }

  @override
  Stream<List<int>> downloadSnapshotStream(
    String fileId, {
    int? expectedSize,
  }) async* {
    if (fileId == 'remote.fnec') {
      if (!downloadStarted.isCompleted) {
        downloadStarted.complete();
      }
      await releaseDownload.future;
    }
    final bytes = snapshots[fileId]!;
    for (var offset = 0; offset < bytes.length; offset += 43) {
      final end = offset + 43 < bytes.length ? offset + 43 : bytes.length;
      yield Uint8List.sublistView(bytes, offset, end);
    }
  }

  @override
  Future<DriveBackupFile> uploadDelta({
    required String fileName,
    required Uint8List bytes,
  }) async {
    uploadDeltaCalls++;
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
    uploadDeltaCalls++;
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
  Future<List<DriveBackupFile>> listDeltas() async {
    return const <DriveBackupFile>[];
  }

  @override
  Future<void> uploadSyncManifest(Uint8List bytes) async {
    uploadManifestCalls++;
    manifestBytes = bytes;
  }

  @override
  Future<Uint8List?> downloadSyncManifest() async => manifestBytes;

  @override
  Future<void> deleteAllData() async {
    final started = deleteStarted;
    if (started != null && !started.isCompleted) {
      started.complete();
    }
    final release = releaseDelete;
    if (release != null) {
      await release.future;
    }
    deleted = true;
    snapshots.clear();
    deltas.clear();
    manifestBytes = null;
  }

  @override
  Future<void> verifyAllDataDeleted() async {
    if (!deleted || snapshots.isNotEmpty || deltas.isNotEmpty) {
      throw const DriveException('cloud still has data');
    }
    verified = true;
  }
}

class _FakeScheduler implements ReminderScheduler {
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

Future<void> _waitUntilReady(ProviderContainer container) async {
  for (var attempt = 0; attempt < 200; attempt++) {
    final state = container.read(backupControllerProvider);
    if (state.connected && !state.busy) {
      return;
    }
    await Future<void>.delayed(const Duration(milliseconds: 10));
  }
  fail('BackupController did not become ready.');
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  SharedPreferences.setMockInitialValues({});

  test('delete-all cancels a paused sync before any merge or upload', () async {
    final database = AppDatabase(NativeDatabase.memory());
    final remote = AppDatabase(NativeDatabase.memory());
    final drive = _RaceDrive();
    final scheduler = _FakeScheduler();
    final storage = VaultStorage(
      storage: _MemorySecureStorage(),
      namespace: 'forevernote.test.race',
    );
    addTearDown(database.close);
    addTearDown(remote.close);
    addTearDown(storage.clearMetadata);

    final crypto = VaultCrypto(memoryKib: 1024, iterations: 1, parallelism: 1);
    final creation = await crypto.createVault(password: 'senha-race');
    final session = VaultSession(
      metadata: creation.metadata,
      masterKey: creation.masterKey,
    );

    await database.createNote(
      title: 'Nota local',
      content: '[{"insert":"local\\n"}]',
    );
    await remote.createNote(
      title: 'Nota remota',
      content: '[{"insert":"remota\\n"}]',
    );
    drive.snapshots['remote.fnec'] = await SnapshotFile.seal(
      document: await SnapshotDocument.capture(remote),
      metadata: creation.metadata,
      masterKey: creation.masterKey,
    );
    drive.snapshotDates['remote.fnec'] = DateTime.now();

    final container = ProviderContainer(
      overrides: [
        databaseProvider.overrideWithValue(database),
        googleDriveServiceProvider.overrideWithValue(drive),
        vaultStorageProvider.overrideWithValue(storage),
        reminderSchedulerProvider.overrideWithValue(scheduler),
      ],
    );
    addTearDown(container.dispose);

    await _waitUntilReady(container);
    final controller = container.read(backupControllerProvider.notifier);
    final coordinator = container.read(vaultOperationCoordinatorProvider);

    final syncFuture = controller.syncNow(session);
    await drive.downloadStarted.future;

    final service = DeleteAllDataService(
      database: database,
      drive: drive,
      vaultStorage: storage,
      coordinator: coordinator,
      reminderScheduler: scheduler,
    );
    final deleteFuture = service.deleteEverything(
      confirmation: 'DELETE',
      deleteCloud: true,
    );
    expect(coordinator.isDeleting, isTrue);

    drive.releaseDownload.complete();
    final syncResult = await syncFuture;
    await deleteFuture;

    expect(syncResult, isFalse);
    expect(drive.uploadSnapshotCalls, 0);
    expect(drive.uploadDeltaCalls, 0);
    expect(drive.uploadMetadataCalls, 0);
    expect(drive.uploadManifestCalls, 0);
    expect(drive.deleted, isTrue);
    expect(drive.verified, isTrue);
    expect(drive.snapshots, isEmpty);
    expect(drive.deltas, isEmpty);
    expect(drive.manifestBytes, isNull);

    expect(await database.allNotes(), isEmpty);
    expect(await database.allRecoveryPoints(), isEmpty);
    expect(await database.hasAnyUserData(), isFalse);
    expect(await storage.readMetadata(), isNull);
    expect(scheduler.cancelAllCalls, 1);
    expect(scheduler.scheduled, isEmpty);
    expect(coordinator.isDeleting, isFalse);
  });

  test('blocks sync and restore while delete-all is running', () async {
    final database = AppDatabase(NativeDatabase.memory());
    final drive = _RaceDrive();
    final scheduler = _FakeScheduler();
    final storage = VaultStorage(namespace: 'forevernote.test.race.block');
    addTearDown(database.close);
    addTearDown(storage.clearMetadata);

    final crypto = VaultCrypto(memoryKib: 1024, iterations: 1, parallelism: 1);
    final creation = await crypto.createVault(password: 'senha-block');
    final session = VaultSession(
      metadata: creation.metadata,
      masterKey: creation.masterKey,
    );

    await database.createNote(
      title: 'Nota local',
      content: '[{"insert":"local\\n"}]',
    );

    final container = ProviderContainer(
      overrides: [
        databaseProvider.overrideWithValue(database),
        googleDriveServiceProvider.overrideWithValue(drive),
        vaultStorageProvider.overrideWithValue(storage),
        reminderSchedulerProvider.overrideWithValue(scheduler),
      ],
    );
    addTearDown(container.dispose);

    await _waitUntilReady(container);
    final controller = container.read(backupControllerProvider.notifier);
    final coordinator = container.read(vaultOperationCoordinatorProvider);
    drive.deleteStarted = Completer<void>();
    drive.releaseDelete = Completer<void>();

    final service = DeleteAllDataService(
      database: database,
      drive: drive,
      vaultStorage: storage,
      coordinator: coordinator,
      reminderScheduler: scheduler,
    );
    final deleteFuture = service.deleteEverything(
      confirmation: 'DELETE',
      deleteCloud: true,
    );
    await drive.deleteStarted!.future;
    expect(coordinator.isDeleting, isTrue);

    final listCallsBefore = drive.listSnapshotsCalls;
    expect(await controller.syncNow(session), isFalse);
    expect(drive.listSnapshotsCalls, listCallsBefore);
    await expectLater(
      controller.restoreBytes(
        bytes: Uint8List.fromList([1, 2, 3]),
        session: session,
      ),
      throwsA(isA<VaultOperationBlocked>()),
    );

    drive.releaseDelete!.complete();
    await deleteFuture;

    expect(await database.allNotes(), isEmpty);
    expect(coordinator.isDeleting, isFalse);
  });
}
