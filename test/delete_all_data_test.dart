import 'dart:convert';
import 'dart:typed_data';

import 'package:drift/native.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:forevernote/data/app_database.dart';
import 'package:forevernote/security/vault_crypto.dart';
import 'package:forevernote/security/vault_storage.dart';
import 'package:forevernote/services/backup/google_auth.dart';
import 'package:forevernote/services/backup/google_drive_service.dart';
import 'package:forevernote/services/maintenance/delete_all_data_service.dart';
import 'package:forevernote/services/maintenance/vault_operation_coordinator.dart';
import 'package:forevernote/services/reminders/reminder_scheduler.dart';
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
  String? get accountEmail => null;

  @override
  bool get isConfigured => false;

  @override
  bool get requiresWebButton => false;

  @override
  Future<http.Client> client({bool interactive = false}) =>
      throw UnimplementedError();

  @override
  Future<bool> hasSavedSession() async => false;

  @override
  Future<void> restoreSession() async {}

  @override
  Future<void> signOut() async {}
}

class _FakeDrive extends GoogleDriveService {
  _FakeDrive() : super(_FakeAuth());

  bool deleted = false;
  bool verifyThrows = false;
  bool disconnected = false;

  @override
  Future<void> deleteAllData() async {
    deleted = true;
  }

  @override
  Future<void> disconnect() async {
    disconnected = true;
  }

  @override
  Future<void> verifyAllDataDeleted() async {
    if (verifyThrows || !deleted) {
      throw const DriveException('cloud still has data');
    }
  }
}

class _FakeScheduler implements ReminderScheduler {
  int cancelAllCalls = 0;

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
  }) async {}

  @override
  Future<void> cancel(int reminderId) async {}

  @override
  Future<void> cancelAll() async {
    cancelAllCalls++;
  }
}

