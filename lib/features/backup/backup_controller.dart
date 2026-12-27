import 'dart:async';
import 'dart:convert';
import 'dart:typed_data';

import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../core/app_config.dart';
import '../../core/app_providers.dart';
import '../../core/delta_utils.dart';
import '../../core/formatting.dart';
import '../../core/non_fatal_errors.dart';
import '../../data/app_database.dart';
import '../habits/habit_providers.dart';
import '../../data/database_lifecycle.dart';
import '../../data/restore_staging.dart';
import '../../data/vault_database_installer.dart';
import '../../l10n/app_strings.dart';
import '../../security/vault_controller.dart';
import '../../security/vault_crypto.dart';
import '../../security/vault_models.dart';
import '../../services/backup/google_auth.dart';
import '../../services/backup/google_auth_sign_in.dart';
import '../../services/backup/google_drive_service.dart';
import '../../services/backup/recovery_point_service.dart';
import '../../services/backup/snapshot_document.dart';
import '../../services/backup/snapshot_file.dart';
import '../../services/backup/snapshot_restore_stream.dart';
import '../../services/backup/sync_blob_file.dart';
import '../../services/maintenance/vault_operation_coordinator.dart';
import '../../services/sync/note_sync_baselines.dart';
import '../../services/sync/snapshot_merge_service.dart';
import '../../services/sync/sync_integrity_policy.dart';
import '../../services/sync/sync_manifest.dart';
import '../../services/sync/sync_manifest_service.dart';
import '../../services/service_providers.dart';

// -----------------------------------------------------------------------------
// Google Drive
// -----------------------------------------------------------------------------

final googleAuthServiceProvider = Provider<GoogleAuthService>((ref) {
  final service = createGoogleAuthService();
  ref.onDispose(() {
    if (service is GoogleSignInAuthService) {
      service.dispose();
    }
  });
  return service;
});

final googleDriveServiceProvider = Provider<GoogleDriveService>((ref) {
  return GoogleDriveService(ref.watch(googleAuthServiceProvider));
});

class BackupState {
  const BackupState({
    required this.configured,
    this.connected = false,
    this.busy = false,
    this.accountEmail,
    this.message,
    this.error,
    this.backups = const [],
    this.lastBackupAt,
    this.lastSyncAt,
    this.pendingChanges = false,
    this.lastAttemptAt,
    this.lastSuccessAt,
    this.lastHealthError,
    this.lastHealthOperation,
    this.spaceSnapshotBytes = 0,
    this.spaceDeltaBytes = 0,
    this.progress,
  });

  final bool configured;
  final bool connected;
  final bool busy;
  final String? accountEmail;
  final String? message;
  final String? error;
  final List<DriveBackupFile> backups;
  final DateTime? lastBackupAt;
  final DateTime? lastSyncAt;
  final bool pendingChanges;
  final DateTime? lastAttemptAt;
  final DateTime? lastSuccessAt;
  final String? lastHealthError;
  final String? lastHealthOperation;
  final int spaceSnapshotBytes;
  final int spaceDeltaBytes;

  /// Progress of the current sync/backup operation (0.0 to 1.0), or null
  /// when the operation has no measurable steps (refresh, connect, restore)
  /// or no operation is running.
  final double? progress;

  BackupState copyWith({
    bool? configured,
    bool? connected,
    bool? busy,
    String? accountEmail,
    String? message,
    String? error,
    List<DriveBackupFile>? backups,
    DateTime? lastBackupAt,
    DateTime? lastSyncAt,
    bool? pendingChanges,
    DateTime? lastAttemptAt,
    DateTime? lastSuccessAt,
    String? lastHealthError,
    String? lastHealthOperation,
    int? spaceSnapshotBytes,
    int? spaceDeltaBytes,
    double? progress,
    bool clearMessage = false,
    bool clearError = false,
    bool clearAccount = false,
    bool clearHealthError = false,
    bool clearProgress = false,
  }) {
    return BackupState(
      configured: configured ?? this.configured,
      connected: connected ?? this.connected,
      busy: busy ?? this.busy,
      accountEmail: clearAccount ? null : (accountEmail ?? this.accountEmail),
      message: clearMessage ? null : (message ?? this.message),
      error: clearError ? null : (error ?? this.error),
      backups: backups ?? this.backups,
      lastBackupAt: lastBackupAt ?? this.lastBackupAt,
      lastSyncAt: lastSyncAt ?? this.lastSyncAt,
      pendingChanges: pendingChanges ?? this.pendingChanges,
      lastAttemptAt: lastAttemptAt ?? this.lastAttemptAt,
      lastSuccessAt: lastSuccessAt ?? this.lastSuccessAt,
      lastHealthError: clearHealthError
          ? null
          : (lastHealthError ?? this.lastHealthError),
      lastHealthOperation: lastHealthOperation ?? this.lastHealthOperation,
      spaceSnapshotBytes: spaceSnapshotBytes ?? this.spaceSnapshotBytes,
      spaceDeltaBytes: spaceDeltaBytes ?? this.spaceDeltaBytes,
      progress: clearProgress ? null : (progress ?? this.progress),
    );
  }
}

class RestoreNeedsCredentials implements Exception {
  const RestoreNeedsCredentials(this.metadata);

  final VaultMetadata metadata;

  String get message =>
      'Este backup pertence a outro cofre. Informe a senha ou a chave de '
      'recuperação.';
}

class RestoreOutcome {
  const RestoreOutcome({
    required this.document,
    required this.metadata,
    required this.adoptedVault,
    required this.noteCount,
    required this.attachmentCount,
  });

  /// The decoded document when restored through the in-memory path; null
  /// when restored through the streaming path (counts carry the summary).
  final SnapshotDocument? document;
  final VaultMetadata metadata;
  final bool adoptedVault;
  final int noteCount;
  final int attachmentCount;
}

class BackupRestoreTestResult {
  const BackupRestoreTestResult({
    required this.success,
    required this.message,
    this.noteCount = 0,
    this.attachmentCount = 0,
    this.duration,
  });

  final bool success;
  final String message;
  final int noteCount;
  final int attachmentCount;
  final Duration? duration;
}

class BackupController extends Notifier<BackupState> {
  static const String _healthAttemptKey = 'backupHealthLastAttemptAt';
  static const String _healthSuccessKey = 'backupHealthLastSuccessAt';
  static const String _healthErrorKey = 'backupHealthLastError';
  static const String _healthOperationKey = 'backupHealthLastOperation';
  static const String _pendingManifestArtifactsKey = 'pendingManifestArtifacts';

  final VaultCrypto _crypto = VaultCrypto();

  GoogleDriveService get _drive => ref.read(googleDriveServiceProvider);

  SyncManifestService get _manifestService => SyncManifestService(
    _db,
    _drive,
    claimUnlistedArtifact: _claimOwnUnlistedArtifact,
  );
  AppDatabase get _db => ref.read(databaseProvider);

  @override
  BackupState build() {
    // Watch so the session restore re-runs when the bootstrap swaps in
    // a fresh database instance after unlock: the first attempt races
    // the lock-time close at startup and may find the database
    // suspended, which must not stick on the default health fields.
    final database = ref.watch(databaseProvider);
    database.remoteBlobLoader = _loadRemoteBlob;
    // The web auth service can renew an expired Google token from a later
    // user gesture; reconnect automatically when that happens.
    final auth = ref.watch(googleAuthServiceProvider);
    final sessionSubscription = auth is GoogleSignInAuthService
        ? auth.sessionEvents.listen((_) {
            unawaited(_restoreSession());
          })
        : null;
    ref.onDispose(() {
      unawaited(sessionSubscription?.cancel());
    });
    Future<void>.microtask(_restoreSession);
    return BackupState(configured: _drive.isConfigured);
  }

  Future<void> _restoreSession() async {
    try {
      await _restoreSessionInternal();
    } catch (error, stackTrace) {
      // Best-effort: the database may be suspended (vault locked)
      // while this runs at startup. Never surface as an unhandled
      // async error; the next database swap (unlock) retries via the
      // watch in build().
      NonFatalErrors.report(
        error,
        context: 'backup:restore-session',
        stackTrace: stackTrace,
      );
    }
  }

  Future<void> _restoreSessionInternal() async {
    if (_db.isClosed) {
      // Onboarding/locked: the database is intentionally suspended, but the
      // Google auth SDK should still initialize while the page loads so a
      // later Connect click can open its popup inside the user gesture.
      if (_drive.isConfigured) {
        try {
          await _drive.hasSavedSession();
        } catch (error, stackTrace) {
          NonFatalErrors.report(
            error,
            context: 'backup:restore-auth',
            stackTrace: stackTrace,
          );
        }
      }
      return;
    }
    final last = await _db.getSetting('lastBackupAt');
    final lastSync = await _db.getSetting('lastSyncAt');
    final lastAttempt = await _db.getSetting(_healthAttemptKey);
    final lastSuccess = await _db.getSetting(_healthSuccessKey);
    final healthError = await _db.getSetting(_healthErrorKey);
    final healthOperation = await _db.getSetting(_healthOperationKey);
    state = state.copyWith(
      lastBackupAt: last == null ? null : DateTime.tryParse(last),
      lastSyncAt: lastSync == null ? null : DateTime.tryParse(lastSync),
      lastAttemptAt: lastAttempt == null
          ? null
          : DateTime.tryParse(lastAttempt),
      lastSuccessAt: lastSuccess == null
          ? null
          : DateTime.tryParse(lastSuccess),
      lastHealthError: healthError == null || healthError.isEmpty
          ? null
          : healthError,
      lastHealthOperation: healthOperation == null || healthOperation.isEmpty
          ? null
          : healthOperation,
      clearHealthError: healthError == null || healthError.isEmpty,
      configured: _drive.isConfigured,
    );
    if (!_drive.isConfigured) {
      return;
    }
    final saved = await _drive.hasSavedSession();
    final restoreSyncPending =
        (await _db.getSetting('restoreSyncPending') ?? '') == 'true';
    state = state.copyWith(
      connected: saved,
      accountEmail: saved ? _drive.accountEmail : null,
      pendingChanges: restoreSyncPending ? true : null,
      clearAccount: !saved,
    );
    if (saved) {
      await refresh(silent: true);
      final session = ref.read(vaultControllerProvider).session;
      if (restoreSyncPending &&
          session != null &&
          ref.mounted &&
          !ref.read(databaseProvider).isClosed) {
        // Bootstrap restores reload the app; pull deltas left on Drive right
        // away instead of waiting for the periodic auto-sync timer.
        unawaited(syncNow(session));
      }
    }
  }

  void markPendingChanges() {
    if (!state.pendingChanges) {
      state = state.copyWith(pendingChanges: true);
    }
  }

  Future<bool> connect() async {
    return _run(VaultOperationKind.backup, (token) async {
      await _drive.connect();
      token.throwIfCancelled();
      final saved = await _drive.hasSavedSession();
      token.throwIfCancelled();
      final backups = saved
          ? await _drive.listSnapshots()
          : const <DriveBackupFile>[];
      token.throwIfCancelled();
      state = state.copyWith(
        connected: saved,
        accountEmail: _drive.accountEmail,
        backups: backups,
        message: AppStrings.tr('Conta Google conectada.'),
      );
    });
  }

  Future<void> disconnect() async {
    if (state.busy) {
      return;
    }
    try {
      await _drive.disconnect();
    } catch (error) {
      if (ref.mounted) {
        state = state.copyWith(error: _describe(error), clearMessage: true);
      }
      return;
    }
    if (ref.mounted) {
      state = state.copyWith(
        connected: false,
        accountEmail: null,
        backups: const [],
        spaceSnapshotBytes: 0,
        spaceDeltaBytes: 0,
        clearAccount: true,
        message: AppStrings.tr('Conta desconectada.'),
      );
    }
  }

  Future<void> refresh({bool silent = false}) async {
    if (!_drive.isConfigured) {
      return;
    }
    await _run(VaultOperationKind.backup, (token) async {
      final backups = await _drive.listSnapshots();
      token.throwIfCancelled();
      var deltas = const <DriveBackupFile>[];
      try {
        deltas = await _drive.listDeltas();
        token.throwIfCancelled();
      } catch (error) {
        // Snapshots are already useful if listing deltas fails.
        NonFatalErrors.report(error, context: 'backup:list-deltas');
      }
      state = state.copyWith(
        backups: backups,
        connected: true,
        spaceSnapshotBytes: _sumFileSizes(backups),
        spaceDeltaBytes: _sumFileSizes(deltas),
      );
      if (!silent) {
        state = state.copyWith(
          message: AppStrings.tr('Lista de backups atualizada.'),
        );
      }
    });
  }

  static int _sumFileSizes(Iterable<DriveBackupFile> files) =>
      files.fold<int>(0, (total, file) => total + file.size);

