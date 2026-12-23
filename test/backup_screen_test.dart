import 'dart:async';
import 'dart:typed_data';

import 'package:drift/native.dart';
import 'package:flutter/material.dart';
import 'package:flutter_localizations/flutter_localizations.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
// ignore: depend_on_referenced_packages
import 'package:file_selector_platform_interface/file_selector_platform_interface.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:forevernote/core/app_theme.dart';
import 'package:forevernote/data/app_database.dart';
import 'package:forevernote/features/backup/backup_screen.dart';
import 'package:forevernote/l10n/app_strings.dart';
import 'package:forevernote/providers.dart';
import 'package:forevernote/security/vault_models.dart';
import 'package:forevernote/services/backup/file_backup_service.dart';
import 'package:forevernote/services/backup/google_drive_service.dart';

class _UnlockedVault extends VaultController {
  _UnlockedVault(this.metadata, this.masterKey);

  final VaultMetadata metadata;
  final Uint8List masterKey;

  @override
  VaultState build() => VaultState(
    status: VaultStatus.unlocked,
    metadata: metadata,
    masterKey: masterKey,
  );
}

class _MutableVault extends VaultController {
  _MutableVault(this.metadata, this.masterKey);

  final VaultMetadata metadata;
  final Uint8List masterKey;

  @override
  VaultState build() => VaultState(
    status: VaultStatus.unlocked,
    metadata: metadata,
    masterKey: masterKey,
  );

  void lockNow() {
    state = VaultState(status: VaultStatus.locked, metadata: metadata);
  }
}

class _DelayedFileSelector extends FileSelectorPlatform {
  final Completer<XFile?> completer = Completer<XFile?>();
  int openCalls = 0;

  @override
  Future<XFile?> openFile({
    List<XTypeGroup>? acceptedTypeGroups,
    String? initialDirectory,
    String? confirmButtonText,
  }) {
    openCalls++;
    return completer.future;
  }
}

class _FakeBackupController extends BackupController {
  _FakeBackupController(this.initial);

  BackupState initial;
  int connects = 0;
  int refreshes = 0;
  int disconnects = 0;
  int clearMessagesCalls = 0;
  final List<String> createdBackups = [];
  final List<String> syncs = [];
  final List<String> deleted = [];
  final List<String> streamBuilds = [];
  int testRestoreCalls = 0;
  int restoreCalls = 0;

  @override
  BackupState build() => initial;

  void replace(BackupState next) {
    initial = next;
    state = next;
  }

  @override
  Future<bool> connect() async {
    connects++;
    return true;
  }

  @override
  Future<void> refresh({bool silent = false}) async {
    refreshes++;
  }

  @override
  Future<void> disconnect() async {
    disconnects++;
  }

  @override
  void clearMessages() {
    clearMessagesCalls++;
  }

  @override
  Future<bool> createBackup(VaultSession session) async {
    createdBackups.add(session.metadata.vaultId);
    return true;
  }

  @override
  Future<bool> syncNow(VaultSession session) async {
    syncs.add(session.metadata.vaultId);
    return true;
  }

  @override
  Stream<List<int>> buildBackupStream(VaultSession session) {
    streamBuilds.add(session.metadata.vaultId);
    return Stream<List<int>>.value([1, 2, 3]);
  }

  @override
  Future<BackupRestoreTestResult> testLatestRestore(
    VaultSession session,
  ) async {
    testRestoreCalls++;
    return const BackupRestoreTestResult(
      success: true,
      message: 'Restauração testada com sucesso',
    );
  }

  @override
  Future<bool> deleteBackup(String fileId) async {
    deleted.add(fileId);
    return true;
  }

  @override
  Future<RestoreOutcome> restoreBytes({
    required Uint8List bytes,
    VaultSession? session,
    String? password,
    String? recoveryKey,
    bool allowPartial = false,
    bool syncWithCloud = false,
  }) async {
    restoreCalls++;
    throw StateError('restore should not run while locked');
  }
}

class _FakeFileBackupService extends FileBackupService {
  String? folder;
  Object? saveError;
  String savedPath = '/tmp/final-backup.fnec';
  final List<Map<String, Object?>> saves = [];

