import 'dart:convert';
import 'dart:typed_data';

import 'package:drift/native.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:forevernote/data/app_database.dart';
import 'package:forevernote/security/vault_crypto.dart';
import 'package:forevernote/security/vault_storage.dart';
import 'package:forevernote/services/backup/google_auth.dart';
import 'package:forevernote/services/backup/google_drive_service.dart';
import 'package:forevernote/services/maintenance/delete_all_data_service.dart';
import 'package:http/http.dart' as http;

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

  @override
  Future<void> deleteAllData() async {
    deleted = true;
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
    addTearDown(database.close);
    addTearDown(storage.clearMetadata);

    await database.createNote(title: 'Keep me', content: _delta('data'));
    final service = DeleteAllDataService(
      database: database,
      drive: drive,
      vaultStorage: storage,
    );

    await expectLater(
      service.deleteEverything(confirmation: 'delete', deleteCloud: true),
      throwsA(isA<DeleteAllDataException>()),
    );
    expect(drive.deleted, isFalse);
    expect(
      (await database.allNotes()).any((n) => n.title == 'Keep me'),
      isTrue,
    );
  });

  test('deletes cloud, local rows, and vault metadata', () async {
    final database = AppDatabase(NativeDatabase.memory());
    final drive = _FakeDrive();
    final storage = VaultStorage(namespace: 'forevernote.test.delete.all');
    addTearDown(database.close);
    addTearDown(storage.clearMetadata);

    final creation = await VaultCrypto(
      memoryKib: 1024,
      iterations: 1,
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
    );
    await service.deleteEverything(confirmation: 'DELETE', deleteCloud: true);

    expect(drive.deleted, isTrue);
    expect(await database.allNotes(), isEmpty);
    expect(await database.allNotebooks(), isEmpty);
    expect(await database.allTags(), isEmpty);
    expect(await database.allAttachments(), isEmpty);
    expect(await database.allTemplates(), isEmpty);
    expect(await database.allNoteVersions(), isEmpty);
    expect(await database.allRecoveryPoints(), isEmpty);
    expect(await database.allSettings(), isEmpty);
    expect(await storage.readMetadata(), isNull);
    expect(await storage.isBiometricsEnabled(), isFalse);
  });

  test('keeps local data when cloud deletion fails', () async {
    final database = AppDatabase(NativeDatabase.memory());
    final storage = VaultStorage(namespace: 'forevernote.test.delete.fail');
    addTearDown(database.close);
    addTearDown(storage.clearMetadata);

    await database.createNote(title: 'Still here', content: _delta('data'));
    final service = DeleteAllDataService(
      database: database,
      drive: _FailingDrive(),
      vaultStorage: storage,
    );

    await expectLater(
      service.deleteEverything(confirmation: 'DELETE', deleteCloud: true),
      throwsA(isA<DriveException>()),
    );
    expect(
      (await database.allNotes()).any((note) => note.title == 'Still here'),
      isTrue,
    );
  });
}

class _FailingDrive extends _FakeDrive {
  @override
  Future<void> deleteAllData() async {
    throw const DriveException('cloud failure');
  }
}