  Future<void> _recordHealthStart(VaultOperationKind kind, DateTime at) async {
    if (!_db.isClosed) {
      try {
        await _db.runInternalWrite(() async {
          await _db.setSetting(_healthAttemptKey, at.toUtc().toIso8601String());
          await _db.setSetting(_healthOperationKey, kind.name);
        });
      } catch (error, stackTrace) {
        NonFatalErrors.report(
          error,
          context: 'backup:health-start',
          stackTrace: stackTrace,
        );
      }
    }
    if (ref.mounted) {
      state = state.copyWith(
        lastAttemptAt: at,
        lastHealthOperation: kind.name,
        clearHealthError: true,
      );
    }
  }

  Future<void> _recordHealthSuccess(
    VaultOperationKind kind,
    DateTime at,
  ) async {
    if (!_db.isClosed) {
      try {
        await _db.runInternalWrite(() async {
          await _db.setSetting(_healthSuccessKey, at.toUtc().toIso8601String());
          await _db.setSetting(_healthErrorKey, '');
          await _db.setSetting(_healthOperationKey, kind.name);
        });
      } catch (error, stackTrace) {
        NonFatalErrors.report(
          error,
          context: 'backup:health-success',
          stackTrace: stackTrace,
        );
      }
    }
    if (ref.mounted) {
      state = state.copyWith(
        lastSuccessAt: at,
        lastHealthOperation: kind.name,
        clearHealthError: true,
      );
    }
  }

  Future<void> _recordHealthFailure(
    VaultOperationKind kind,
    String message,
  ) async {
    if (!_db.isClosed) {
      try {
        await _db.runInternalWrite(() async {
          await _db.setSetting(_healthErrorKey, message);
          await _db.setSetting(_healthOperationKey, kind.name);
        });
      } catch (error, stackTrace) {
        NonFatalErrors.report(
          error,
          context: 'backup:health-failure',
          stackTrace: stackTrace,
        );
      }
    }
    if (ref.mounted) {
      state = state.copyWith(
        lastHealthError: message,
        lastHealthOperation: kind.name,
      );
    }
  }

  Future<bool> createBackup(VaultSession session) async {
    return _run(VaultOperationKind.backup, (token) async {
      _reportProgress(0);
      final now = DateTime.now();
      // An explicit backup may repair a *missing* manifest, but a manifest
      // that exists and cannot be opened with this vault's key (wrong key
      // or corruption) must never be overwritten: it may belong to another
      // vault sharing the same Drive account.
      SyncManifest? remoteManifest;
      try {
        remoteManifest = await _manifestService.readManifest(session);
      } on FormatException {
        final existing = await _drive.downloadSyncManifest();
        if (existing != null) {
          // Structurally corrupt bytes (not even a manifest file) can be
          // repaired; a well-formed manifest that fails to open belongs to
          // another vault/key and must never be overwritten.
          var structurallyCorrupt = false;
          try {
            SyncManifestFile.parse(existing);
          } on FormatException {
            structurallyCorrupt = true;
          }
          if (!structurallyCorrupt) {
            rethrow;
          }
        }
        remoteManifest = null;
      }
      token.throwIfCancelled();
      if (remoteManifest != null) {
        // Explicit backup may repair a missing manifest, but must still refuse
        // a rolled-back remote manifest when one is present.
        await _validateRemoteIntegrity(
          remoteManifest: remoteManifest,
          remoteSequence: remoteManifest.sequence,
          localSequence: await _localManifestSequence(),
        );
      }
      await _manifestService.assertRemoteVaultMatches(session);
      _reportProgress(0.08);
      token.throwIfCancelled();
      final document = await SnapshotDocument.capture(_db, externalBlobs: true);
      _reportProgress(0.16);
      token.throwIfCancelled();
      await _ensureDocumentBlobsUploaded(
        document,
        session,
        token,
        onProgress: (fraction) => _reportRangeProgress(0.16, 0.45, fraction),
      );
      _reportProgress(0.45);
      token.throwIfCancelled();
      await _drive.uploadVaultMetadata(session.metadata);
      _reportProgress(0.48);
      token.throwIfCancelled();
      await _manifestService.assertRemoteVaultMatches(session);
      final uploaded = await _uploadSealedWithProgress(
        fileName: SnapshotFile.fileNameFor(now),
        document: document,
        session: session,
        snapshot: true,
        onProgress: (fraction) => _reportRangeProgress(0.48, 0.80, fraction),
      );
      _reportProgress(0.82);
      token.throwIfCancelled();
      final file = uploaded.file;
      final snapshotArtifact = SyncManifestArtifact(
        id: file.id,
        name: file.name,
        kind: SnapshotDocumentKind.snapshot,
        sha256: uploaded.sha256,
        sequence: 0,
        coversDeltaIds: document.coversDeltaIds,
      );
      final knownArtifacts = await _readPendingArtifacts();
      knownArtifacts[SyncManifestService.artifactKey(
            SnapshotDocumentKind.snapshot,
            file.id,
          )] =
          snapshotArtifact;
      await _rememberPendingArtifact(snapshotArtifact);
      await NoteSyncBaselines(_db).rememberDocument(document);
      await _db.setSetting('lastOwnSnapshotId', file.id);
      final nowIso = now.toUtc().toIso8601String();
      await _db.setSetting('lastBackupAt', nowIso);
      await _db.setSetting('lastCloudSnapshotAt', nowIso);
      _reportProgress(0.86);
      token.throwIfCancelled();
      final deviceId = await _db.getOrCreateDeviceId();
      _reportProgress(0.88);
      // Manifest first, prune second (same ordering rule as syncNow).
      final writtenManifest = await _manifestService.writeManifest(
        session: session,
        deviceId: deviceId,
        remoteSequence: remoteManifest?.sequence ?? 0,
        localSequence: await _localManifestSequence(),
        now: now,
        token: token,
        previousManifest: remoteManifest,
        knownArtifacts: knownArtifacts,
        appliedDeltas: await _readAppliedDeltas(),
      );
      _reportProgress(0.94);
      token.throwIfCancelled();
      final pruneResult = await _pruneBackups(manifest: writtenManifest);
      _reportProgress(0.98);
      token.throwIfCancelled();
      final messageParts = <String>[
        AppStrings.tr(
          'Backup enviado: {notes} nota(s), {size}.',
          args: {'notes': document.noteCount, 'size': formatBytes(file.size)},
        ),
        if (pruneResult.errors.isNotEmpty)
          AppStrings.tr(
            'limpeza da nuvem falhou em {count} arquivo(s)',
            args: {'count': pruneResult.errors.length},
          ),
        if (_drive.hasDuplicateFolders)
          AppStrings.tr(
            'pastas duplicadas detectadas no Drive; usando a mais antiga',
          ),
      ];
      state = state.copyWith(
        backups: pruneResult.files,
        connected: true,
        accountEmail: _drive.accountEmail,
        lastBackupAt: now,
        message: messageParts.join(' '),
      );
      _reportProgress(1);
    });
  }

  Future<bool> syncNow(VaultSession session) {
    return _run(
      VaultOperationKind.sync,
      (token) => _syncNowLocked(session, token),
    );
  }

