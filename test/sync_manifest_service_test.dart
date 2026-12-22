import 'dart:typed_data';

import 'package:drift/native.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:forevernote/data/app_database.dart';
import 'package:forevernote/security/vault_controller.dart';
import 'package:forevernote/security/vault_crypto.dart';
import 'package:forevernote/security/vault_models.dart';
import 'package:forevernote/services/backup/google_auth.dart';
import 'package:forevernote/services/backup/google_drive_service.dart';
import 'package:forevernote/services/backup/snapshot_document.dart';
import 'package:forevernote/services/backup/snapshot_file.dart';
import 'package:forevernote/services/maintenance/vault_operation_coordinator.dart';
import 'package:forevernote/services/sync/sync_manifest.dart';
import 'package:forevernote/services/sync/sync_manifest_service.dart';
import 'package:http/http.dart' as http;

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

class _FakeDrive extends GoogleDriveService {
  _FakeDrive() : super(_FakeAuth());

  final Map<String, Uint8List> snapshots = {};
  final Map<String, Uint8List> deltas = {};
  Uint8List? manifestBytes;
  VaultMetadata? remoteMetadata;

  @override
  bool get isConfigured => true;

  @override
  bool get requiresWebButton => false;

  @override
  String? get accountEmail => 'teste@forevernote.local';

  @override
  Future<bool> hasSavedSession() async => true;

  @override
  Future<VaultMetadata?> downloadVaultMetadata() async => remoteMetadata;

  @override
  Future<Uint8List?> downloadSyncManifest() async => manifestBytes;

  @override
  Future<void> uploadSyncManifest(Uint8List bytes) async {
    manifestBytes = bytes;
  }

  List<DriveBackupFile> _files(Map<String, Uint8List> source) => source.entries
      .map(
        (entry) => DriveBackupFile(
          id: entry.key,
          name: entry.key,
          size: entry.value.length,
          createdAt: DateTime.utc(2026, 1, 1),
        ),
      )
      .toList();

  @override
  Future<List<DriveBackupFile>> listSnapshots() async => _files(snapshots);

  @override
  Future<List<DriveBackupFile>> listDeltas() async => _files(deltas);

  Stream<List<int>> _chunks(Uint8List bytes) async* {
    for (var offset = 0; offset < bytes.length; offset += 29) {
      final end = offset + 29 < bytes.length ? offset + 29 : bytes.length;
      yield Uint8List.sublistView(bytes, offset, end);
    }
  }

  @override
  Stream<List<int>> downloadSnapshotStream(String fileId, {int? expectedSize}) {
    final bytes = snapshots[fileId];
    if (bytes == null) {
      throw const DriveException('Snapshot não encontrado.');
    }
    return _chunks(bytes);
  }

  @override
  Stream<List<int>> downloadDeltaStream(String fileId, {int? expectedSize}) {
    final bytes = deltas[fileId];
    if (bytes == null) {
      throw const DriveException('Delta não encontrado.');
    }
    return _chunks(bytes);
  }
}

SnapshotDocument _emptyDocument() {
  return SnapshotDocument(
    schemaVersion: SnapshotDocument.currentSchemaVersion,
    createdAt: DateTime.utc(2026, 1, 2, 3, 4, 5),
    deviceId: 'device-test',
    appVersion: '0.1.0',
    notebooks: const [
      {'id': 1, 'name': 'Minhas notas'},
    ],
    notes: const [],
    tags: const [],
    noteTags: const [],
    attachments: const [],
    settings: const [],
    syncIds: const [],
    tombstones: const [],
  );
}

Future<SyncManifestArtifact?> _neverClaim({
  required VaultSession session,
  required String deviceId,
  required DriveBackupFile file,
  required SnapshotDocumentKind kind,
  required VaultOperationToken token,
  required String? lastOwnSnapshotId,
  required DateTime? lastCloudSnapshotAt,
  required AppliedDeltaIndex appliedDeltas,
}) async => null;

