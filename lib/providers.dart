import 'dart:convert';
import 'dart:typed_data';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import 'core/formatting.dart';
import 'l10n/app_strings.dart';
import 'data/app_database.dart';
import 'security/vault_controller.dart';
import 'security/vault_crypto.dart';
import 'security/vault_models.dart';
import 'services/backup/google_auth.dart';
import 'services/backup/google_auth_sign_in.dart';
import 'services/backup/google_drive_service.dart';
import 'services/backup/recovery_point_service.dart';
import 'services/backup/snapshot_document.dart';
import 'services/backup/snapshot_file.dart';
import 'services/sync/snapshot_merge_service.dart';
import 'services/sync/sync_integrity_policy.dart';
import 'services/sync/sync_manifest.dart';

// -----------------------------------------------------------------------------
// Local database
// -----------------------------------------------------------------------------

final databaseProvider = Provider<AppDatabase>((ref) {
  final database = AppDatabase.defaults();
  ref.onDispose(() {
    database.close();
  });
  return database;
});

/// Confirms that the local database really opened.
///
/// On the web the database only opens after the vault is unlocked, so the UI
/// waits for this provider before showing the notes.
final databaseReadyProvider = FutureProvider<void>((ref) async {
  final database = ref.watch(databaseProvider);
  await database.customSelect('SELECT 1').get();
});

/// Local recovery points (internal snapshots before sync/restore).
final recoveryPointsProvider = StreamProvider<List<RecoveryPoint>>((ref) {
  return ref.watch(databaseProvider).watchRecoveryPoints();
});

// -----------------------------------------------------------------------------
// Theme
// -----------------------------------------------------------------------------

class ThemeModeController extends Notifier<ThemeMode> {
  bool _loaded = false;

  @override
  ThemeMode build() {
    Future<void>.microtask(_load);
    return ThemeMode.system;
  }

  Future<void> _load() async {
    final raw = await ref.read(databaseProvider).getSetting('themeMode');
    if (_loaded) {
      return;
    }
    state = switch (raw) {
      'light' => ThemeMode.light,
      'dark' => ThemeMode.dark,
      _ => ThemeMode.system,
    };
    _loaded = true;
  }

  Future<void> setMode(ThemeMode mode) async {
    _loaded = true;
    state = mode;
    await ref.read(databaseProvider).setSetting('themeMode', mode.name);
  }
}

final themeModeProvider = NotifierProvider<ThemeModeController, ThemeMode>(
  ThemeModeController.new,
);

// -----------------------------------------------------------------------------
// Language
// -----------------------------------------------------------------------------

enum AppLocaleMode { system, en, pt }

class LocaleModeController extends AsyncNotifier<AppLocaleMode> {
  @override
  Future<AppLocaleMode> build() async {
    final raw = await ref.read(databaseProvider).getSetting('localeMode');
    return switch (raw) {
      'en' => AppLocaleMode.en,
      'pt' => AppLocaleMode.pt,
      _ => AppLocaleMode.system,
    };
  }

  Future<void> setMode(AppLocaleMode mode) async {
    state = AsyncData(mode);
    await ref.read(databaseProvider).setSetting('localeMode', mode.name);
  }
}

final localeModeProvider =
    AsyncNotifierProvider<LocaleModeController, AppLocaleMode>(
      LocaleModeController.new,
    );

// -----------------------------------------------------------------------------
// Auto-lock
// -----------------------------------------------------------------------------

class AutoLockSettings {
  const AutoLockSettings({this.minutes = 10, this.lockOnBackground = true});

  final int minutes;
  final bool lockOnBackground;

  AutoLockSettings copyWith({int? minutes, bool? lockOnBackground}) {
    return AutoLockSettings(
      minutes: minutes ?? this.minutes,
      lockOnBackground: lockOnBackground ?? this.lockOnBackground,
    );
  }
}

class AutoLockSettingsController extends AsyncNotifier<AutoLockSettings> {
  static const int defaultMinutes = 10;