  @override
  bool get supportsFolder => true;

  @override
  Future<String?> chooseFolder() async => folder;

  @override
  Future<String> saveStream({
    required String folder,
    required String fileName,
    required Stream<List<int>> bytes,
    String? bookmark,
  }) async {
    final chunks = await bytes.toList();
    saves.add({
      'folder': folder,
      'fileName': fileName,
      'bytes': chunks.expand((chunk) => chunk).toList(),
      'bookmark': bookmark,
    });
    final failure = saveError;
    if (failure != null) {
      throw failure;
    }
    return savedPath;
  }
}

VaultMetadata _metadata() {
  final wrapped = WrappedKey(
    nonce: Uint8List(12),
    cipherText: Uint8List(32),
    mac: Uint8List(16),
  );
  return VaultMetadata(
    version: 1,
    vaultId: 'cofre-backup',
    createdAt: DateTime.utc(2026, 1, 1),
    kdf: KdfParams(
      salt: Uint8List(16),
      memoryKib: 16 * 1024,
      iterations: 2,
      parallelism: 1,
      hashLength: 32,
    ),
    passwordKey: wrapped,
    recoveryKey: wrapped,
  );
}

Future<ProviderContainer> _pumpBackupScreen(
  WidgetTester tester, {
  required AppDatabase database,
  required BackupController backup,
  FileBackupService? fileBackupService,
  VaultController? vault,
}) async {
  tester.view.physicalSize = const Size(900, 2000);
  tester.view.devicePixelRatio = 1;
  addTearDown(tester.view.resetPhysicalSize);
  addTearDown(tester.view.resetDevicePixelRatio);
  final sessionMetadata = _metadata();
  final masterKey = Uint8List(32);
  final container = ProviderContainer(
    overrides: [
      databaseProvider.overrideWithValue(database),
      vaultControllerProvider.overrideWith(
        () => vault ?? _UnlockedVault(sessionMetadata, masterKey),
      ),
      backupControllerProvider.overrideWith(() => backup),
      if (fileBackupService != null)
        fileBackupServiceProvider.overrideWithValue(fileBackupService),
    ],
  );
  addTearDown(container.dispose);
  await tester.pumpWidget(
    UncontrolledProviderScope(
      container: container,
      child: MaterialApp(
        theme: AppTheme.light(),
        locale: const Locale('pt', 'BR'),
        supportedLocales: const [Locale('pt', 'BR'), Locale('en', 'US')],
        localizationsDelegates: const [
          GlobalMaterialLocalizations.delegate,
          GlobalCupertinoLocalizations.delegate,
          GlobalWidgetsLocalizations.delegate,
        ],
        home: const BackupScreen(),
      ),
    ),
  );
  await tester.pumpAndSettle();
  return container;
}