String _delta(String text) => jsonEncode([
  {'insert': '$text\n'},
]);

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  SharedPreferences.setMockInitialValues({});

  test('requires the exact DELETE confirmation', () async {
    final database = AppDatabase(NativeDatabase.memory());
    final drive = _FakeDrive();
    final storage = VaultStorage(namespace: 'forevernote.test.delete.confirm');
    final coordinator = VaultOperationCoordinator();
    final scheduler = _FakeScheduler();
    addTearDown(database.close);
    addTearDown(storage.clearMetadata);
    addTearDown(coordinator.dispose);

    await database.createNote(title: 'Keep me', content: _delta('data'));
    final service = DeleteAllDataService(
      database: database,
      drive: drive,
      vaultStorage: storage,
      coordinator: coordinator,
      reminderScheduler: scheduler,
    );

    await expectLater(
      service.deleteEverything(confirmation: 'delete', deleteCloud: true),
      throwsA(isA<DeleteAllDataException>()),
    );
    expect(drive.deleted, isFalse);
    expect(scheduler.cancelAllCalls, 0);
    expect(
      (await database.allNotes()).any((n) => n.title == 'Keep me'),
      isTrue,
    );
  });

  test(
    'deletes cloud, local rows, notifications, and vault metadata',
    () async {
      final database = AppDatabase(NativeDatabase.memory());
      final drive = _FakeDrive();
      final storage = VaultStorage(
        storage: _MemorySecureStorage(),
        namespace: 'forevernote.test.delete.all',
      );
      final coordinator = VaultOperationCoordinator();
      final scheduler = _FakeScheduler();
      addTearDown(database.close);
      addTearDown(storage.clearMetadata);
      addTearDown(coordinator.dispose);

      final creation = await VaultCrypto(
        memoryKib: 16 * 1024,
        iterations: 2,
        parallelism: 1,
      ).createVault(password: 'delete-me-123');
      await storage.writeMetadata(creation.metadata);

      final noteId = await database.createNote(
        title: 'Delete me',
        content: _delta('data'),
      );
      await database.insertAttachment(
        AttachmentsCompanion.insert(
          id: 'attachment',
          noteId: noteId,
          name: 'file.bin',
          mimeType: 'application/octet-stream',
          size: 3,
          sha256: 'abc',
          bytes: Uint8List.fromList([1, 2, 3]),
        ),
      );
      await database.createNotebook('Notebook');
      await database.ensureTag('tag');
      await database.createTemplate(
        name: 'Template',
        title: 'Template',
        content: _delta('template'),
      );
      await database.recordNoteVersion(noteId);
      await database.addRecoveryPoint(
        reason: 'test',
        data: Uint8List.fromList([1]),
        noteCount: 1,
        attachmentCount: 1,
      );

      final service = DeleteAllDataService(
        database: database,
        drive: drive,
        vaultStorage: storage,
        coordinator: coordinator,
        reminderScheduler: scheduler,
      );
      await service.deleteEverything(confirmation: 'DELETE', deleteCloud: true);

      expect(drive.deleted, isTrue);
      expect(drive.disconnected, isTrue);
      expect(scheduler.cancelAllCalls, 1);
      expect(await database.allNotes(), isEmpty);
      expect(await database.allNotebooks(), isEmpty);
      expect(await database.allTags(), isEmpty);
      expect(await database.allAttachments(), isEmpty);
      expect(await database.allTemplates(), isEmpty);
      expect(await database.allNoteVersions(), isEmpty);
      expect(await database.allRecoveryPoints(), isEmpty);
      expect(await database.allSettings(), isEmpty);
      expect(await database.hasAnyUserData(), isFalse);
      expect(await storage.readMetadata(), isNull);
      expect(await storage.isBiometricsEnabled(), isFalse);
    },
  );

  test('keeps local data when cloud deletion fails', () async {
    final database = AppDatabase(NativeDatabase.memory());
    final storage = VaultStorage(namespace: 'forevernote.test.delete.fail');
    final coordinator = VaultOperationCoordinator();
    final scheduler = _FakeScheduler();
    addTearDown(database.close);
    addTearDown(storage.clearMetadata);
    addTearDown(coordinator.dispose);

    await database.createNote(title: 'Still here', content: _delta('data'));
    final service = DeleteAllDataService(
      database: database,
      drive: _FailingDrive(),
      vaultStorage: storage,
      coordinator: coordinator,
      reminderScheduler: scheduler,
    );

    await expectLater(
      service.deleteEverything(confirmation: 'DELETE', deleteCloud: true),
      throwsA(isA<DriveException>()),
    );
    expect(scheduler.cancelAllCalls, 0);
    expect(
      (await database.allNotes()).any((note) => note.title == 'Still here'),
      isTrue,
    );
  });

  test('keeps local data when cloud deletion cannot be verified', () async {
    final database = AppDatabase(NativeDatabase.memory());
    final storage = VaultStorage(
      namespace: 'forevernote.test.delete.verify-fail',
    );
    final coordinator = VaultOperationCoordinator();
    final scheduler = _FakeScheduler();
    addTearDown(database.close);
    addTearDown(storage.clearMetadata);
    addTearDown(coordinator.dispose);

    await database.createNote(title: 'Still here', content: _delta('data'));
    final drive = _FakeDrive()..verifyThrows = true;
    final service = DeleteAllDataService(
      database: database,
      drive: drive,
      vaultStorage: storage,
      coordinator: coordinator,
      reminderScheduler: scheduler,
    );

    await expectLater(
      service.deleteEverything(confirmation: 'DELETE', deleteCloud: true),
      throwsA(isA<DriveException>()),
    );
    expect(scheduler.cancelAllCalls, 0);
    expect(
      (await database.allNotes()).any((note) => note.title == 'Still here'),
      isTrue,
    );
  });

  test(
    'disconnects local Google Drive session even when deleteCloud is false',
    () async {
      SharedPreferences.setMockInitialValues({});
      final database = AppDatabase(NativeDatabase.memory());
      final storage = VaultStorage(
        storage: _MemorySecureStorage(),
        namespace: 'forevernote.test.delete.local-disconnect',
      );
      final coordinator = VaultOperationCoordinator();
      final scheduler = _FakeScheduler();
      addTearDown(database.close);
      addTearDown(coordinator.dispose);

      final drive = _FakeDrive();
      final service = DeleteAllDataService(
        database: database,
        drive: drive,
        vaultStorage: storage,
        coordinator: coordinator,
        reminderScheduler: scheduler,
      );

      await service.deleteEverything(
        confirmation: 'DELETE',
        deleteCloud: false,
      );
      expect(drive.deleted, isFalse);
      expect(drive.disconnected, isTrue);
    },
  );

  test(
    'disconnects local Google Drive session even when deleteCloud is false',
    () async {
      SharedPreferences.setMockInitialValues({});
      final database = AppDatabase(NativeDatabase.memory());
      final storage = VaultStorage(
        storage: _MemorySecureStorage(),
        namespace: 'forevernote.test.delete.local-disconnect',
      );
      final coordinator = VaultOperationCoordinator();
      final scheduler = _FakeScheduler();
      addTearDown(database.close);
      addTearDown(coordinator.dispose);

      final drive = _FakeDrive();
      final service = DeleteAllDataService(
        database: database,
        drive: drive,
        vaultStorage: storage,
        coordinator: coordinator,
        reminderScheduler: scheduler,
      );

      await service.deleteEverything(
        confirmation: 'DELETE',
        deleteCloud: false,
      );
      expect(drive.deleted, isFalse);
      expect(drive.disconnected, isTrue);
    },
  );
}

class _FailingDrive extends _FakeDrive {
  @override
  Future<void> deleteAllData() async {
    throw const DriveException('cloud failure');
  }
}