  @override
  Future<AutoLockSettings> build() async {
    final database = ref.watch(databaseProvider);
    final minutes =
        int.tryParse(await database.getSetting('autoLockMinutes') ?? '') ??
        defaultMinutes;
    final lockOnBackground =
        (await database.getSetting('autoLockOnBackground') ?? 'true') !=
        'false';
    return AutoLockSettings(
      minutes: minutes.clamp(0, 240).toInt(),
      lockOnBackground: lockOnBackground,
    );
  }

  Future<void> setMinutes(int minutes) async {
    final current = state.value ?? const AutoLockSettings();
    final normalized = minutes.clamp(0, 240).toInt();
    state = AsyncData(current.copyWith(minutes: normalized));
    await ref
        .read(databaseProvider)
        .setSetting('autoLockMinutes', '$normalized');
  }

  Future<void> setLockOnBackground(bool value) async {
    final current = state.value ?? const AutoLockSettings();
    state = AsyncData(current.copyWith(lockOnBackground: value));
    await ref
        .read(databaseProvider)
        .setSetting('autoLockOnBackground', value ? 'true' : 'false');
  }
}

final autoLockSettingsProvider =
    AsyncNotifierProvider<AutoLockSettingsController, AutoLockSettings>(
      AutoLockSettingsController.new,
    );

class SyncSettings {
  const SyncSettings({
    this.autoSyncOnOpen = true,
    this.autoSyncOnChange = true,
    this.autoSyncIntervalMinutes = 5,
    this.backupRetention = 20,
    this.deltaRetentionDays = 30,
    this.syncIntegrityCheck = true,
  });

  final bool autoSyncOnOpen;
  final bool autoSyncOnChange;
  final int autoSyncIntervalMinutes;
  final int backupRetention;
  final int deltaRetentionDays;
  final bool syncIntegrityCheck;

  SyncSettings copyWith({
    bool? autoSyncOnOpen,
    bool? autoSyncOnChange,
    int? autoSyncIntervalMinutes,
    int? backupRetention,
    int? deltaRetentionDays,
    bool? syncIntegrityCheck,
  }) {
    return SyncSettings(
      autoSyncOnOpen: autoSyncOnOpen ?? this.autoSyncOnOpen,
      autoSyncOnChange: autoSyncOnChange ?? this.autoSyncOnChange,
      autoSyncIntervalMinutes:
          autoSyncIntervalMinutes ?? this.autoSyncIntervalMinutes,
      backupRetention: backupRetention ?? this.backupRetention,
      deltaRetentionDays: deltaRetentionDays ?? this.deltaRetentionDays,
      syncIntegrityCheck: syncIntegrityCheck ?? this.syncIntegrityCheck,
    );
  }
}

class SyncSettingsController extends AsyncNotifier<SyncSettings> {
  @override
  Future<SyncSettings> build() async {
    final database = ref.watch(databaseProvider);
    final auto =
        (await database.getSetting('autoSyncOnOpen') ?? 'true') != 'false';
    final autoOnChange =
        (await database.getSetting('autoSyncOnChange') ?? 'true') != 'false';
    final interval =
        int.tryParse(
          await database.getSetting('autoSyncIntervalMinutes') ?? '',
        ) ??
        5;
    final retention =
        int.tryParse(await database.getSetting('backupRetentionCount') ?? '') ??
        20;
    final deltaRetention =
        int.tryParse(await database.getSetting('deltaRetentionDays') ?? '') ??
        30;
    final integrity =
        (await database.getSetting('syncIntegrityCheck') ?? 'true') != 'false';
    return SyncSettings(
      autoSyncOnOpen: auto,
      autoSyncOnChange: autoOnChange,
      autoSyncIntervalMinutes: interval.clamp(0, 120).toInt(),
      backupRetention: retention.clamp(0, 500).toInt(),
      deltaRetentionDays: deltaRetention.clamp(0, 3650).toInt(),
      syncIntegrityCheck: integrity,
    );
  }

  Future<void> setAutoSyncOnOpen(bool value) async {
    final current = state.value ?? const SyncSettings();
    state = AsyncData(current.copyWith(autoSyncOnOpen: value));
    await ref
        .read(databaseProvider)
        .setSetting('autoSyncOnOpen', value ? 'true' : 'false');
  }