  Future<void> _syncNowLocked(
    VaultSession session,
    VaultOperationToken token, {
    Set<String> latestWinsNoteSyncIds = const <String>{},
  }) async {
    _reportProgress(0);
    final now = DateTime.now();
    final deviceId = await _db.getOrCreateDeviceId();
    final lastSyncAt = DateTime.tryParse(
      await _db.getSetting('lastSyncAt') ?? '',
    );
    final restoreWatermark = DateTime.tryParse(
      await _db.getSetting('syncRestoreWatermarkAt') ?? '',
    );
    final applied = await _readAppliedDeltas();
    token.throwIfCancelled();
    _reportProgress(0.04);
    final backups = await _drive.listSnapshots();
    token.throwIfCancelled();
    _reportProgress(0.08);
    final deltas = await _drive.listDeltas();
    token.throwIfCancelled();
    _reportProgress(0.12);
    await _importLegacyAppliedDeltas(applied, deltas);
    final remoteManifest = await _manifestService.readManifest(session);
    token.throwIfCancelled();
    final remoteSequence = remoteManifest?.sequence ?? 0;
    final localSequence = await _localManifestSequence();
    await _validateRemoteIntegrity(
      remoteManifest: remoteManifest,
      remoteSequence: remoteSequence,
      localSequence: localSequence,
    );
    _reportProgress(0.18);
    bool isListed(DriveBackupFile file, SnapshotDocumentKind kind) {
      final manifest = remoteManifest;
      if (manifest == null || !manifest.enforcesArtifacts) {
        return true;
      }
      return manifest.artifactFor(file.id, kind) != null;
    }

    // Unlisted artifacts are never applied: a file can remain unlisted after
    // an interrupted upload or a concurrent manifest write, and a malicious
    // provider must not be able to inject one. The owning device republishes
    // its own unlisted artifacts; readers simply skip them.
    final listedBackups = backups
        .where((file) => isListed(file, SnapshotDocumentKind.snapshot))
        .toList();
    final pendingDeltas =
        deltas
            .where(
              (delta) =>
                  !applied.isApplied(delta) &&
                  !delta.name.startsWith('${deviceId}_') &&
                  isListed(delta, SnapshotDocumentKind.delta) &&
                  (restoreWatermark == null ||
                      (delta.createdAt?.isAfter(restoreWatermark) ?? false)),
            )
            .toList()
          ..sort(_compareDeltas);
    final mergeResult = SnapshotMergeResult();
    final latestSnapshot = listedBackups.isNotEmpty
        ? listedBackups.first
        : null;
    final lastOwnSnapshotId = await _db.getSetting('lastOwnSnapshotId');
    final snapshotIsNewer =
        latestSnapshot?.createdAt != null &&
        (lastSyncAt == null || latestSnapshot!.createdAt!.isAfter(lastSyncAt));
    final snapshotAfterRestore =
        restoreWatermark == null ||
        (latestSnapshot?.createdAt?.isAfter(restoreWatermark) ?? true);
    // A synced device that already applied (or is about to apply in this
    // sync) every delta covered by the newest snapshot already has that
    // state: downloading the whole snapshot again would only waste
    // bandwidth/disk. New devices (lastSyncAt null) still bootstrap from it.
    final snapshotArtifact = latestSnapshot == null
        ? null
        : remoteManifest?.artifactFor(
            latestSnapshot.id,
            SnapshotDocumentKind.snapshot,
          );
    final pendingDeltaIds = {for (final delta in pendingDeltas) delta.id};
    final snapshotCovered =
        lastSyncAt != null &&
        snapshotArtifact != null &&
        snapshotArtifact.coversDeltaIds.isNotEmpty &&
        snapshotArtifact.coversDeltaIds.every(
          (id) => applied.ids.contains(id) || pendingDeltaIds.contains(id),
        );
    final shouldApplySnapshot =
        latestSnapshot != null &&
        snapshotAfterRestore &&
        latestSnapshot.id != lastOwnSnapshotId &&
        (lastSyncAt == null || snapshotIsNewer) &&
        !snapshotCovered;

    // Download, authenticate and validate every remote document before any
    // local mutation (including recovery point capture).
    final knownArtifacts = await _readPendingArtifacts();
    _PreparedSnapshot? preparedSnapshot;
    if (shouldApplySnapshot) {
      _reportProgress(0.20);
      preparedSnapshot = await _prepareRemoteSnapshot(
        session: session,
        snapshot: latestSnapshot,
        localDeviceId: deviceId,
        manifest: remoteManifest,
        token: token,
      );
      final pendingKey = SyncManifestService.artifactKey(
        SnapshotDocumentKind.snapshot,
        latestSnapshot.id,
      );
      knownArtifacts[pendingKey] = SyncManifestArtifact(
        id: latestSnapshot.id,
        name: latestSnapshot.name,
        kind: SnapshotDocumentKind.snapshot,
        sha256: preparedSnapshot.sha256,
        sequence: 0,
        coversDeltaIds:
            preparedSnapshot.parsed?.coversDeltaIds ??
            knownArtifacts[pendingKey]?.coversDeltaIds ??
            const [],
      );
      _reportProgress(0.36);
    }
    final preparedDeltas = <_PreparedDelta>[];
    final prepareStart = shouldApplySnapshot ? 0.36 : 0.18;
    for (var index = 0; index < pendingDeltas.length; index++) {
      final delta = pendingDeltas[index];
      final prepared = await _prepareRemoteDelta(
        session: session,
        delta: delta,
        manifest: remoteManifest,
        token: token,
      );
      preparedDeltas.add(prepared);
      knownArtifacts[SyncManifestService.artifactKey(
        SnapshotDocumentKind.delta,
        delta.id,
      )] = SyncManifestArtifact(
        id: delta.id,
        name: delta.name,
        kind: SnapshotDocumentKind.delta,
        sha256: prepared.sha256,
        sequence: 0,
      );
      _reportProgress(
        prepareStart +
            (0.50 - prepareStart) * (index + 1) / pendingDeltas.length,
      );
    }
    _reportProgress(0.50);
    token.throwIfCancelled();

    // Before replacing any local data, store an encrypted recovery point
    // inside the database itself.
    if (shouldApplySnapshot || pendingDeltas.isNotEmpty) {
      _reportProgress(0.52);
      token.throwIfCancelled();
      await RecoveryPointService(_db).capture('Antes de sincronizar');
      _reportProgress(0.56);
      token.throwIfCancelled();
    }

    // New device or a snapshot newer than the last sync: start from the
    // latest full snapshot before applying deltas.
    final snapshotParsed = preparedSnapshot?.parsed;
    if (snapshotParsed != null) {
      mergeResult.add(
        await SnapshotMergeService(_db).mergeParsed(
          snapshotParsed,
          latestWinsNoteSyncIds: latestWinsNoteSyncIds,
        ),
      );
    }
    _reportProgress(0.62);

    // Applies deltas from other devices that have not been seen yet.
    final appliedDeltas = await _applyPreparedDeltas(
      deviceId: deviceId,
      preparedDeltas: preparedDeltas,
      applied: applied,
      mergeResult: mergeResult,
      token: token,
      latestWinsNoteSyncIds: latestWinsNoteSyncIds,
    );
    _reportProgress(0.68);
    token.throwIfCancelled();

    if (mergeResult.remindersAdded +
            mergeResult.remindersUpdated +
            mergeResult.remindersDeleted >
        0) {
      token.throwIfCancelled();
      try {
        await ref.read(reminderServiceProvider).rescheduleAll();
      } catch (error) {
        // Reminders remain stored; notification scheduling is best effort.
        NonFatalErrors.report(error, context: 'backup:reschedule-reminders');
      }
    }
    if (mergeResult.habitsAdded +
            mergeResult.habitsUpdated +
            mergeResult.habitEntriesAdded +
            mergeResult.habitEntriesUpdated >
        0) {
      token.throwIfCancelled();
      try {
        await ref.read(habitServiceProvider).rescheduleReminders();
      } catch (error) {
        NonFatalErrors.report(error, context: 'backup:reschedule-habits');
      }
    }
    if (mergeResult.totalChanges > 0 || mergeResult.searchTextsUpdated > 0) {
      token.throwIfCancelled();
      try {
        // Merged attachments/images queued pending extraction rows during
        // the merge; reconcile and index them now instead of at the next start.
        await ref.read(searchIndexServiceProvider).syncIndex();
      } catch (error) {
        // Search indexing is retried on the next sync/start.
        NonFatalErrors.report(error, context: 'backup:process-pending');
      }
    }
    _reportProgress(0.72);
    token.throwIfCancelled();

    // Keeps vault.json (public vault metadata) up to date, after proving
    // the remote vault.json belongs to this vault.
    await _manifestService.assertRemoteVaultMatches(session);
    await _drive.uploadVaultMetadata(session.metadata);
    _reportProgress(0.76);
    token.throwIfCancelled();

    // Uploads only what changed on this device since the last sync.
    _reportProgress(0.78);
    final (deltaDocument, uploadedDelta) = await _uploadLocalDelta(
      session: session,
      deviceId: deviceId,
      now: now,
      lastSyncAt: lastSyncAt,
      applied: applied,
      token: token,
      knownArtifacts: knownArtifacts,
      onProgress: (fraction) => _reportRangeProgress(0.78, 0.86, fraction),
    );
    if (deltaDocument != null) {
      await _uploadNoteSyncFilesForDelta(
        session: session,
        deltaDocument: deltaDocument,
        token: token,
      );
    }
    _reportProgress(0.86);
    token.throwIfCancelled();

    // Keeps a recent full snapshot for restoration on a new device.
    final uploadedBackup = await _uploadSnapshotIfDue(
      session: session,
      now: now,
      backups: backups,
      token: token,
      knownArtifacts: knownArtifacts,
      onProgress: (fraction) => _reportRangeProgress(0.86, 0.94, fraction),
    );
    _reportProgress(0.94);
    token.throwIfCancelled();

    // Seeds baselines for older notes that did not change in this sync.
    await NoteSyncBaselines(_db)
        .fillMissing(stableBefore: now.subtract(const Duration(seconds: 2)));
    token.throwIfCancelled();

    await _persistLegacyAppliedNames(applied);
    _reportProgress(0.93);
    // Publish the manifest before any pruning: if pruning fails or the
    // process dies mid-prune, freshly uploaded artifacts must already be
    // listed or every other device would skip them forever.
    final writtenManifest = await _manifestService.writeManifest(
      session: session,
      deviceId: deviceId,
      remoteSequence: remoteSequence,
      localSequence: localSequence,
      now: now,
      token: token,
      previousManifest: remoteManifest,
      knownArtifacts: knownArtifacts,
      appliedDeltas: applied,
    );
    _reportProgress(0.96);
    token.throwIfCancelled();
    await _db.setSetting('lastSyncAt', now.toUtc().toIso8601String());
    await _db.setSetting('restoreSyncPending', '');
    token.throwIfCancelled();
    final pruneResult = await _pruneBackups(manifest: writtenManifest);
    token.throwIfCancelled();
    final deltaPruneResult = await _pruneDeltas(manifest: writtenManifest);
    _reportProgress(0.99);
    final pruneWarnings = <String>[
      ...pruneResult.errors,
      ...deltaPruneResult.errors,
    ];
    token.throwIfCancelled();
    final list = pruneResult.files;
    final summary = mergeResult.totalChanges == 0
        ? AppStrings.tr(
            'Sincronização concluída. {count} nota(s) alterada(s) neste aparelho.',
            args: {'count': deltaDocument?.noteCount ?? 0},
          )
        : AppStrings.tr(
            'Sincronização: +{added} nota(s), {updated} atualizada(s), {deleted} removida(s), {conflicts} conflito(s).',
            args: {
              'added': mergeResult.notesAdded,
              'updated': mergeResult.notesUpdated,
              'deleted': mergeResult.notesDeleted,
              'conflicts': mergeResult.conflicts,
            },
          );
    final parts = <String>[
      summary,
      if (appliedDeltas > 0)
        AppStrings.tr(
          '{count} delta(s) remoto(s) aplicado(s)',
          args: {'count': appliedDeltas},
        ),
      if (uploadedDelta != null) AppStrings.tr('delta local enviado'),
      if (uploadedBackup != null)
        AppStrings.tr(
          'backup completo atualizado ({size})',
          args: {'size': formatBytes(uploadedBackup.size)},
        ),
      if (pruneWarnings.isNotEmpty)
        AppStrings.tr(
          'limpeza da nuvem falhou em {count} arquivo(s)',
          args: {'count': pruneWarnings.length},
        ),
      if (_drive.hasDuplicateFolders)
        AppStrings.tr(
          'pastas duplicadas detectadas no Drive; usando a mais antiga',
        ),
    ];
    state = state.copyWith(
      backups: list,
      connected: true,
      accountEmail: _drive.accountEmail,
      lastBackupAt: uploadedBackup != null ? now : state.lastBackupAt,
      lastSyncAt: now,
      pendingChanges: false,
      message: '${parts.join(' • ')}.',
    );
    _reportProgress(1);
  }

  /// Synchronizes only [noteId] (latest write wins, no conflict copies).
  ///
  /// Uses the sealed per-note file in Drive's `notes/` folder to download only
  /// the remote version of this item, and publishes a scoped delta when the
  /// local version wins so full sync on other devices also receives it.
  Future<bool> syncNote(VaultSession session, int noteId) {
    return _run(
      VaultOperationKind.sync,
      (token) => _syncNoteLocked(session, noteId, token),
    );
  }

  Future<void> _syncNoteLocked(
    VaultSession session,
    int noteId,
    VaultOperationToken token,
  ) async {
    _reportProgress(0);
    final now = DateTime.now();
    final deviceId = await _db.getOrCreateDeviceId();
    final note = await _db.getNote(noteId);
    if (note == null) {
      throw StateError(AppStrings.tr('A nota não existe mais neste aparelho.'));
    }
    final noteSyncId = await _db.ensureSyncId('note', noteId);
    token.throwIfCancelled();
    _reportProgress(0.08);
    final remoteManifest = await _manifestService.readManifest(session);
    token.throwIfCancelled();
    final remoteSequence = remoteManifest?.sequence ?? 0;
    final localSequence = await _localManifestSequence();
    await _validateRemoteIntegrity(
      remoteManifest: remoteManifest,
      remoteSequence: remoteSequence,
      localSequence: localSequence,
    );
    token.throwIfCancelled();
    _reportProgress(0.16);
    final restoreWatermarkRaw = await _db.getSetting('syncRestoreWatermarkAt');
    final restoreWatermarkAt = restoreWatermarkRaw == null
        ? null
        : DateTime.tryParse(restoreWatermarkRaw);
    var remoteFile = await _drive.findNoteSyncFile(noteSyncId);
    if (remoteFile != null &&
        restoreWatermarkAt != null &&
        remoteFile.createdAt != null &&
        !remoteFile.createdAt!.isAfter(restoreWatermarkAt)) {
      // Ignore pre-restore remote note files so a restored note is not
      // overwritten or re-trashed by stale cloud state.
      remoteFile = null;
    }
    token.throwIfCancelled();
    _reportProgress(0.30);
    ParsedSnapshotData? remoteData;
    if (remoteFile != null) {
      remoteData = await _downloadNoteSyncData(
        session: session,
        file: remoteFile,
        token: token,
      );
      _reportProgress(0.55);
    }
    token.throwIfCancelled();

    final localBefore = await _db.getNote(noteId);
    if (localBefore == null) {
      throw StateError(AppStrings.tr('A nota não existe mais neste aparelho.'));
    }
    if (remoteData != null) {
      final hasForeignNotes = remoteData.notes.any(
        (item) => item.syncId != noteSyncId,
      );
      final hasForeignNoteTombstones = remoteData.tombstones.any(
        (item) => item.entity == 'note' && item.syncId != noteSyncId,
      );
      final hasForeignTemplates = remoteData.templateRows.isNotEmpty;
      final matchingNotes = remoteData.notes
          .where((item) => item.syncId == noteSyncId)
          .length;
      final matchingTombstones = remoteData.tombstones
          .where((item) => item.entity == 'note' && item.syncId == noteSyncId)
          .length;
      if (hasForeignNotes ||
          hasForeignNoteTombstones ||
          hasForeignTemplates ||
          matchingNotes > 1 ||
          matchingTombstones > 1 ||
          matchingNotes + matchingTombstones == 0) {
        throw const DriveException(
          'O arquivo de sincronização da nota está inválido.',
        );
      }
    }
    final remoteNote = remoteData?.notes
        .where((item) => item.syncId == noteSyncId)
        .firstOrNull;
    final remoteTombstoneAt = remoteData?.tombstones
        .where((item) => item.entity == 'note' && item.syncId == noteSyncId)
        .map((item) => item.deletedAt)
        .firstOrNull;

    if (remoteData != null &&
        (remoteNote != null || remoteTombstoneAt != null)) {
      bool remoteWins;
      if (remoteTombstoneAt != null) {
        remoteWins = !localBefore.updatedAt.isAfter(remoteTombstoneAt);
      } else {
        final localHash =
            await NoteSyncBaselines(_db).currentNoteHash(noteId) ?? '';
        final remoteHash = _remoteNoteStateHash(remoteNote!);
        final timeCompare = localBefore.updatedAt.compareTo(
          remoteNote.updatedAt,
        );
        final revisionCompare = localBefore.revision.compareTo(
          remoteNote.revision,
        );
        final hashCompare = localHash.compareTo(remoteHash);
        if (timeCompare == 0 && revisionCompare == 0 && hashCompare == 0) {
          _reportProgress(1);
          state = state.copyWith(
            connected: true,
            accountEmail: _drive.accountEmail,
            message: AppStrings.tr('Nota já está sincronizada.'),
          );
          return;
        }
        remoteWins =
            timeCompare < 0 ||
            (timeCompare == 0 &&
                (revisionCompare < 0 ||
                    (revisionCompare == 0 && hashCompare < 0)));
      }
      if (remoteWins) {
        _reportProgress(0.65);
        final result = await SnapshotMergeService(_db)
            .mergeParsed(remoteData, latestWinsNoteSyncIds: {noteSyncId});
        token.throwIfCancelled();
        if (result.remindersAdded +
                result.remindersUpdated +
                result.remindersDeleted >
            0) {
          try {
            await ref.read(reminderServiceProvider).rescheduleAll();
          } catch (error) {
            NonFatalErrors.report(
              error,
              context: 'backup:reschedule-reminders',
            );
          }
        }
        if (result.habitsAdded +
                result.habitsUpdated +
                result.habitEntriesAdded +
                result.habitEntriesUpdated >
            0) {
          try {
            await ref.read(habitServiceProvider).rescheduleReminders();
          } catch (error) {
            NonFatalErrors.report(error, context: 'backup:reschedule-habits');
          }
        }
        if (result.totalChanges > 0 || result.searchTextsUpdated > 0) {
          try {
            await ref.read(searchIndexServiceProvider).syncIndex();
          } catch (error) {
            NonFatalErrors.report(error, context: 'backup:process-pending');
          }
        }
        _reportProgress(1);
        state = state.copyWith(
          connected: true,
          accountEmail: _drive.accountEmail,
          message: AppStrings.tr('Nota atualizada do Google Drive.'),
        );
        return;
      }
    }

    // No per-note file yet (legacy data or a device still on an older build):
    // if the cloud is ahead, do one full sync for this note with latest-wins
    // and then create the per-note file so future syncs stay scoped.
    if (remoteFile == null && remoteSequence > localSequence) {
      await _syncNowLocked(session, token, latestWinsNoteSyncIds: {noteSyncId});
      token.throwIfCancelled();
      if (await _db.getNote(noteId) != null) {
        await _uploadNoteSyncFileForNote(
          session: session,
          noteId: noteId,
          syncId: noteSyncId,
          token: token,
        );
      }
      _reportProgress(1);
      state = state.copyWith(
        connected: true,
        accountEmail: _drive.accountEmail,
        message: AppStrings.tr('Nota sincronizada com o Google Drive.'),
      );
      return;
    }

    _reportProgress(0.70);
    final localNote = await _db.getNote(noteId);
    if (localNote == null) {
      throw StateError(AppStrings.tr('A nota não existe mais neste aparelho.'));
    }
    var bumpedRevision = false;
    if (remoteNote != null && localNote.revision <= remoteNote.revision) {
      // Keep the revision monotonic across devices so a later full sync does
      // not treat this latest-wins edit as a stale replay.
      await _db.setNoteRevision(noteId, remoteNote.revision + 1);
      bumpedRevision = true;
    }
    final noteDoc = await SnapshotDocument.captureNote(_db, noteId);
    token.throwIfCancelled();
    _reportProgress(0.78);
    await _uploadNoteSyncFileDocument(
      session: session,
      syncId: noteSyncId,
      document: noteDoc,
      token: token,
    );
    token.throwIfCancelled();
    _reportProgress(0.86);
    final needsDelta =
        bumpedRevision ||
        await _noteNeedsRegularDeltaUpload(noteId, noteSyncId, localNote);
    if (needsDelta) {
      await _publishNoteDelta(
        session: session,
        deviceId: deviceId,
        now: now,
        document: noteDoc,
        remoteManifest: remoteManifest,
        token: token,
      );
    }
    _reportProgress(1);
    state = state.copyWith(
      connected: true,
      accountEmail: _drive.accountEmail,
      message: AppStrings.tr('Nota enviada para o Google Drive.'),
    );
  }