void main() {
  final crypto = VaultCrypto(
    memoryKib: 16 * 1024,
    iterations: 2,
    parallelism: 1,
  );

  late AppDatabase database;
  late _FakeDrive drive;
  late SyncManifestService service;
  late VaultCreation creation;
  late VaultSession session;

  setUp(() async {
    database = AppDatabase(NativeDatabase.memory());
    drive = _FakeDrive();
    service = SyncManifestService(
      database,
      drive,
      claimUnlistedArtifact: _neverClaim,
    );
    creation = await crypto.createVault(password: 'senha-do-teste');
    session = VaultSession(
      metadata: creation.metadata,
      masterKey: creation.masterKey,
    );
  });

  tearDown(() async {
    await database.close();
  });

  Future<Uint8List> sealWith(VaultMetadata metadata, Uint8List masterKey) {
    return SnapshotFile.seal(
      document: _emptyDocument(),
      metadata: metadata,
      masterKey: masterKey,
    );
  }

  group('writeManifest blessing verification', () {
    test('blesses only artifacts that decrypt under this vault key', () async {
      final valid = await sealWith(creation.metadata, creation.masterKey);

      final tampered = Uint8List.fromList(valid);
      tampered[tampered.length - 5] ^= 0x01;

      final foreignCreation = await crypto.createVault(
        password: 'outra-senha-1',
      );
      final foreign = await sealWith(
        foreignCreation.metadata,
        foreignCreation.masterKey,
      );

      drive.snapshots['valid.fnec'] = valid;
      drive.snapshots['tampered.fnec'] = tampered;
      drive.snapshots['foreign.fnec'] = foreign;
      drive.snapshots['garbage.fnec'] = Uint8List.fromList([1, 2, 3]);

      final manifest = await service.writeManifest(
        session: session,
        deviceId: 'device-test',
        remoteSequence: 0,
        localSequence: 0,
        now: DateTime.utc(2026, 1, 2),
        token: VaultOperationToken(),
        previousManifest: null,
        knownArtifacts: const {},
        appliedDeltas: AppliedDeltaIndex(),
      );

      expect(manifest.artifacts.map((artifact) => artifact.id), ['valid.fnec']);

      // The published manifest opens under this vault's key and
      // lists only the verified artifact.
      final published = await SyncManifestFile.parse(drive.manifestBytes!)
          .open(creation.masterKey);
      expect(published.artifacts.map((artifact) => artifact.id), [
        'valid.fnec',
      ]);
      expect(
        published.artifacts.single.sha256,
        manifest.artifacts.single.sha256,
      );
    });

    test(
      'publishAfterRestore does not publish over a tampered artifact',
      () async {
        final valid = await sealWith(creation.metadata, creation.masterKey);
        final tampered = Uint8List.fromList(valid);
        tampered[tampered.length - 5] ^= 0x01;
        drive.snapshots['tampered.fnec'] = tampered;

        await service.publishAfterRestore(
          masterKey: creation.masterKey,
          vaultId: creation.metadata.vaultId,
          token: VaultOperationToken(),
        );

        expect(drive.manifestBytes, isNull);
      },
    );

    test(
      'publishAfterRestore publishes when every artifact verifies',
      () async {
        drive.snapshots['valid.fnec'] = await sealWith(
          creation.metadata,
          creation.masterKey,
        );

        await service.publishAfterRestore(
          masterKey: creation.masterKey,
          vaultId: creation.metadata.vaultId,
          token: VaultOperationToken(),
        );

        expect(drive.manifestBytes, isNotNull);
        final published = await SyncManifestFile.parse(drive.manifestBytes!)
            .open(creation.masterKey);
        expect(published.artifacts.map((artifact) => artifact.id), [
          'valid.fnec',
        ]);
      },
    );

    test(
      'publishAfterRestore advances past the remote manifest sequence',
      () async {
        drive.snapshots['valid.fnec'] = await sealWith(
          creation.metadata,
          creation.masterKey,
        );
        drive.manifestBytes = await SyncManifestFile.seal(
          manifest: SyncManifest(
            vaultId: creation.metadata.vaultId,
            sequence: 7,
            updatedAt: DateTime.utc(2026, 1, 1),
            deviceId: 'other-device',
            snapshotCount: 1,
            deltaCount: 0,
          ),
          masterKey: creation.masterKey,
        );

        await service.publishAfterRestore(
          masterKey: creation.masterKey,
          vaultId: creation.metadata.vaultId,
          token: VaultOperationToken(),
        );

        final published = await SyncManifestFile.parse(drive.manifestBytes!)
            .open(creation.masterKey);
        expect(published.sequence, greaterThan(7));
        expect(published.sequence, 8);
      },
    );
  });

  group('assertRemoteVaultMatches with unreadable manifests', () {
    test('tolerates a structurally corrupt manifest when the remote '
        'metadata is exactly this session\'s', () async {
      drive.remoteMetadata = creation.metadata;
      drive.manifestBytes = Uint8List.fromList([1, 2, 3, 4]);

      await service.assertRemoteVaultMatches(session);
    });

    test('refuses a structurally corrupt manifest when the remote '
        'metadata diverges from this session\'s', () async {
      // Same vault, same metadataVersion, different wrapped keys:
      // a tampered/rolled-back vault.json whose hash cannot match.
      drive.remoteMetadata = creation.metadata.copyWith(
        passwordKey: creation.metadata.recoveryKey,
      );
      drive.manifestBytes = Uint8List.fromList([1, 2, 3, 4]);

      await expectLater(
        service.assertRemoteVaultMatches(session),
        throwsA(
          isA<DriveException>().having(
            (error) => error.message,
            'message',
            anyOf(contains('corrompido'), contains('corrupted')),
          ),
        ),
      );
    });

    test('refuses a well-formed manifest that does not open under this '
        'vault\'s key', () async {
      drive.remoteMetadata = creation.metadata;
      drive.manifestBytes = await SyncManifestFile.seal(
        manifest: SyncManifest(
          vaultId: creation.metadata.vaultId,
          sequence: 7,
          updatedAt: DateTime.utc(2026, 1, 2),
          deviceId: 'device-test',
          snapshotCount: 0,
          deltaCount: 0,
        ),
        masterKey: Uint8List.fromList(List<int>.filled(32, 7)),
      );

      await expectLater(
        service.assertRemoteVaultMatches(session),
        throwsA(
          isA<DriveException>().having(
            (error) => error.message,
            'message',
            anyOf(
              contains('não pôde ser aberto'),
              contains('could not be opened'),
            ),
          ),
        ),
      );
    });
  });
}