  Future<void> setAutoSyncOnChange(bool value) async {
    final current = state.value ?? const SyncSettings();
    state = AsyncData(current.copyWith(autoSyncOnChange: value));
    await ref
        .read(databaseProvider)
        .setSetting('autoSyncOnChange', value ? 'true' : 'false');
  }

  Future<void> setAutoSyncInterval(int minutes) async {
    final current = state.value ?? const SyncSettings();
    final normalized = minutes.clamp(0, 120).toInt();
    state = AsyncData(current.copyWith(autoSyncIntervalMinutes: normalized));
    await ref
        .read(databaseProvider)
        .setSetting('autoSyncIntervalMinutes', '$normalized');
  }

  Future<void> setSyncIntegrityCheck(bool value) async {
    final current = state.value ?? const SyncSettings();
    state = AsyncData(current.copyWith(syncIntegrityCheck: value));
    await ref
        .read(databaseProvider)
        .setSetting('syncIntegrityCheck', value ? 'true' : 'false');
  }

  Future<void> setDeltaRetention(int days) async {
    final current = state.value ?? const SyncSettings();
    final normalized = days.clamp(0, 3650).toInt();
    state = AsyncData(current.copyWith(deltaRetentionDays: normalized));
    await ref
        .read(databaseProvider)
        .setSetting('deltaRetentionDays', '$normalized');
  }

  Future<void> setBackupRetention(int value) async {
    final current = state.value ?? const SyncSettings();
    final normalized = value.clamp(0, 500).toInt();
    state = AsyncData(current.copyWith(backupRetention: normalized));
    await ref
        .read(databaseProvider)
        .setSetting('backupRetentionCount', '$normalized');
  }
}

final syncSettingsProvider =
    AsyncNotifierProvider<SyncSettingsController, SyncSettings>(
      SyncSettingsController.new,
    );

class OperationFlagController extends Notifier<bool> {
  @override
  bool build() => false;

  void set(bool value) => state = value;
}

/// Indicates that a long operation (OAuth, backup, sync) is in progress so the
/// lock on leaving the app does not interrupt the flow.
final operationInProgressProvider =
    NotifierProvider<OperationFlagController, bool>(
      OperationFlagController.new,
    );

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
    bool clearMessage = false,
    bool clearError = false,
    bool clearAccount = false,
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
  });

  final SnapshotDocument document;
  final VaultMetadata metadata;
  final bool adoptedVault;
}

class BackupController extends Notifier<BackupState> {
  final VaultCrypto _crypto = VaultCrypto();

  GoogleDriveService get _drive => ref.read(googleDriveServiceProvider);
  AppDatabase get _db => ref.read(databaseProvider);

  @override
  BackupState build() {
    Future<void>.microtask(_restoreSession);
    return BackupState(configured: _drive.isConfigured);
  }

  Future<void> _restoreSession() async {
    final last = await _db.getSetting('lastBackupAt');
    final lastSync = await _db.getSetting('lastSyncAt');
    state = state.copyWith(
      lastBackupAt: last == null ? null : DateTime.tryParse(last),
      lastSyncAt: lastSync == null ? null : DateTime.tryParse(lastSync),
      configured: _drive.isConfigured,
    );
    if (!_drive.isConfigured) {
      return;
    }
    final saved = await _drive.hasSavedSession();
    state = state.copyWith(
      connected: saved,
      accountEmail: saved ? _drive.accountEmail : null,
      clearAccount: !saved,
    );
    if (saved) {
      await refresh(silent: true);
    }
  }

  void markPendingChanges() {
    if (!state.pendingChanges) {
      state = state.copyWith(pendingChanges: true);
    }
  }

  Future<bool> connect() async {
    return _run(() async {
      await _drive.connect();
      final saved = await _drive.hasSavedSession();
      final backups = saved
          ? await _drive.listSnapshots()
          : const <DriveBackupFile>[];
      state = state.copyWith(
        connected: saved,
        accountEmail: _drive.accountEmail,
        backups: backups,
        message: AppStrings.tr('Conta Google conectada.'),
      );
    });
  }