void main() {
  setUp(() => AppStrings.updateLocale(const Locale('pt', 'BR')));
  tearDown(() => AppStrings.updateLocale(const Locale('en', 'US')));

  testWidgets('shows backup health, errors, progress and remote actions', (
    tester,
  ) async {
    final database = AppDatabase(NativeDatabase.memory());
    addTearDown(database.close);
    final file = DriveBackupFile(
      id: 'backup-1',
      name: 'forevernote-20261220.fnec',
      size: 2048,
      createdAt: DateTime.utc(2026, 12, 20),
    );
    final richState = BackupState(
      configured: true,
      connected: true,
      accountEmail: 'diego@example.com',
      busy: false,
      progress: 0.42,
      message: 'Mensagem de sucesso',
      error: 'Erro de banner',
      lastAttemptAt: DateTime.utc(2026, 12, 20, 10),
      lastSuccessAt: DateTime.utc(2026, 12, 20, 9),
      lastHealthOperation: 'sync',
      lastHealthError: 'Erro de saúde',
      spaceSnapshotBytes: 2048,
      spaceDeltaBytes: 1024,
      backups: [file],
    );
    final backup = _FakeBackupController(richState);
    await _pumpBackupScreen(tester, database: database, backup: backup);

    expect(find.text('forevernote-20261220.fnec'), findsOneWidget);
    expect(find.text('1 backup(s) na nuvem'), findsOneWidget);
    expect(find.text('diego@example.com'), findsOneWidget);
    expect(find.text('Saúde do backup'), findsOneWidget);
    expect(find.textContaining('Sincronização •'), findsOneWidget);
    expect(find.text('Erro de saúde'), findsOneWidget);
    expect(find.byKey(const ValueKey('backup-health-error')), findsOneWidget);
    expect(find.text('Erro de banner'), findsOneWidget);
    expect(find.text('Mensagem de sucesso'), findsOneWidget);
    expect(find.text('Fazer backup'), findsOneWidget);
    expect(find.text('Sincronizar agora'), findsOneWidget);
    expect(find.text('Só enviar backup'), findsOneWidget);

    backup.replace(richState.copyWith(busy: true, progress: 0.42));
    await tester.pump();
    expect(find.text('Sincronizando…'), findsOneWidget);
    expect(find.textContaining('42%'), findsOneWidget);
    backup.replace(richState);
    await tester.pump();

    await tester.tap(find.text('Sincronizar agora'));
    await tester.pump();
    expect(backup.syncs, ['cofre-backup']);

    await tester.tap(find.text('Só enviar backup'));
    await tester.pump();
    expect(backup.createdBackups, ['cofre-backup']);

    await tester.tap(find.text('Atualizar espaço usado'));
    await tester.pump();
    expect(backup.refreshes, 1);

    await tester.tap(find.text('Testar restauração'));
    await tester.pumpAndSettle();
    expect(backup.testRestoreCalls, 1);
    expect(find.text('Restauração testada com sucesso'), findsWidgets);
    expect(
      find.byKey(const ValueKey('backup-restore-test-result')),
      findsOneWidget,
    );

    await tester.tap(find.text('Desconectar'));
    await tester.pump();
    expect(backup.disconnects, 1);

    await tester.tap(find.byTooltip('Apagar'));
    await tester.pumpAndSettle();
    await tester.tap(
      find.descendant(
        of: find.byType(AlertDialog),
        matching: find.widgetWithText(FilledButton, 'Apagar'),
      ),
    );
    await tester.pumpAndSettle();
    expect(backup.deleted, ['backup-1']);

    // Dismiss both message banners.
    await tester.tap(find.byTooltip('Fechar').first);
    await tester.pump();
    await tester.tap(find.byTooltip('Fechar').first);
    await tester.pump();
    expect(backup.clearMessagesCalls, 2);

    await tester.pumpWidget(const SizedBox.shrink());
    await tester.pump(const Duration(milliseconds: 20));
  });

  testWidgets('shows disconnected setup and file backup settings actions', (
    tester,
  ) async {
    final database = AppDatabase(NativeDatabase.memory());
    addTearDown(database.close);
    await database.setSetting('backupFolderPath', '/tmp/backups');
    await database.setSetting('backupFolderAuto', 'true');
    await database.setSetting('backupFolderLastError', 'falha anterior');
    await database.setSetting(
      'lastFileBackupAt',
      DateTime.utc(2026, 12, 19, 8).toIso8601String(),
    );
    final backup = _FakeBackupController(
      const BackupState(configured: true, connected: false, backups: []),
    );
    final fileBackup = _FakeFileBackupService()
      ..folder = '/tmp/nova-pasta'
      ..savedPath = '/tmp/backups/novo.fnec';
    late ProviderContainer container;
    container = await _pumpBackupScreen(
      tester,
      database: database,
      backup: backup,
      fileBackupService: fileBackup,
    );

    expect(find.text('Conectar Google Drive'), findsOneWidget);
    expect(
      find.text('Nenhum backup ainda. Faça o primeiro acima.'),
      findsNothing,
    );
    expect(find.text('Pasta de backup'), findsOneWidget);
    expect(find.text('/tmp/backups'), findsWidgets);
    expect(find.text('falha anterior'), findsOneWidget);
    expect(find.byKey(const ValueKey('file-backup-error')), findsOneWidget);
    expect(find.textContaining('Último backup na pasta:'), findsOneWidget);

    await tester.tap(find.text('Conectar Google Drive'));
    await tester.pump();
    expect(backup.connects, 1);

    // Toggle automatic folder backups persists false.
    await tester.tap(find.byType(Switch));
    await tester.pumpAndSettle();
    expect(await database.getSetting('backupFolderAuto'), 'false');

    // Choose another folder updates the setting and UI.
    await tester.ensureVisible(find.text('Pasta de backup'));
    await tester.tap(find.text('Pasta de backup'));
    await tester.pumpAndSettle();
    final settings = await tester.runAsync(
      () => container.read(fileBackupSettingsProvider.future),
    );
    expect(settings!.folder, '/tmp/nova-pasta');
    expect(find.text('/tmp/nova-pasta'), findsOneWidget);

    // Export to folder saves through the service and shows the snack.
    await tester.ensureVisible(find.text('Salvar backup na pasta'));
    await tester.tap(find.text('Salvar backup na pasta'));
    await tester.pump();
    await tester.runAsync(
      () => Future<void>.delayed(const Duration(milliseconds: 20)),
    );
    await tester.pumpAndSettle();
    expect(fileBackup.saves, hasLength(1));
    expect(fileBackup.saves.single['folder'], '/tmp/nova-pasta');
    expect(fileBackup.saves.single['bytes'], [1, 2, 3]);
    expect(find.textContaining('/tmp/backups/novo.fnec'), findsOneWidget);
    expect(
      await database.getSetting('lastFileBackupAt'),
      isNot(DateTime.utc(2026, 12, 19, 8).toIso8601String()),
    );

    // Folder save failure is surfaced and stored as last error.
    fileBackup.saveError = StateError('sem espaço');
    await tester.ensureVisible(find.text('Salvar backup na pasta'));
    await tester.tap(find.text('Salvar backup na pasta'));
    await tester.pump();
    await tester.runAsync(
      () => Future<void>.delayed(const Duration(milliseconds: 20)),
    );
    await tester.pumpAndSettle();
    expect(find.textContaining('Não foi possível salvar:'), findsOneWidget);
    expect(
      await database.getSetting('backupFolderLastError'),
      contains('sem espaço'),
    );

    await tester.pumpWidget(const SizedBox.shrink());
    await tester.pump(const Duration(milliseconds: 20));
  });

  testWidgets('unconfigured build shows Drive setup instructions', (
    tester,
  ) async {
    final database = AppDatabase(NativeDatabase.memory());
    addTearDown(database.close);
    await _pumpBackupScreen(
      tester,
      database: database,
      backup: _FakeBackupController(const BackupState(configured: false)),
    );

    expect(
      find.textContaining('Este build não tem os IDs OAuth'),
      findsOneWidget,
    );
    expect(find.textContaining('GOOGLE_DESKTOP_CLIENT_ID'), findsOneWidget);
    expect(find.text('Google Drive'), findsOneWidget);
    expect(find.text('Backup em arquivo'), findsOneWidget);

    await tester.pumpWidget(const SizedBox.shrink());
    await tester.pump(const Duration(milliseconds: 20));
  });

  testWidgets(
    'aborts file restore if the vault locks while the picker is open',
    (tester) async {
      final database = AppDatabase(NativeDatabase.memory());
      addTearDown(database.close);
      final backup = _FakeBackupController(
        const BackupState(configured: false),
      );
      final vault = _MutableVault(_metadata(), Uint8List(32));
      final selector = _DelayedFileSelector();
      FileSelectorPlatform.instance = selector;
      await _pumpBackupScreen(
        tester,
        database: database,
        backup: backup,
        vault: vault,
      );

      await tester.ensureVisible(find.text('Restaurar de arquivo'));
      await tester.tap(find.text('Restaurar de arquivo'));
      await tester.pump();
      expect(selector.openCalls, 1);

      // Auto-lock suspends the database while the system picker is on top.
      vault.lockNow();
      await tester.pump();
      selector.completer.complete(
        XFile.fromData(Uint8List.fromList([1, 2, 3]), path: 'backup.fnec'),
      );
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 100));

      expect(backup.restoreCalls, 0);
      expect(find.textContaining('Não foi possível restaurar'), findsNothing);

      await tester.pumpWidget(const SizedBox.shrink());
      await tester.pump(const Duration(milliseconds: 20));
    },
  );
}