  Future<ParsedSnapshotData> _downloadNoteSyncData({
    required VaultSession session,
    required DriveBackupFile file,
    required VaultOperationToken token,
  }) async {
    final opened = await SnapshotFile.openStream(
      _drive.downloadSnapshotStream(file.id, expectedSize: file.size),
    );
    try {
      if (opened.file.metadata.vaultId != session.metadata.vaultId) {
        throw const DriveException(
          'O arquivo de sincronização da nota pertence a outro cofre.',
        );
      }
      if (opened.file.kind != SnapshotDocumentKind.delta) {
        throw const FormatException(
          'O arquivo de sincronização da nota é inválido.',
        );
      }
      final document = await opened.decrypt(
        session.masterKey,
        expectedKind: SnapshotDocumentKind.delta,
      );
      token.throwIfCancelled();
      if (document.documentKind != SnapshotDocumentKind.delta) {
        throw const FormatException(
          'O arquivo de sincronização da nota é inválido.',
        );
      }
      return ParsedSnapshotData.parse(document);
    } finally {
      await opened.cancel();
    }
  }

  String _remoteNoteStateHash(RemoteNote note) {
    return NoteSyncBaselines.hashNoteState(
      title: note.title,
      content: dehydrateInlineImages(note.content),
      notebookSyncId: note.notebookSyncId,
      isPinned: note.isPinned,
      isTrashed: note.isTrashed,
      tagSyncIds: note.tagSyncIds,
      attachmentSignatures: note.attachments.map(
        (row) => NoteSyncBaselines.attachmentSignature(
          id: row['id'] as String? ?? '',
          sha256: row['sha256'] as String? ?? '',
          name: row['name'] as String? ?? 'anexo',
          size: row['size'] as int? ?? 0,
        ),
      ),
    );
  }

  Future<bool> _noteNeedsRegularDeltaUpload(
    int noteId,
    String noteSyncId,
    Note note,
  ) async {
    final lastSyncAt = DateTime.tryParse(
      await _db.getSetting('lastSyncAt') ?? '',
    );
    if (lastSyncAt == null ||
        note.updatedAt.isAfter(
          lastSyncAt.subtract(const Duration(seconds: 2)),
        )) {
      return true;
    }
    final baselines = NoteSyncBaselines(_db);
    final saved = (await baselines.loadBaselines())[noteSyncId];
    if (saved == null) {
      return true;
    }
    final currentHash = await baselines.currentNoteHash(noteId);
    return currentHash == null || currentHash != saved.hash;
  }

  Future<void> _uploadNoteSyncFileDocument({
    required VaultSession session,
    required String syncId,
    required SnapshotDocument document,
    required VaultOperationToken token,
  }) async {
    token.throwIfCancelled();
    await _ensureDocumentBlobsUploaded(document, session, token);
    token.throwIfCancelled();
    final bytes = await SnapshotFile.seal(
      document: document,
      metadata: session.metadata,
      masterKey: session.masterKey,
    );
    token.throwIfCancelled();
    await _drive.uploadNoteSyncFile(syncId: syncId, bytes: bytes);
  }

  Future<void> _uploadNoteSyncFileForNote({
    required VaultSession session,
    required int noteId,
    required String syncId,
    required VaultOperationToken token,
  }) async {
    if (await _db.getNote(noteId) == null) {
      return;
    }
    final document = await SnapshotDocument.captureNote(_db, noteId);
    await _uploadNoteSyncFileDocument(
      session: session,
      syncId: syncId,
      document: document,
      token: token,
    );
  }

  Future<void> _uploadNoteSyncFilesForDelta({
    required VaultSession session,
    required SnapshotDocument deltaDocument,
    required VaultOperationToken token,
  }) async {
    final syncIdByLocalId = <int, String>{};
    for (final row in deltaDocument.syncIds) {
      final entity = row['entity'];
      final localId = row['localId'];
      final syncId = row['syncId'];
      if (entity == 'note' && localId is int && syncId is String) {
        syncIdByLocalId[localId] = syncId;
      }
    }
    final handled = <String>{};
    for (final row in deltaDocument.notes) {
      token.throwIfCancelled();
      final localId = row['id'];
      if (localId is! int) {
        continue;
      }
      final syncId = syncIdByLocalId[localId];
      if (syncId == null || !handled.add(syncId)) {
        continue;
      }
      if (await _db.getNote(localId) == null) {
        continue;
      }
      try {
        await _uploadNoteSyncFileForNote(
          session: session,
          noteId: localId,
          syncId: syncId,
          token: token,
        );
      } on VaultOperationCancelled {
        rethrow;
      } catch (error, stackTrace) {
        NonFatalErrors.report(
          error,
          context: 'backup:note-sync-file',
          stackTrace: stackTrace,
        );
      }
    }
    for (final row in deltaDocument.tombstones) {
      token.throwIfCancelled();
      if (row['entity'] != 'note') {
        continue;
      }
      final syncId = row['syncId'];
      if (syncId is! String || syncId.isEmpty || !handled.add(syncId)) {
        continue;
      }
      final deletedAt =
          DateTime.tryParse(row['deletedAt'] as String? ?? '') ??
          DateTime.now().toUtc();
      try {
        await _uploadNoteSyncTombstoneFile(
          session: session,
          syncId: syncId,
          deletedAt: deletedAt,
          token: token,
        );
      } on VaultOperationCancelled {
        rethrow;
      } catch (error, stackTrace) {
        NonFatalErrors.report(
          error,
          context: 'backup:note-sync-file',
          stackTrace: stackTrace,
        );
      }
    }
  }