  Future<void> disconnect() async {
    await _drive.disconnect();
    state = state.copyWith(
      connected: false,
      accountEmail: null,
      backups: const [],
      clearAccount: true,
      message: AppStrings.tr('Conta desconectada.'),
    );
  }

  Future<void> refresh({bool silent = false}) async {
    if (!_drive.isConfigured) {
      return;
    }
    await _run(() async {
      final backups = await _drive.listSnapshots();
      state = state.copyWith(backups: backups, connected: true);
      if (!silent) {
        state = state.copyWith(
          message: AppStrings.tr('Lista de backups atualizada.'),
        );
      }
    });
  }

  Future<bool> createBackup(VaultSession session) async {
    return _run(() async {
      final document = await SnapshotDocument.capture(_db);
      final bytes = await _sealSnapshot(document, session);
      await _drive.uploadVaultMetadata(session.metadata);
      final file = await _drive.uploadSnapshot(
        fileName: SnapshotFile.fileNameFor(DateTime.now()),
        bytes: bytes,
      );
      final now = DateTime.now();
      await _db.setSetting('lastBackupAt', now.toUtc().toIso8601String());
      final backups = await _pruneBackups();
      final deviceId = await _db.getOrCreateDeviceId();
      SyncManifest? remoteManifest;
      try {
        remoteManifest = await _readSyncManifest(session);
      } catch (_) {
        // A backup can repair a missing or corrupt manifest.
      }
      await _writeSyncManifest(
        session: session,
        deviceId: deviceId,
        remoteSequence: remoteManifest?.sequence ?? 0,
        localSequence: await _localManifestSequence(),
        now: now,
      );
      state = state.copyWith(
        backups: backups,
        connected: true,
        accountEmail: _drive.accountEmail,
        lastBackupAt: now,
        message: AppStrings.tr(
          'Backup enviado: {notes} nota(s), {size}.',
          args: {'notes': document.noteCount, 'size': formatBytes(file.size)},
        ),
      );
    });
  }

  Future<bool> syncNow(VaultSession session) async {
    return _run(() async {
      final now = DateTime.now();
      final deviceId = await _db.getOrCreateDeviceId();
      final lastSyncAt = DateTime.tryParse(
        await _db.getSetting('lastSyncAt') ?? '',
      );
      final applied = await _readAppliedDeltas();
      final backups = await _drive.listSnapshots();
      final deltas = await _drive.listDeltas();
      final remoteManifest = await _readSyncManifest(session);
      final remoteSequence = remoteManifest?.sequence ?? 0;
      final localSequence = await _localManifestSequence();
      final integrityEnabled =
          (await _db.getSetting('syncIntegrityCheck') ?? 'true') != 'false';
      if (integrityEnabled) {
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
      final pendingDeltas = deltas
          .where(
            (delta) =>
                !applied.contains(delta.name) &&
                !delta.name.startsWith('${deviceId}_'),
          )
          .toList();
      final mergeResult = SnapshotMergeResult();
      final latestSnapshot = backups.isNotEmpty ? backups.first : null;
      final snapshotIsNewer =
          latestSnapshot?.createdAt != null &&
          (lastSyncAt == null ||
              latestSnapshot!.createdAt!.isAfter(lastSyncAt));

      // Before replacing any local data, store an encrypted recovery point
      // inside the database itself.
      if ((latestSnapshot != null && (lastSyncAt == null || snapshotIsNewer)) ||
          pendingDeltas.isNotEmpty) {
        await RecoveryPointService(_db).capture('Antes de sincronizar');
      }

      // New device or a snapshot newer than the last sync: start from the
      // latest full snapshot before applying deltas.
      if (latestSnapshot != null && (lastSyncAt == null || snapshotIsNewer)) {
        final latest = latestSnapshot;
        final remoteBytes = await _drive.downloadSnapshot(
          latest.id,
          expectedSize: latest.size,
        );
        final remoteFile = SnapshotFile.parse(remoteBytes);
        if (remoteFile.metadata.vaultId != session.metadata.vaultId) {
          throw const DriveException(
            'O backup mais recente no Drive pertence a outro cofre.',
          );
        }
        final remoteDocument = await remoteFile.decrypt(session.masterKey);
        mergeResult.add(await SnapshotMergeService(_db).merge(remoteDocument));
      }

      // Applies deltas from other devices that have not been seen yet.
      var appliedDeltas = 0;
      for (final delta in pendingDeltas) {
        final bytes = await _drive.downloadDelta(
          delta.id,
          expectedSize: delta.size,
        );
        final file = SnapshotFile.parse(bytes);
        if (file.metadata.vaultId != session.metadata.vaultId) {
          throw const DriveException(
            'Um delta de sincronização pertence a outro cofre.',
          );
        }
        final document = await file.decrypt(session.masterKey);
        mergeResult.add(await SnapshotMergeService(_db).merge(document));
        applied.add(delta.name);
        appliedDeltas++;
        await _writeAppliedDeltas(applied);
      }

      // Keeps vault.json (public vault metadata) up to date.
      await _drive.uploadVaultMetadata(session.metadata);

      // Uploads only what changed on this device since the last sync.
      final deltaDocument = await SnapshotDocument.captureDelta(
        _db,
        // Small overlap so edits made in the same millisecond as the previous
        // sync are not lost. Duplicates are idempotent.
        since: lastSyncAt?.subtract(const Duration(seconds: 2)),
      );
      DriveBackupFile? uploadedDelta;
      if (deltaDocument != null) {
        final bytes = await _sealSnapshot(deltaDocument, session);
        uploadedDelta = await _drive.uploadDelta(
          fileName: '${deviceId}_${now.millisecondsSinceEpoch}.fnec',
          bytes: bytes,
        );
        applied.add(uploadedDelta.name);
      }

      // Keeps a recent full snapshot for restoration on a new device.
      final lastBackupAt = DateTime.tryParse(
        await _db.getSetting('lastBackupAt') ?? '',
      );
      DriveBackupFile? uploadedBackup;
      if (backups.isEmpty ||
          lastBackupAt == null ||
          now.difference(lastBackupAt) > const Duration(hours: 24)) {
        final full = await SnapshotDocument.capture(_db);
        final bytes = await _sealSnapshot(full, session);
        await _drive.uploadVaultMetadata(session.metadata);
        uploadedBackup = await _drive.uploadSnapshot(
          fileName: SnapshotFile.fileNameFor(now),
          bytes: bytes,
        );
        await _db.setSetting('lastBackupAt', now.toUtc().toIso8601String());
      }

      await _db.setSetting('lastSyncAt', now.toUtc().toIso8601String());
      await _writeAppliedDeltas(applied);
      final list = await _pruneBackups();
      await _pruneDeltas();
      await _writeSyncManifest(
        session: session,
        deviceId: deviceId,
        remoteSequence: remoteSequence,
        localSequence: localSequence,
        now: now,
      );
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
    });
  }

  Future<List<DriveBackupFile>> _pruneBackups() async {
    final raw = await _db.getSetting('backupRetentionCount');
    final keep = int.tryParse(raw ?? '') ?? 20;
    final backups = await _drive.listSnapshots();
    if (keep <= 0 || backups.length <= keep) {
      return backups;
    }
    backups.sort(
      (a, b) => (b.createdAt ?? DateTime.fromMillisecondsSinceEpoch(0))
          .compareTo(a.createdAt ?? DateTime.fromMillisecondsSinceEpoch(0)),
    );
    for (final file in backups.skip(keep)) {
      await _drive.deleteSnapshot(file.id);
    }
    return _drive.listSnapshots();
  }

  Future<void> _pruneDeltas() async {
    final raw = await _db.getSetting('deltaRetentionDays');
    final days = int.tryParse(raw ?? '') ?? 30;
    if (days <= 0) {
      return;
    }
    final snapshots = await _drive.listSnapshots();
    if (snapshots.isEmpty) {
      return;
    }
    final snapshotAt = snapshots.first.createdAt;
    if (snapshotAt == null) {
      return;
    }
    final cutoff = DateTime.now().subtract(Duration(days: days));
    final deltas = await _drive.listDeltas();
    for (final delta in deltas) {
      final created = delta.createdAt;
      if (created == null) {
        continue;
      }
      // Only delete a delta when a later full snapshot covers it and it is
      // older than the configured retention. Uncovered deltas are never lost.
      if (created.isBefore(snapshotAt) && created.isBefore(cutoff)) {
        await _drive.deleteDelta(delta.id);
      }
    }
  }

  Future<Set<String>> _readAppliedDeltas() async {
    final raw = await _db.getSetting('appliedDeltaFiles');
    if (raw == null || raw.isEmpty) {
      return {};
    }
    try {
      final decoded = jsonDecode(raw);
      if (decoded is List) {
        return decoded.whereType<String>().toSet();
      }
    } catch (_) {
      // Ignore corrupted value and restart the list.
    }
    return {};
  }

  Future<void> _writeAppliedDeltas(Set<String> applied) async {
    final values = applied.toList();
    final trimmed = values.length > 1000
        ? values.sublist(values.length - 1000)
        : values;
    await _db.setSetting('appliedDeltaFiles', jsonEncode(trimmed));
  }

  Future<Uint8List> buildBackupBytes(VaultSession session) async {
    final document = await SnapshotDocument.capture(_db);
    return _sealSnapshot(document, session);
  }

  Future<void> markLocalBackup(int bytes) async {
    final now = DateTime.now();
    await _db.setSetting('lastBackupAt', now.toUtc().toIso8601String());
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
    return _run(() async {
      await _drive.deleteSnapshot(fileId);
      final backups = await _drive.listSnapshots();
      state = state.copyWith(
        backups: backups,
        message: AppStrings.tr('Backup apagado do Drive.'),
      );
    });
  }

  Future<Uint8List> downloadBackup(String fileId) {
    return _drive.downloadSnapshot(fileId);
  }

  Future<RestoreOutcome> restoreBytes({
    required Uint8List bytes,
    VaultSession? session,
    String? password,
    String? recoveryKey,
  }) async {
    state = state.copyWith(busy: true, clearError: true, clearMessage: true);
    try {
      final file = SnapshotFile.parse(bytes);
      Uint8List? masterKey;

      if (session != null &&
          session.metadata.vaultId == file.metadata.vaultId) {
        masterKey = session.masterKey;
      } else if (password != null && password.isNotEmpty) {
        masterKey = await _crypto.unlockWithPassword(file.metadata, password);
      } else if (recoveryKey != null && recoveryKey.isNotEmpty) {
        masterKey = await _crypto.unlockWithRecoveryKey(
          file.metadata,
          recoveryKey,
        );
      }

      if (masterKey == null) {
        throw RestoreNeedsCredentials(file.metadata);
      }

      final document = await file.decrypt(masterKey);
      final adopted =
          session == null || session.metadata.vaultId != file.metadata.vaultId;
      if (adopted) {
        // On the web the database only opens after the vault is adopted, so
        // adoption must happen before restoration.
        await ref
            .read(vaultControllerProvider.notifier)
            .adoptVault(metadata: file.metadata, masterKey: masterKey);
      }
      await RecoveryPointService(_db).capture('Antes de restaurar backup');
      await document.restoreInto(_db);
      await _publishManifestAfterRestore(
        masterKey: masterKey,
        vaultId: file.metadata.vaultId,
      );

      state = state.copyWith(
        busy: false,
        message: AppStrings.tr(
          'Backup restaurado: {notes} nota(s), {attachments} anexo(s).',
          args: {
            'notes': document.noteCount,
            'attachments': document.attachmentCount,
          },
        ),
      );
      return RestoreOutcome(
        document: document,
        metadata: file.metadata,
        adoptedVault: adopted,
      );
    } catch (error) {
      state = state.copyWith(busy: false, error: _describe(error));
      rethrow;
    }
  }

  Future<RestoreOutcome> restoreRemote({
    required String fileId,
    VaultSession? session,
    String? password,
    String? recoveryKey,
  }) async {
    final bytes = await downloadBackup(fileId);
    return restoreBytes(
      bytes: bytes,
      session: session,
      password: password,
      recoveryKey: recoveryKey,
    );
  }

  void clearMessages() {
    state = state.copyWith(clearError: true, clearMessage: true);
  }

  Future<SyncManifest?> _readSyncManifest(VaultSession session) async {
    final bytes = await _drive.downloadSyncManifest();
    if (bytes == null) {
      return null;
    }
    final file = SyncManifestFile.parse(bytes);
    final manifest = await file.open(session.masterKey);
    if (manifest.vaultId != session.metadata.vaultId) {
      throw const DriveException(
        'O manifesto de sincronização pertence a outro cofre.',
      );
    }
    return manifest;
  }

  Future<int> _localManifestSequence() async {
    return int.tryParse(await _db.getSetting('syncManifestSequence') ?? '') ??
        0;
  }

  Future<void> _writeSyncManifest({
    required VaultSession session,
    required String deviceId,
    required int remoteSequence,
    required int localSequence,
    required DateTime now,
  }) async {
    final snapshots = await _drive.listSnapshots();
    final deltas = await _drive.listDeltas();
    final sequence = SyncIntegrityPolicy.nextSequence(
      remoteSequence: remoteSequence,
      localSequence: localSequence,
      now: now,
    );
    final manifest = SyncManifest(
      vaultId: session.metadata.vaultId,
      sequence: sequence,
      updatedAt: now,
      deviceId: deviceId,
      snapshotCount: snapshots.length,
      deltaCount: deltas.length,
      latestSnapshotAt: snapshots.isEmpty ? null : snapshots.first.createdAt,
    );
    final bytes = await SyncManifestFile.seal(
      manifest: manifest,
      masterKey: session.masterKey,
    );
    await _drive.uploadSyncManifest(bytes);
    await _db.setSetting('syncManifestSequence', '$sequence');
  }

  Future<void> _publishManifestAfterRestore({
    required Uint8List masterKey,
    required String vaultId,
  }) async {
    try {
      // A restore is an explicit user action; accept the remote manifest on
      // the next sync even if it has a lower sequence.
      await _db.setSetting('syncManifestSequence', '0');
      if (!_drive.isConfigured || !await _drive.hasSavedSession()) {
        return;
      }
      const localSequence = 0;
      final sequence = SyncIntegrityPolicy.nextSequence(
        remoteSequence: 0,
        localSequence: localSequence,
      );
      final snapshots = await _drive.listSnapshots();
      final deltas = await _drive.listDeltas();
      final manifest = SyncManifest(
        vaultId: vaultId,
        sequence: sequence,
        updatedAt: DateTime.now(),
        deviceId: await _db.getOrCreateDeviceId(),
        snapshotCount: snapshots.length,
        deltaCount: deltas.length,
        latestSnapshotAt: snapshots.isEmpty ? null : snapshots.first.createdAt,
      );
      await _drive.uploadSyncManifest(
        await SyncManifestFile.seal(manifest: manifest, masterKey: masterKey),
      );
      await _db.setSetting('syncManifestSequence', '$sequence');
    } catch (_) {
      // A restore already succeeded; the next sync will refresh the manifest.
    }
  }

  Future<bool> _run(Future<void> Function() action) async {
    if (state.busy) {
      return false;
    }
    state = state.copyWith(busy: true, clearError: true, clearMessage: true);
    final operation = ref.read(operationInProgressProvider.notifier);
    operation.set(true);
    try {
      await action();
      return true;
    } catch (error) {
      final lostAuthorization = error is GoogleAuthException && state.connected;
      state = state.copyWith(
        error: _describe(error),
        connected: lostAuthorization ? false : null,
        clearAccount: lostAuthorization,
      );
      return false;
    } finally {
      state = state.copyWith(busy: false);
      operation.set(false);
    }
  }

  String _describe(Object error) {
    return switch (error) {
      GoogleAuthException(:final message) => AppStrings.tr(message),
      DriveException(:final message) => AppStrings.tr(message),
      VaultUnlockException(:final message) => AppStrings.tr(message),
      RestoreNeedsCredentials(:final message) => AppStrings.tr(message),
      SnapshotMergeException(:final message) => AppStrings.tr(message),
      SyncIntegrityException(:final message) => AppStrings.tr(message),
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

final unresolvedConflictCountProvider = StreamProvider<int>((ref) {
  return ref.watch(databaseProvider).watchUnresolvedConflictCount();
});