  Future<void> _uploadNoteSyncTombstoneFile({
    required VaultSession session,
    required String syncId,
    required DateTime deletedAt,
    required VaultOperationToken token,
  }) async {
    token.throwIfCancelled();
    final document = SnapshotDocument(
      schemaVersion: SnapshotDocument.currentSchemaVersion,
      createdAt: DateTime.now().toUtc(),
      deviceId: await _db.getOrCreateDeviceId(),
      appVersion: AppConfig.appVersion,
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
          'deletedAt': deletedAt.toUtc().toIso8601String(),
        },
      ],
      templates: const [],
      externalBlobs: true,
      partial: true,
      documentKind: SnapshotDocumentKind.delta,
    );
    final bytes = await SnapshotFile.seal(
      document: document,
      metadata: session.metadata,
      masterKey: session.masterKey,
    );
    token.throwIfCancelled();
    await _drive.uploadNoteSyncFile(syncId: syncId, bytes: bytes);
  }

  Future<void> _publishNoteDelta({
    required VaultSession session,
    required String deviceId,
    required DateTime now,
    required SnapshotDocument document,
    required SyncManifest? remoteManifest,
    required VaultOperationToken token,
  }) async {
    await _manifestService.assertRemoteVaultMatches(session);
    final uploaded = await _uploadSealedWithProgress(
      fileName: '${deviceId}_${now.millisecondsSinceEpoch}.fnec',
      document: document,
      session: session,
      snapshot: false,
      onProgress: (fraction) => _reportRangeProgress(0.86, 0.96, fraction),
    );
    token.throwIfCancelled();
    final artifact = SyncManifestArtifact(
      id: uploaded.file.id,
      name: uploaded.file.name,
      kind: SnapshotDocumentKind.delta,
      sha256: uploaded.sha256,
      sequence: 0,
    );
    final knownArtifacts = await _readPendingArtifacts();
    knownArtifacts[SyncManifestService.artifactKey(
          SnapshotDocumentKind.delta,
          uploaded.file.id,
        )] =
        artifact;
    await _rememberPendingArtifact(artifact);
    await NoteSyncBaselines(_db).rememberDocument(document);
    await _db.recordAppliedDelta(
      fileId: uploaded.file.id,
      fileName: uploaded.file.name,
    );
    final applied = await _readAppliedDeltas();
    final localSequence = await _localManifestSequence();
    await _manifestService.writeManifest(
      session: session,
      deviceId: deviceId,
      remoteSequence: remoteManifest?.sequence ?? 0,
      localSequence: localSequence,
      now: now,
      token: token,
      previousManifest: remoteManifest,
      knownArtifacts: knownArtifacts,
      appliedDeltas: applied,
    );
    token.throwIfCancelled();
  }

  Future<void> _validateRemoteIntegrity({
    required SyncManifest? remoteManifest,
    required int remoteSequence,
    required int localSequence,
  }) async {
    final integrityEnabled =
        (await _db.getSetting('syncIntegrityCheck') ?? 'true') != 'false';
    if (!integrityEnabled) {
      return;
    }
    if (remoteManifest == null && localSequence > 0) {
      throw const SyncIntegrityException(
        'O manifesto de sincronização não existe mais no Drive. Outro aparelho pode ter restaurado um backup ou apagado os arquivos. Verifique antes de sincronizar.',
      );
    }
    if (SyncIntegrityPolicy.isRollback(
      remoteSequence: remoteSequence,
      localSequence: localSequence,
    )) {
      throw SyncIntegrityException(
        AppStrings.tr(
          'A nuvem parece ter voltado para uma versão anterior (sequência {remote} < {local}). Nada foi aplicado. Verifique o Google Drive ou desative a verificação de rollback nas configurações.',
          args: {'remote': remoteSequence, 'local': localSequence},
        ),
      );
    }
  }

  Future<_PreparedSnapshot> _prepareRemoteSnapshot({
    required VaultSession session,
    required DriveBackupFile snapshot,
    required String localDeviceId,
    required SyncManifest? manifest,
    required VaultOperationToken token,
  }) async {
    final artifact = await _manifestService.openRemoteArtifact(
      file: snapshot,
      kind: SnapshotDocumentKind.snapshot,
      manifest: manifest,
      token: token,
    );
    final remoteFile = artifact.opened.file;
    if (remoteFile.metadata.vaultId != session.metadata.vaultId) {
      await artifact.opened.cancel();
      throw const DriveException(
        'O backup mais recente no Drive pertence a outro cofre.',
      );
    }
    if (remoteFile.kind != SnapshotDocumentKind.snapshot) {
      await artifact.opened.cancel();
      throw const FormatException(
        'Um delta de sincronização não pode ser restaurado como backup completo.',
      );
    }
    final ParsedSnapshotData parsed;
    if (remoteFile.formatVersion == SnapshotFile.currentVersion) {
      // Streamed parse: no decoded document tree is materialized.
      parsed = await ParsedSnapshotData.fromPlaintextStream(
        artifact.opened.decryptStream(
          session.masterKey,
          expectedKind: SnapshotDocumentKind.snapshot,
        ),
      );
      if (!parsed.legacyDocumentKind &&
          parsed.documentKind != SnapshotDocumentKind.snapshot) {
        throw FormatException(
          AppStrings.tr('O tipo declarado no arquivo de backup não confere.'),
        );
      }
    } else {
      final remoteDocument = await artifact.opened.decrypt(
        session.masterKey,
        expectedKind: SnapshotDocumentKind.snapshot,
      );
      parsed = ParsedSnapshotData.parse(remoteDocument);
    }
    final digest = artifact.verifyDigest();
    token.throwIfCancelled();
    if (parsed.deviceId == localDeviceId) {
      // A snapshot uploaded by this device is never newer than the local
      // database; merging it back only creates false conflicts.
      return _PreparedSnapshot(parsed: null, sha256: digest);
    }
    return _PreparedSnapshot(parsed: parsed, sha256: digest);
  }

  Future<_PreparedDelta> _prepareRemoteDelta({
    required VaultSession session,
    required DriveBackupFile delta,
    required SyncManifest? manifest,
    required VaultOperationToken token,
  }) async {
    final artifact = await _manifestService.openRemoteArtifact(
      file: delta,
      kind: SnapshotDocumentKind.delta,
      manifest: manifest,
      token: token,
    );
    final file = artifact.opened.file;
    if (file.metadata.vaultId != session.metadata.vaultId) {
      await artifact.opened.cancel();
      throw const DriveException(
        'Um delta de sincronização pertence a outro cofre.',
      );
    }
    final ParsedSnapshotData parsed;
    if (file.kind == SnapshotDocumentKind.delta &&
        file.formatVersion == SnapshotFile.currentVersion) {
      parsed = await ParsedSnapshotData.fromPlaintextStream(
        artifact.opened.decryptStream(
          session.masterKey,
          expectedKind: SnapshotDocumentKind.delta,
        ),
      );
      if (parsed.legacyDocumentKind ||
          parsed.documentKind != SnapshotDocumentKind.delta) {
        throw const FormatException(
          'Um backup completo não pode ser aplicado como delta de sincronização.',
        );
      }
    } else {
      final SnapshotDocument document;
      if (file.kind == SnapshotDocumentKind.delta) {
        document = await artifact.opened.decrypt(
          session.masterKey,
          expectedKind: SnapshotDocumentKind.delta,
        );
        if (document.legacyDocumentKind ||
            document.documentKind != SnapshotDocumentKind.delta) {
          throw const FormatException(
            'Um backup completo não pode ser aplicado como delta de sincronização.',
          );
        }
      } else {
        // Legacy files written before documentKind existed all carried the
        // snapshot header. Accept them only when the payload itself predates
        // documentKind; a new full snapshot is rejected in the incremental path.
        document = await artifact.opened.decrypt(
          session.masterKey,
          expectedKind: SnapshotDocumentKind.snapshot,
        );
        if (!document.legacyDocumentKind ||
            document.documentKind != SnapshotDocumentKind.snapshot) {
          throw const FormatException(
            'Um backup completo não pode ser aplicado como delta de sincronização.',
          );
        }
      }
      parsed = ParsedSnapshotData.parse(document);
    }
    final digest = artifact.verifyDigest();
    token.throwIfCancelled();
    return _PreparedDelta(file: delta, parsed: parsed, sha256: digest);
  }

  Future<int> _applyPreparedDeltas({
    required String deviceId,
    required List<_PreparedDelta> preparedDeltas,
    required AppliedDeltaIndex applied,
    required SnapshotMergeResult mergeResult,
    required VaultOperationToken token,
    Set<String> latestWinsNoteSyncIds = const <String>{},
  }) async {
    var appliedDeltas = 0;
    for (final prepared in preparedDeltas) {
      token.throwIfCancelled();
      if (prepared.parsed.deviceId == deviceId) {
        await _db.recordAppliedDelta(
          fileId: prepared.file.id,
          fileName: prepared.file.name,
        );
        applied.record(prepared.file.id, prepared.file.name);
        continue;
      }
      mergeResult.add(
        await SnapshotMergeService(_db).mergeParsed(
          prepared.parsed,
          latestWinsNoteSyncIds: latestWinsNoteSyncIds,
        ),
      );
      // Recorded by file ID immediately after the merge commits; replay is
      // idempotent if the process dies between the two steps.
      await _db.recordAppliedDelta(
        fileId: prepared.file.id,
        fileName: prepared.file.name,
      );
      applied.record(prepared.file.id, prepared.file.name);
      appliedDeltas++;
    }
    return appliedDeltas;
  }

  Future<(SnapshotDocument?, DriveBackupFile?)> _uploadLocalDelta({
    required VaultSession session,
    required String deviceId,
    required DateTime now,
    required DateTime? lastSyncAt,
    required AppliedDeltaIndex applied,
    required VaultOperationToken token,
    required Map<String, SyncManifestArtifact> knownArtifacts,
    void Function(double fraction)? onProgress,
  }) async {
    onProgress?.call(0);
    // Include notes whose content diverged from the last synced baseline even
    // when their timestamp is older than `lastSyncAt` (clock skew or a sync
    // race), so an edit is never silently left out of the cloud.
    final baseline = NoteSyncBaselines(_db);
    final diverged = await baseline.locallyChangedNoteIds();
    final deltaDocument = await SnapshotDocument.captureDelta(
      _db,
      // Small overlap so edits made in the same millisecond as the previous
      // sync are not lost. Duplicates are idempotent.
      since: lastSyncAt?.subtract(const Duration(seconds: 2)),
      extraNoteIds: diverged,
      externalBlobs: true,
    );
    if (deltaDocument == null) {
      onProgress?.call(1);
      return (null, null);
    }
    onProgress?.call(0.05);
    token.throwIfCancelled();
    await _ensureDocumentBlobsUploaded(
      deltaDocument,
      session,
      token,
      onProgress: (fraction) =>
          onProgress?.call(0.05 + 0.45 * fraction.clamp(0.0, 1.0)),
    );
    onProgress?.call(0.50);
    token.throwIfCancelled();
    await _manifestService.assertRemoteVaultMatches(session);
    final uploaded = await _uploadSealedWithProgress(
      fileName: '${deviceId}_${now.millisecondsSinceEpoch}.fnec',
      document: deltaDocument,
      session: session,
      snapshot: false,
      onProgress: (fraction) =>
          onProgress?.call(0.50 + 0.48 * fraction.clamp(0.0, 1.0)),
    );
    onProgress?.call(0.98);
    token.throwIfCancelled();
    final uploadedDelta = uploaded.file;
    final deltaArtifact = SyncManifestArtifact(
      id: uploadedDelta.id,
      name: uploadedDelta.name,
      kind: SnapshotDocumentKind.delta,
      sha256: uploaded.sha256,
      sequence: 0,
    );
    knownArtifacts[SyncManifestService.artifactKey(
          SnapshotDocumentKind.delta,
          uploadedDelta.id,
        )] =
        deltaArtifact;
    await _rememberPendingArtifact(deltaArtifact);
    await baseline.rememberDocument(deltaDocument);
    await _db.recordAppliedDelta(
      fileId: uploadedDelta.id,
      fileName: uploadedDelta.name,
    );
    applied.record(uploadedDelta.id, uploadedDelta.name);
    onProgress?.call(1);
    return (deltaDocument, uploadedDelta);
  }

  /// Applies remote deltas oldest-first. Drive lists them newest-first, and
  /// replaying an older delta after a newer one used to roll back notes that
  /// were edited more than once before another device synced.
  static int _compareDeltas(DriveBackupFile a, DriveBackupFile b) {
    final aDate = a.createdAt;
    final bDate = b.createdAt;
    if (aDate != null && bDate != null) {
      final byDate = aDate.compareTo(bDate);
      if (byDate != 0) {
        return byDate;
      }
    } else if (aDate != null) {
      return -1;
    } else if (bDate != null) {
      return 1;
    }
    final byNameTimestamp = _deltaNameTimestamp(a.name)
        .compareTo(_deltaNameTimestamp(b.name));
    if (byNameTimestamp != 0) {
      return byNameTimestamp;
    }
    return a.name.compareTo(b.name);
  }

  static int _deltaNameTimestamp(String name) {
    final base = name.endsWith('.fnec')
        ? name.substring(0, name.length - '.fnec'.length)
        : name;
    final separator = base.lastIndexOf('_');
    if (separator < 0 || separator + 1 >= base.length) {
      return 0;
    }
    return int.tryParse(base.substring(separator + 1)) ?? 0;
  }

  Future<DriveBackupFile?> _uploadSnapshotIfDue({
    required VaultSession session,
    required DateTime now,
    required List<DriveBackupFile> backups,
    required VaultOperationToken token,
    required Map<String, SyncManifestArtifact> knownArtifacts,
    void Function(double fraction)? onProgress,
  }) async {
    onProgress?.call(0);
    // One shared snapshot per 24h across every device: check the newest
    // snapshot already on Drive instead of each device's own last upload, so
    // phone/Mac/Windows do not each upload (and make the others download) a
    // full snapshot every day.
    final newestSnapshotAt = backups.isNotEmpty
        ? backups.first.createdAt
        : null;
    if (newestSnapshotAt != null &&
        now.difference(newestSnapshotAt) <= const Duration(hours: 24)) {
      return null;
    }
    token.throwIfCancelled();
    final full = await SnapshotDocument.capture(_db, externalBlobs: true);
    onProgress?.call(0.05);
    token.throwIfCancelled();
    await _ensureDocumentBlobsUploaded(
      full,
      session,
      token,
      onProgress: (fraction) =>
          onProgress?.call(0.05 + 0.30 * fraction.clamp(0.0, 1.0)),
    );
    onProgress?.call(0.35);
    token.throwIfCancelled();
    await _manifestService.assertRemoteVaultMatches(session);
    await _drive.uploadVaultMetadata(session.metadata);
    onProgress?.call(0.40);
    token.throwIfCancelled();
    await _manifestService.assertRemoteVaultMatches(session);
    final uploaded = await _uploadSealedWithProgress(
      fileName: SnapshotFile.fileNameFor(now),
      document: full,
      session: session,
      snapshot: true,
      onProgress: (fraction) =>
          onProgress?.call(0.40 + 0.58 * fraction.clamp(0.0, 1.0)),
    );
    onProgress?.call(0.98);
    token.throwIfCancelled();
    final uploadedBackup = uploaded.file;
    final snapshotArtifact = SyncManifestArtifact(
      id: uploadedBackup.id,
      name: uploadedBackup.name,
      kind: SnapshotDocumentKind.snapshot,
      sha256: uploaded.sha256,
      sequence: 0,
      coversDeltaIds: full.coversDeltaIds,
    );
    knownArtifacts[SyncManifestService.artifactKey(
          SnapshotDocumentKind.snapshot,
          uploadedBackup.id,
        )] =
        snapshotArtifact;
    await _rememberPendingArtifact(snapshotArtifact);
    await NoteSyncBaselines(_db).rememberDocument(full);
    await _db.setSetting('lastOwnSnapshotId', uploadedBackup.id);
    final nowIso = now.toUtc().toIso8601String();
    await _db.setSetting('lastBackupAt', nowIso);
    await _db.setSetting('lastCloudSnapshotAt', nowIso);
    onProgress?.call(1);
    return uploadedBackup;
  }

  /// Deletes snapshots beyond the retention count, best effort per file:
  /// one failing delete must never abort the sync or the manifest publish
  /// that already happened before pruning. Retention counts only artifacts
  /// listed in the authenticated manifest: an unlisted file may be another
  /// device's in-flight upload, so it is never deleted here (only the
  /// owning device republishes it).
  Future<({List<DriveBackupFile> files, List<String> errors})> _pruneBackups({
    SyncManifest? manifest,
  }) async {
    final raw = await _db.getSetting('backupRetentionCount');
    final keep = int.tryParse(raw ?? '') ?? 20;
    final backups = await _drive.listSnapshots();
    if (keep <= 0) {
      return (files: backups, errors: const <String>[]);
    }
    final enforceListed = manifest != null && manifest.enforcesArtifacts;
    final listed = enforceListed
        ? backups
              .where(
                (file) =>
                    manifest.artifactFor(
                      file.id,
                      SnapshotDocumentKind.snapshot,
                    ) !=
                    null,
              )
              .toList()
        : backups;
    if (listed.length <= keep) {
      return (files: backups, errors: const <String>[]);
    }
    listed.sort(
      (a, b) => (b.createdAt ?? DateTime.fromMillisecondsSinceEpoch(0))
          .compareTo(a.createdAt ?? DateTime.fromMillisecondsSinceEpoch(0)),
    );
    final errors = <String>[];
    final survivors = <DriveBackupFile>[...listed.take(keep)];
    for (final file in listed.skip(keep)) {
      try {
        await _drive.deleteSnapshot(file.id);
      } catch (error) {
        errors.add('${file.name}: $error');
        survivors.add(file);
      }
    }
    try {
      return (files: await _drive.listSnapshots(), errors: errors);
    } catch (_) {
      final unlisted = backups.where((file) => !listed.contains(file));
      return (files: [...survivors, ...unlisted], errors: errors);
    }
  }

  /// Deletes deltas only when a manifest-listed snapshot proves coverage
  /// (the capturing device had applied the delta before the snapshot) and
  /// the delta is older than the configured retention. Time proximity to
  /// an unrelated snapshot is never proof of coverage.
  Future<({int pruned, List<String> errors})> _pruneDeltas({
    required SyncManifest? manifest,
  }) async {
    final raw = await _db.getSetting('deltaRetentionDays');
    final days = int.tryParse(raw ?? '') ?? 30;
    if (days <= 0 || manifest == null || !manifest.enforcesArtifacts) {
      return (pruned: 0, errors: const <String>[]);
    }
    final covered = <String>{
      for (final artifact in manifest.artifacts)
        if (artifact.kind == SnapshotDocumentKind.snapshot)
          ...artifact.coversDeltaIds,
    };
    if (covered.isEmpty) {
      return (pruned: 0, errors: const <String>[]);
    }
    final cutoff = DateTime.now().subtract(Duration(days: days));
    final deltas = await _drive.listDeltas();
    final errors = <String>[];
    final prunedIds = <String>[];
    for (final delta in deltas) {
      final created = delta.createdAt;
      if (created == null || !covered.contains(delta.id)) {
        continue;
      }
      if (!created.isBefore(cutoff)) {
        continue;
      }
      try {
        await _drive.deleteDelta(delta.id);
        prunedIds.add(delta.id);
      } catch (error) {
        errors.add('${delta.name}: $error');
      }
    }
    // Keep the applied-delta rows after pruning: they are tiny (IDs only)
    // and let snapshot coverage checks prove this device already applied the
    // deltas a newer snapshot covers even after the Drive file is deleted.
    return (pruned: prunedIds.length, errors: errors);
  }

  Future<AppliedDeltaIndex> _readAppliedDeltas() async {
    final index = AppliedDeltaIndex(ids: await _db.appliedDeltaIds());
    final raw = await _db.getSetting('appliedDeltaFiles');
    if (raw != null && raw.isNotEmpty) {
      try {
        final decoded = jsonDecode(raw);
        if (decoded is List) {
          index.legacyNames.addAll(decoded.whereType<String>());
        }
      } catch (_) {
        // Ignore corrupted legacy value; the table above stays authoritative.
      }
    }
    return index;
  }

  /// Resolves legacy applied-delta names against the current Drive listing
  /// and records them by file ID so name collisions can never skip a delta.
  Future<void> _importLegacyAppliedDeltas(
    AppliedDeltaIndex index,
    List<DriveBackupFile> deltas,
  ) async {
    if (index.legacyNames.isEmpty) {
      return;
    }
    final listedNames = <String>{};
    for (final delta in deltas) {
      listedNames.add(delta.name);
      if (index.legacyNames.contains(delta.name)) {
        await _db.recordAppliedDelta(fileId: delta.id, fileName: delta.name);
        index.record(delta.id, delta.name);
      }
    }
    // Names whose files no longer exist on Drive can never resolve to an
    // ID again; drop them instead of carrying them forever.
    index.legacyNames.removeWhere((name) => !listedNames.contains(name));
    await _persistLegacyAppliedNames(index);
  }

  Future<void> _persistLegacyAppliedNames(AppliedDeltaIndex index) async {
    await _db.setSetting(
      'appliedDeltaFiles',
      jsonEncode(index.legacyNames.toList()),
    );
  }

  Future<Map<String, SyncManifestArtifact>> _readPendingArtifacts() async {
    final raw = await _db.getSetting(_pendingManifestArtifactsKey);
    if (raw == null || raw.isEmpty) {
      return {};
    }
    try {
      final decoded = jsonDecode(raw);
      if (decoded is! List) {
        return {};
      }
      final result = <String, SyncManifestArtifact>{};
      for (final row in decoded) {
        if (row is! Map) {
          continue;
        }
        try {
          final artifact = SyncManifestArtifact.fromJson(
            row.cast<String, dynamic>(),
          );
          result[SyncManifestService.artifactKey(artifact.kind, artifact.id)] =
              artifact;
        } catch (_) {
          // Skip a corrupted entry; the next manifest write reconciles Drive.
        }
      }
      return result;
    } catch (_) {
      return {};
    }
  }

  Future<void> _rememberPendingArtifact(SyncManifestArtifact artifact) async {
    final pending = await _readPendingArtifacts();
    pending[SyncManifestService.artifactKey(artifact.kind, artifact.id)] =
        artifact;
    await _db.setSetting(
      _pendingManifestArtifactsKey,
      jsonEncode(pending.values.map((item) => item.toJson()).toList()),
    );
  }

  Future<Uint8List> buildBackupBytes(VaultSession session) async {
    await _ensureAllBlobsCachedForLocalExport();
    // Capturing assigns missing sync IDs/device ID bookkeeping; it must not
    // look like a user edit to auto-sync.
    final document = await _db.runInternalWrite(
      () => SnapshotDocument.capture(_db),
    );
    return _sealSnapshot(document, session);
  }

  /// Streams a sealed backup file with bounded memory for folder backups.
  Stream<List<int>> buildBackupStream(VaultSession session) async* {
    await _ensureAllBlobsCachedForLocalExport();
    final document = await _db.runInternalWrite(
      () => SnapshotDocument.capture(_db),
    );
    yield* SnapshotFile.sealStream(
      document: document,
      metadata: session.metadata,
      masterKey: session.masterKey,
    );
  }

  Future<void> markLocalBackup(int bytes) async {
    final now = DateTime.now();
    await _db.runInternalWrite(
      () => _db.setSetting('lastBackupAt', now.toUtc().toIso8601String()),
    );
    state = state.copyWith(
      lastBackupAt: now,
      message: AppStrings.tr(
        'Backup criptografado salvo ({size}).',
        args: {'size': formatBytes(bytes)},
      ),
    );
  }

  Future<Uint8List> _sealSnapshot(
    SnapshotDocument document,
    VaultSession session,
  ) {
    return SnapshotFile.seal(
      document: document,
      metadata: session.metadata,
      masterKey: session.masterKey,
    );
  }

  Future<bool> deleteBackup(String fileId) async {
    return _run(VaultOperationKind.backup, (token) async {
      await _drive.deleteSnapshot(fileId);
      token.throwIfCancelled();
      final backups = await _drive.listSnapshots();
      token.throwIfCancelled();
      state = state.copyWith(
        backups: backups,
        message: AppStrings.tr('Backup apagado do Drive.'),
      );
    });
  }

  Future<Uint8List> downloadBackup(String fileId) async {
    final builder = BytesBuilder(copy: false);
    await for (final chunk in _drive.downloadSnapshotStream(fileId)) {
      builder.add(chunk);
    }
    return builder.takeBytes();
  }

  Future<RestoreOutcome> restoreBytes({
    required Uint8List bytes,
    VaultSession? session,
    String? password,
    String? recoveryKey,
    bool allowPartial = false,
    bool syncWithCloud = false,
  }) {
    return _runRestore(
      (token) => _restoreBytesLocked(
        bytes: bytes,
        session: session,
        password: password,
        recoveryKey: recoveryKey,
        allowPartial: allowPartial,
        syncWithCloud: syncWithCloud,
        token: token,
      ),
    );
  }

  Future<RestoreOutcome> _restoreBytesLocked({
    required Uint8List bytes,
    required VaultSession? session,
    required String? password,
    required String? recoveryKey,
    required bool allowPartial,
    required bool syncWithCloud,
    required VaultOperationToken token,
  }) async {
    token.throwIfCancelled();
    final file = SnapshotFile.parse(bytes);
    if (file.kind != SnapshotDocumentKind.snapshot) {
      throw const FormatException(
        'Um delta de sincronização não pode ser restaurado como backup completo.',
      );
    }
    final masterKey = await _resolveRestoreMasterKey(
      metadata: file.metadata,
      session: session,
      password: password,
      recoveryKey: recoveryKey,
    );

    if (masterKey == null) {
      throw RestoreNeedsCredentials(file.metadata);
    }
    token.throwIfCancelled();

    final document = await file.decrypt(
      masterKey,
      expectedKind: SnapshotDocumentKind.snapshot,
    );
    token.throwIfCancelled();
    if (document.partial && !allowPartial) {
      throw SnapshotDocument.partialBackupError();
    }
    // Validate the complete document on a throwaway database before touching
    // the current one, adopting metadata, or publishing anything.
    await validateRestoreDocument(document, allowPartial: allowPartial);
    token.throwIfCancelled();

    final adopted =
        session == null || session.metadata.vaultId != file.metadata.vaultId;
    final installer = ref.read(vaultDatabaseInstallerProvider);
    if (_adoptedRestoreUsesSeparateInstaller(adopted, installer)) {
      // The open database belongs to the previous vault (with its own key on
      // the web). The restored vault must be installed into its own scoped
      // database; never write it through the current connection.
      await installer.installRestoredVault(
        document: document,
        metadata: file.metadata,
        masterKey: masterKey,
        syncWithCloud: adopted && syncWithCloud,
        allowPartial: allowPartial,
      );
      token.throwIfCancelled();
      await ref
          .read(vaultControllerProvider.notifier)
          .adoptVault(metadata: file.metadata, masterKey: masterKey);
      token.throwIfCancelled();
      state = state.copyWith(
        message: AppStrings.tr(
          'Backup restaurado: {notes} nota(s), {attachments} anexo(s).',
          args: {
            'notes': document.noteCount,
            'attachments': document.attachmentCount,
          },
        ),
      );
      await installer.reloadApp();
      return RestoreOutcome(
        document: document,
        metadata: file.metadata,
        adoptedVault: true,
        noteCount: document.noteCount,
        attachmentCount: document.attachmentCount,
      );
    }

    if (adopted) {
      // First-run restore on native runs with the bootstrap database already
      // suspended; reopen it before writing. (Web uses the separate installer
      // path above and never touches this database.)
      await _ensureRestoreDatabaseOpen(installer);
      // On native the single database is shared by all vaults. Replace its
      // contents first (atomic transaction) and only then swap vault
      // metadata/session; recovery points from the previous vault must never
      // survive under the new vault.
      final previousDocument = await SnapshotDocument.capture(_db);
      final previousPoints = await _db.allRecoveryPoints();
      token.throwIfCancelled();
      // The cancel check after restoreInto must stay inside the try: once
      // the new vault contents replaced the old ones, a cancellation (or an
      // adoptVault failure) has to roll back to previousDocument instead of
      // leaving the new contents under the old vault metadata. Mirrors the
      // streaming path below.
      var restored = false;
      try {
        await document.restoreInto(
          _db,
          clearRecoveryPoints: true,
          allowPartial: allowPartial,
        );
        restored = true;
        token.throwIfCancelled();
        await ref
            .read(vaultControllerProvider.notifier)
            .adoptVault(metadata: file.metadata, masterKey: masterKey);
      } catch (error) {
        if (restored) {
          try {
            await previousDocument.restoreInto(_db, clearRecoveryPoints: true);
            for (final point in previousPoints.reversed) {
              await _db.addRecoveryPoint(
                reason: point.reason,
                data: point.data,
                noteCount: point.noteCount,
                attachmentCount: point.attachmentCount,
                keep: 5,
              );
            }
          } catch (_) {
            // Preserve the original adoption error.
          }
        }
        rethrow;
      }
      token.throwIfCancelled();
    } else {
      await _ensureRestoreDatabaseOpen(installer);
      token.throwIfCancelled();
      await RecoveryPointService(_db).capture('Antes de restaurar backup');
      token.throwIfCancelled();
      await document.restoreInto(_db, allowPartial: allowPartial);
      token.throwIfCancelled();
    }
    return _finishRestore(
      masterKey: masterKey,
      metadata: file.metadata,
      adopted: adopted,
      document: document,
      noteCount: document.noteCount,
      attachmentCount: document.attachmentCount,
      syncWithCloud: adopted && syncWithCloud,
      token: token,
    );
  }

  /// Whether an adopted restore must go through the separate-database
  /// installer instead of the currently open database. Besides the
  /// installer's own requirement, a closed/suspended current database can
  /// never receive the restored document first: on the web its lazy opener
  /// waits for the vault key that only adoption supplies, so touching it
  /// before adopting would hang forever. Platforms whose installer cannot
  /// write a separate database (native) keep the current-database path.
  bool _adoptedRestoreUsesSeparateInstaller(
    bool adopted,
    VaultDatabaseInstaller installer,
  ) {
    return adopted &&
        (installer.requiresSeparateDatabase ||
            (_db.isClosed && installer.canInstallSeparateDatabase));
  }

  /// Reopens the native database when a first-run/adopted restore starts
  /// while the bootstrap database is suspended. Reopening falls back to the
  /// OS-stored database key (independent from the vault password) and swaps
  /// the provider to the fresh connection.
  Future<void> _ensureRestoreDatabaseOpen(
    VaultDatabaseInstaller installer,
  ) async {
    if (!ref.read(databaseProvider).isClosed) {
      return;
    }
    if (installer.canInstallSeparateDatabase) {
      return;
    }
    await DatabaseLifecycle.instance.resume();
    if (ref.read(databaseProvider).isClosed) {
      throw VaultUnlockException(
        AppStrings.tr(
          'Não foi possível abrir o banco local para restaurar o backup. Tente novamente.',
        ),
      );
    }
  }

  Future<Uint8List?> _resolveRestoreMasterKey({
    required VaultMetadata metadata,
    required VaultSession? session,
    required String? password,
    required String? recoveryKey,
  }) async {
    if (session != null && session.metadata.vaultId == metadata.vaultId) {
      return session.masterKey;
    }
    if (password != null && password.isNotEmpty) {
      return _crypto.unlockWithPassword(metadata, password);
    }
    if (recoveryKey != null && recoveryKey.isNotEmpty) {
      return _crypto.unlockWithRecoveryKey(metadata, recoveryKey);
    }
    return null;
  }

  /// Shared post-restore tail: rebuild search, reschedule reminders,
  /// republish the manifest, and report counts. Used by both the in-memory
  /// and the streaming restore paths.
  Future<RestoreOutcome> _finishRestore({
    required Uint8List masterKey,
    required VaultMetadata metadata,
    required bool adopted,
    required SnapshotDocument? document,
    required int noteCount,
    required int attachmentCount,
    required VaultOperationToken token,
    bool syncWithCloud = false,
    List<String> coveredDeltaIds = const [],
  }) async {
    try {
      await ref.read(searchIndexServiceProvider).rebuildAfterRestore();
    } catch (error) {
      // The restore itself succeeded; the search index is recreated on the
      // next initialization or manual reindex.
      NonFatalErrors.report(error, context: 'backup:rebuild-index');
    }
    token.throwIfCancelled();
    try {
      await ref.read(reminderServiceProvider).rescheduleAll();
    } catch (error) {
      // Reminders are restored; notification scheduling is best effort.
      NonFatalErrors.report(error, context: 'backup:reschedule-reminders');
    }
    token.throwIfCancelled();
    try {
      await ref.read(habitServiceProvider).rescheduleReminders();
    } catch (error) {
      // Habits are restored; notification scheduling is best effort.
      NonFatalErrors.report(error, context: 'backup:reschedule-habits');
    }
    token.throwIfCancelled();
    // The restored state is the new local truth: pre-restore cloud snapshots
    // and deltas must not be merged back on the next sync. A cloud bootstrap
    // restore instead replays unlisted deltas after marking the snapshot's
    // covered deltas as applied.
    final restoredAt = DateTime.now().toUtc();
    await markRestoredSyncState(
      _db,
      restoredAt: restoredAt,
      syncWithCloud: syncWithCloud,
      coveredDeltaIds: coveredDeltaIds.isNotEmpty
          ? coveredDeltaIds
          : document?.coversDeltaIds ?? const [],
    );
    if (syncWithCloud) {
      await NoteSyncBaselines(_db).recordCurrentState();
    }
    await _manifestService.publishAfterRestore(
      masterKey: masterKey,
      vaultId: metadata.vaultId,
      token: token,
    );

    state = state.copyWith(
      lastSyncAt: restoredAt,
      pendingChanges: syncWithCloud ? true : null,
      message: AppStrings.tr(
        'Backup restaurado: {notes} nota(s), {attachments} anexo(s).',
        args: {'notes': noteCount, 'attachments': attachmentCount},
      ),
    );
    return RestoreOutcome(
      document: document,
      metadata: metadata,
      adoptedVault: adopted,
      noteCount: noteCount,
      attachmentCount: attachmentCount,
    );
  }

  Future<RestoreOutcome> restoreRemote({
    required String fileId,
    VaultSession? session,
    String? password,
    String? recoveryKey,
    bool allowPartial = false,
    bool syncWithCloud = false,
  }) {
    return _runRestore((token) async {
      token.throwIfCancelled();
      // Stream the download through header parsing and chunked decryption
      // so a large vault is restored without ever holding the encrypted
      // file, the plaintext, and the decoded document in memory at once.
      final opened = await SnapshotFile.openStream(
        _drive.downloadSnapshotStream(fileId),
      );
      final file = opened.file;
      try {
        if (file.kind != SnapshotDocumentKind.snapshot) {
          throw const FormatException(
            'Um delta de sincronização não pode ser restaurado como backup completo.',
          );
        }
        if (file.partial && !allowPartial) {
          throw SnapshotDocument.partialBackupError();
        }
        final masterKey = await _resolveRestoreMasterKey(
          metadata: file.metadata,
          session: session,
          password: password,
          recoveryKey: recoveryKey,
        );
        if (masterKey == null) {
          throw RestoreNeedsCredentials(file.metadata);
        }
        token.throwIfCancelled();
        final adopted =
            session == null ||
            session.metadata.vaultId != file.metadata.vaultId;
        final installer = ref.read(vaultDatabaseInstallerProvider);
        final canStream =
            file.formatVersion == SnapshotFile.currentVersion &&
            !_adoptedRestoreUsesSeparateInstaller(adopted, installer);
        if (!canStream) {
          // Legacy v1 files and web adopted-vault installs keep the
          // in-memory path (the installer API takes a decoded document).
          await opened.cancel();
          final bytes = await downloadBackup(fileId);
          token.throwIfCancelled();
          return await _restoreBytesLocked(
            bytes: bytes,
            session: session,
            password: password,
            recoveryKey: recoveryKey,
            allowPartial: allowPartial,
            syncWithCloud: adopted && syncWithCloud,
            token: token,
          );
        }

        final plaintext = opened.decryptStream(
          masterKey,
          expectedKind: SnapshotDocumentKind.snapshot,
        );
        final ({int notes, int attachments, List<String> coversDeltaIds})
        counts;
        if (adopted) {
          await _ensureRestoreDatabaseOpen(installer);
          // Native adopted restore: snapshot the current contents first so
          // a failed vault adoption can roll back (same contract as the
          // in-memory path).
          final previousDocument = await SnapshotDocument.capture(_db);
          final previousPoints = await _db.allRecoveryPoints();
          token.throwIfCancelled();
          var restored = false;
          try {
            counts = await restoreSnapshotFromPlaintextStream(
              _db,
              plaintext,
              clearRecoveryPoints: true,
              allowPartial: allowPartial,
            );
            restored = true;
            token.throwIfCancelled();
            await ref
                .read(vaultControllerProvider.notifier)
                .adoptVault(metadata: file.metadata, masterKey: masterKey);
          } catch (error) {
            if (restored) {
              try {
                await previousDocument.restoreInto(
                  _db,
                  clearRecoveryPoints: true,
                );
                for (final point in previousPoints.reversed) {
                  await _db.addRecoveryPoint(
                    reason: point.reason,
                    data: point.data,
                    noteCount: point.noteCount,
                    attachmentCount: point.attachmentCount,
                    keep: 5,
                  );
                }
              } catch (_) {
                // Preserve the original adoption error.
              }
            }
            rethrow;
          }
        } else {
          await _ensureRestoreDatabaseOpen(installer);
          token.throwIfCancelled();
          await RecoveryPointService(_db).capture('Antes de restaurar backup');
          token.throwIfCancelled();
          counts = await restoreSnapshotFromPlaintextStream(
            _db,
            plaintext,
            allowPartial: allowPartial,
          );
        }
        token.throwIfCancelled();
        return await _finishRestore(
          masterKey: masterKey,
          metadata: file.metadata,
          adopted: adopted,
          document: null,
          noteCount: counts.notes,
          attachmentCount: counts.attachments,
          syncWithCloud: adopted && syncWithCloud,
          coveredDeltaIds: counts.coversDeltaIds,
          token: token,
        );
      } catch (_) {
        await opened.cancel();
        rethrow;
      }
    });
  }

  Future<RestoreOutcome> _runRestore(
    Future<RestoreOutcome> Function(VaultOperationToken token) action,
  ) {
    if (state.busy) {
      return Future<RestoreOutcome>.error(
        const VaultOperationBlocked(
          'Outra operação de backup está em andamento. Aguarde a conclusão.',
        ),
      );
    }
    state = state.copyWith(busy: true, clearError: true, clearMessage: true);
    final coordinator = ref.read(vaultOperationCoordinatorProvider);
    final operation = ref.read(operationInProgressProvider.notifier);
    return coordinator
        .runExclusive(
          kind: VaultOperationKind.restore,
          action: (token) async {
            operation.set(true);
            try {
              await _recordHealthStart(
                VaultOperationKind.restore,
                DateTime.now(),
              );
              final result = await _db.runInternalWrite(() => action(token));
              await _recordHealthSuccess(
                VaultOperationKind.restore,
                DateTime.now(),
              );
              return result;
            } on VaultOperationCancelled {
              await _recordHealthFailure(
                VaultOperationKind.restore,
                AppStrings.tr('Operação cancelada.'),
              );
              rethrow;
            } on RestoreNeedsCredentials {
              // Normal flow: UI prompts the user for the backup's password.
              rethrow;
            } catch (error) {
              final description = _describe(error);
              await _recordHealthFailure(
                VaultOperationKind.restore,
                description,
              );
              if (ref.mounted) {
                state = state.copyWith(busy: false, error: description);
              }
              rethrow;
            } finally {
              operation.set(false);
            }
          },
        )
        .whenComplete(() {
          if (ref.mounted) {
            state = state.copyWith(busy: false);
          }
        });
  }

  /// Downloads, decrypts and restores the newest snapshot into a disposable
  /// database without touching the real vault.
  Future<BackupRestoreTestResult> testLatestRestore(
    VaultSession session,
  ) async {
    if (state.busy) {
      return BackupRestoreTestResult(
        success: false,
        message: AppStrings.tr(
          'Outra operação de backup está em andamento. Aguarde a conclusão.',
        ),
      );
    }
    final coordinator = ref.read(vaultOperationCoordinatorProvider);
    if (coordinator.isDeleting) {
      return BackupRestoreTestResult(
        success: false,
        message: AppStrings.tr(
          'A exclusão de dados está em andamento. Aguarde a conclusão.',
        ),
      );
    }
    final stopwatch = Stopwatch()..start();
    try {
      return await coordinator.runExclusive(
        kind: VaultOperationKind.backup,
        action: (token) async {
          token.throwIfCancelled();
          final backups = await _drive.listSnapshots();
          token.throwIfCancelled();
          if (backups.isEmpty) {
            return BackupRestoreTestResult(
              success: false,
              message: AppStrings.tr(
                'Nenhum backup completo encontrado no Drive.',
              ),
            );
          }
          final latest = backups.first;
          final artifact = await _manifestService.openRemoteArtifact(
            file: latest,
            kind: SnapshotDocumentKind.snapshot,
            manifest: null,
            token: token,
          );
          token.throwIfCancelled();
          final file = artifact.opened.file;
          if (file.metadata.vaultId != session.metadata.vaultId) {
            await artifact.opened.cancel();
            return BackupRestoreTestResult(
              success: false,
              message: AppStrings.tr(
                'O backup mais recente no Drive pertence a outro cofre.',
              ),
            );
          }
          if (file.kind != SnapshotDocumentKind.snapshot) {
            await artifact.opened.cancel();
            return BackupRestoreTestResult(
              success: false,
              message: AppStrings.tr(
                'Um delta de sincronização não pode ser restaurado como backup completo.',
              ),
            );
          }
          final document = await artifact.opened.decrypt(
            session.masterKey,
            expectedKind: SnapshotDocumentKind.snapshot,
          );
          artifact.verifyDigest();
          token.throwIfCancelled();
          // A test restore only proves readability on a throwaway database;
          // partial exports are valid files even though a real restore of
          // them requires explicit confirmation.
          await validateRestoreDocument(document, allowPartial: true);
          stopwatch.stop();
          final duration = stopwatch.elapsed;
          final durationText = duration.inMilliseconds < 1000
              ? '${duration.inMilliseconds} ms'
              : '${(duration.inMilliseconds / 1000).toStringAsFixed(1)} s';
          return BackupRestoreTestResult(
            success: true,
            noteCount: document.noteCount,
            attachmentCount: document.attachmentCount,
            duration: duration,
            message: AppStrings.tr(
              'Restauração de teste concluída: {notes} nota(s), {attachments} anexo(s) em {duration}.',
              args: {
                'notes': document.noteCount,
                'attachments': document.attachmentCount,
                'duration': durationText,
              },
            ),
          );
        },
      );
    } catch (error) {
      return BackupRestoreTestResult(
        success: false,
        message: AppStrings.tr(
          'Restauração de teste falhou: {error}',
          args: {'error': _describe(error)},
        ),
      );
    }
  }

  void clearMessages() {
    state = state.copyWith(clearError: true, clearMessage: true);
  }

  Future<SyncManifestArtifact?> _claimOwnUnlistedArtifact({
    required VaultSession session,
    required String deviceId,
    required DriveBackupFile file,
    required SnapshotDocumentKind kind,
    required VaultOperationToken token,
    required String? lastOwnSnapshotId,
    required DateTime? lastCloudSnapshotAt,
    required AppliedDeltaIndex appliedDeltas,
  }) async {
    token.throwIfCancelled();
    try {
      if (kind == SnapshotDocumentKind.delta) {
        if (!file.name.startsWith('${deviceId}_') ||
            !appliedDeltas.isApplied(file)) {
          return null;
        }
        final prepared = await _prepareRemoteDelta(
          session: session,
          delta: file,
          manifest: null,
          token: token,
        );
        token.throwIfCancelled();
        if (prepared.parsed.deviceId != deviceId) {
          return null;
        }
        final nameTimestamp = _deltaNameTimestamp(file.name);
        if (nameTimestamp <= 0) {
          return null;
        }
        final oldestAllowed =
            nameTimestamp - const Duration(minutes: 5).inMilliseconds;
        if (prepared.parsed.createdAt.millisecondsSinceEpoch < oldestAllowed) {
          return null;
        }
        return SyncManifestArtifact(
          id: file.id,
          name: file.name,
          kind: kind,
          sha256: prepared.sha256,
          sequence: 0,
        );
      }
      if (lastOwnSnapshotId == null || file.id != lastOwnSnapshotId) {
        return null;
      }
      final artifact = await _manifestService.openRemoteArtifact(
        file: file,
        kind: SnapshotDocumentKind.snapshot,
        manifest: null,
        token: token,
      );
      final remoteFile = artifact.opened.file;
      if (remoteFile.kind != SnapshotDocumentKind.snapshot ||
          remoteFile.metadata.vaultId != session.metadata.vaultId) {
        await artifact.opened.cancel();
        return null;
      }
      final SnapshotDocument document;
      try {
        document = await artifact.opened.decrypt(
          session.masterKey,
          expectedKind: SnapshotDocumentKind.snapshot,
        );
      } catch (_) {
        await artifact.opened.cancel();
        rethrow;
      }
      final digest = artifact.verifyDigest();
      token.throwIfCancelled();
      if (document.deviceId != deviceId) {
        return null;
      }
      if (lastCloudSnapshotAt != null &&
          document.createdAt.isBefore(
            lastCloudSnapshotAt.subtract(const Duration(minutes: 5)),
          )) {
        return null;
      }
      return SyncManifestArtifact(
        id: file.id,
        name: file.name,
        kind: kind,
        sha256: digest,
        sequence: 0,
        coversDeltaIds: document.coversDeltaIds,
      );
    } on VaultOperationCancelled {
      rethrow;
    } catch (_) {
      return null;
    }
  }

  Future<Uint8List?> _loadRemoteBlob(String sha256Hex) async {
    try {
      final session = ref.read(vaultControllerProvider).session;
      if (session == null || !_drive.isConfigured) {
        return null;
      }
      if (!await _drive.hasSavedSession()) {
        return null;
      }
      final blob = await _drive.findBlob(sha256Hex);
      if (blob == null) {
        return null;
      }
      return await SyncBlobFile.decryptToBytes(
        _drive.downloadBlobStream(blob.id, expectedSize: blob.size),
        masterKey: session.masterKey,
        vaultId: session.metadata.vaultId,
        sha256Hex: sha256Hex,
      );
    } catch (error, stackTrace) {
      NonFatalErrors.report(
        error,
        context: 'backup:blob-download',
        stackTrace: stackTrace,
      );
      return null;
    }
  }

  /// Uploads only the blobs referenced by [document] that are not already
  /// known to exist encrypted on Drive. Existing content-addressed blobs are
  /// reused by SHA-256, so editing a note never re-uploads unchanged
  /// attachments/images.
  Future<void> _ensureDocumentBlobsUploaded(
    SnapshotDocument document,
    VaultSession session,
    VaultOperationToken token, {
    void Function(double fraction)? onProgress,
  }) async {
    final sizes = _documentBlobPlaintextSizes(document);
    final hashes = document.referencedBlobHashes().toList()..sort();
    final pending = <({String sha, int expectedSize})>[];
    for (final sha in hashes) {
      token.throwIfCancelled();
      if (await _db.isBlobSynced(sha)) {
        continue;
      }
      pending.add((sha: sha, expectedSize: sizes[sha] ?? 0));
    }
    if (pending.isEmpty) {
      onProgress?.call(1);
      return;
    }
    var totalBytes = 0;
    for (final item in pending) {
      totalBytes += SyncBlobFile.sealedLength(item.expectedSize);
    }
    var completedBytes = 0;
    double fractionFor(int extra) {
      return totalBytes <= 0 ? 1 : (completedBytes + extra) / totalBytes;
    }

    onProgress?.call(0);
    for (final item in pending) {
      token.throwIfCancelled();
      final sha = item.sha;
      final expectedWeight = SyncBlobFile.sealedLength(item.expectedSize);
      final bytes = await _db.localBlobBytes(sha);
      if (bytes == null) {
        // Another device owns/has the bytes; the blob is expected on Drive.
        completedBytes += expectedWeight;
        onProgress?.call(fractionFor(0).clamp(0.0, 1.0));
        continue;
      }
      final weight = SyncBlobFile.sealedLength(bytes.length);
      if (weight != expectedWeight) {
        totalBytes += weight - expectedWeight;
        if (totalBytes < 1) {
          totalBytes = weight;
        }
      }
      token.throwIfCancelled();
      final existing = await _drive.findBlob(sha);
      if (existing == null) {
        await _drive.uploadBlobStream(
          sha256Hex: sha,
          bytes: () => _progressStream(
            SyncBlobFile.sealStream(
              input: Stream<List<int>>.value(bytes),
              masterKey: session.masterKey,
              vaultId: session.metadata.vaultId,
              sha256Hex: sha,
            ),
            totalBytes: weight,
            onProgress: (sent) {
              onProgress?.call(fractionFor(sent).clamp(0.0, 1.0));
            },
          ),
        );
      }
      completedBytes += weight;
      onProgress?.call(fractionFor(0).clamp(0.0, 1.0));
      await _db.recordSyncedBlob(sha, bytes.length);
    }
    onProgress?.call(1);
  }

  /// Best-effort plaintext size of each blob referenced by [document] so the
  /// uploader can spread the progress bar across the pending blobs.
  Map<String, int> _documentBlobPlaintextSizes(SnapshotDocument document) {
    final sizes = <String, int>{};
    for (final row in document.attachments) {
      final sha = row['sha256'];
      final size = row['size'];
      if (sha is String && sha.isNotEmpty && size is int && size >= 0) {
        sizes.putIfAbsent(sha, () => size);
      }
    }
    for (final row in document.media) {
      final sha = row['sha256'];
      final size = row['size'];
      final mime = row['mimeType'];
      if (sha is String &&
          sha.isNotEmpty &&
          size is int &&
          size >= 0 &&
          mime is String) {
        // Media blobs store the canonical data URI, not the raw image bytes.
        final base64Length = 4 * ((size + 2) ~/ 3);
        sizes.putIfAbsent(
          sha,
          () => 'data:$mime;base64,'.length + base64Length,
        );
      }
    }
    for (final row in document.noteVersions) {
      final sha = row['contentSha256'];
      final size = row['contentSize'];
      if (sha is String && sha.isNotEmpty && size is int && size >= 0) {
        sizes.putIfAbsent(sha, () => size);
      }
    }
    return sizes;
  }

  Stream<List<int>> _progressStream(
    Stream<List<int>> source, {
    required int totalBytes,
    required void Function(int sentBytes) onProgress,
  }) async* {
    var sent = 0;
    await for (final chunk in source) {
      sent += chunk.length;
      onProgress(sent > totalBytes ? totalBytes : sent);
      yield chunk;
    }
  }

  /// Seals and uploads [document], reporting the JSON bytes consumed by the
  /// streaming encoder/uploader as a 0..1 fraction.
  Future<DriveUploadResult> _uploadSealedWithProgress({
    required String fileName,
    required SnapshotDocument document,
    required VaultSession session,
    required bool snapshot,
    required void Function(double fraction) onProgress,
  }) async {
    final totalJsonBytes = await SnapshotFile.plaintextJsonByteLength(document);
    onProgress(0);
    Stream<List<int>> bytes() => SnapshotFile.sealStream(
      document: document,
      metadata: session.metadata,
      masterKey: session.masterKey,
      totalJsonBytes: totalJsonBytes,
      onJsonProgress: (processed, total) {
        if (total <= 0) {
          return;
        }
        // Leave the last few percent for the HTTP response/final frame.
        final fraction = (processed / total).clamp(0.0, 0.97);
        onProgress(fraction);
      },
    );
    final result = snapshot
        ? await _drive.uploadSnapshotStream(fileName: fileName, bytes: bytes)
        : await _drive.uploadDeltaStream(fileName: fileName, bytes: bytes);
    onProgress(1);
    return result;
  }

  Future<void> _ensureAllBlobsCachedForLocalExport() async {
    final failures = await _db.ensureAllBlobsCached();
    if (failures > 0) {
      throw StateError(
        AppStrings.tr(
          'Alguns anexos só estão no Google Drive. Conecte a conta e aguarde o download antes de exportar um backup local.',
        ),
      );
    }
  }

  Future<int> _localManifestSequence() async {
    return int.tryParse(await _db.getSetting('syncManifestSequence') ?? '') ??
        0;
  }

  Future<bool> _run(
    VaultOperationKind kind,
    Future<void> Function(VaultOperationToken token) action,
  ) async {
    if (state.busy) {
      return false;
    }
    final coordinator = ref.read(vaultOperationCoordinatorProvider);
    if (coordinator.isDeleting) {
      state = state.copyWith(
        error: _describe(const VaultOperationBlocked()),
        clearMessage: true,
      );
      return false;
    }
    state = state.copyWith(
      busy: true,
      clearError: true,
      clearMessage: true,
      clearProgress: true,
    );
    final operation = ref.read(operationInProgressProvider.notifier);
    operation.set(true);
    try {
      await _recordHealthStart(kind, DateTime.now());
      await coordinator.runExclusive(
        kind: kind,
        action: (token) => _db.runInternalWrite(() => action(token)),
      );
      await _recordHealthSuccess(kind, DateTime.now());
      return true;
    } on VaultOperationCancelled {
      await _recordHealthFailure(kind, AppStrings.tr('Operação cancelada.'));
      return false;
    } on VaultOperationBlocked catch (error) {
      final description = _describe(error);
      await _recordHealthFailure(kind, description);
      if (ref.mounted) {
        state = state.copyWith(error: description, clearMessage: true);
      }
      return false;
    } catch (error) {
      final lostAuthorization =
          error is GoogleAuthException && ref.mounted && state.connected;
      final description = _describe(error);
      await _recordHealthFailure(kind, description);
      if (ref.mounted) {
        state = state.copyWith(
          error: description,
          connected: lostAuthorization ? false : null,
          clearAccount: lostAuthorization,
        );
      }
      return false;
    } finally {
      operation.set(false);
      if (ref.mounted) {
        state = state.copyWith(busy: false, clearProgress: true);
      }
    }
  }

  /// Maps a 0..1 fraction inside a phase range into the overall progress.
  void _reportRangeProgress(double start, double end, double fraction) {
    final clamped = fraction.clamp(0.0, 1.0).toDouble();
    _reportProgress(start + (end - start) * clamped);
  }

  /// Updates the sync/backup progress indicator, ignoring duplicate or
  /// regressive values so the percentage never moves backwards. Very small
  /// increments are coalesced to avoid rebuilding the UI for every upload
  /// chunk.
  void _reportProgress(double progress) {
    if (!ref.mounted) {
      return;
    }
    final clamped = progress.clamp(0.0, 1.0).toDouble();
    final current = state.progress;
    if (current != null &&
        (clamped <= current || (clamped < 1 && clamped - current < 0.001))) {
      return;
    }
    state = state.copyWith(progress: clamped);
  }

  String _describe(Object error) {
    return switch (error) {
      GoogleAuthException(:final message) => AppStrings.tr(message),
      DriveException(:final message) => AppStrings.tr(message),
      VaultUnlockException(:final message) => AppStrings.tr(message),
      RestoreNeedsCredentials(:final message) => AppStrings.tr(message),
      SnapshotMergeException(:final message) => AppStrings.tr(message),
      SyncIntegrityException(:final message) => AppStrings.tr(message),
      VaultOperationBlocked(:final message) => AppStrings.tr(message),
      FormatException(:final message) => AppStrings.tr(message),
      _ => AppStrings.tr(
        'Não foi possível concluir a operação: {error}',
        args: {'error': error},
      ),
    };
  }
}

final backupControllerProvider =
    NotifierProvider<BackupController, BackupState>(BackupController.new);

class _PreparedSnapshot {
  const _PreparedSnapshot({required this.parsed, required this.sha256});

  final ParsedSnapshotData? parsed;
  final String sha256;
}

class _PreparedDelta {
  const _PreparedDelta({
    required this.file,
    required this.parsed,
    required this.sha256,
  });

  final DriveBackupFile file;
  final ParsedSnapshotData parsed;
  final String sha256;
}

final unresolvedConflictCountProvider = StreamProvider<int>((ref) {
  return ref.watch(databaseProvider).watchUnresolvedConflictCount();
});
