import 'dart:convert';
import 'dart:typed_data';

// ignore: depend_on_referenced_packages
import 'package:file_selector_platform_interface/file_selector_platform_interface.dart';
import 'package:flutter/material.dart';
import 'package:flutter_localizations/flutter_localizations.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:forevernote/core/app_theme.dart';
import 'package:forevernote/features/vault/restore_onboarding_screen.dart';
import 'package:forevernote/l10n/app_strings.dart';
import 'package:forevernote/providers.dart';
import 'package:forevernote/services/backup/google_auth.dart';
import 'package:forevernote/services/backup/google_drive_service.dart';
import 'package:forevernote/services/backup/snapshot_document.dart';
import 'package:forevernote/services/backup/snapshot_file.dart';
import 'package:forevernote/security/vault_crypto.dart';
import 'package:forevernote/security/vault_models.dart';
import 'package:http/http.dart' as http;

class _FakeAuth implements GoogleAuthService {
  const _FakeAuth({this.configured = false});

  final bool configured;

  @override
  String? get accountEmail => null;

  @override
  bool get isConfigured => configured;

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

class _ErrorBackupController extends BackupController {
  @override
  BackupState build() {
    return const BackupState(
      configured: false,
      error: 'Falha do Google Drive no onboarding',
    );
  }
}

class _HugeBackupController extends BackupController {
  @override
  BackupState build() {
    return BackupState(
      configured: true,
      connected: true,
      backups: [
        DriveBackupFile(
          id: 'huge',
          name: 'huge.fnec',
          size: SnapshotFile.defaultMaxDecodedBytes + 1,
          createdAt: null,
        ),
      ],
    );
  }

  @override
  Future<Uint8List> downloadBackup(String fileId) {
    throw StateError('oversized remote backup must not be downloaded');
  }
}

class _FakeFileSelector extends FileSelectorPlatform {
  XFile? next;

  @override
  Future<XFile?> openFile({
    List<XTypeGroup>? acceptedTypeGroups,
    String? initialDirectory,
    String? confirmButtonText,
  }) async => next;
}

class _ThrowingXFile extends XFile {
  _ThrowingXFile(this.error, String name) : super(name, name: name);

  final Object error;

  @override
  Future<int> length() async => throw error;

  @override
  Future<Uint8List> readAsBytes() async => throw error;

  @override
  Future<String> readAsString({Encoding encoding = utf8}) async => throw error;
}

class _RestoreFakeBackupController extends BackupController {
  _RestoreFakeBackupController({BackupState? initial, this.downloadBytes})
    : initial = initial ?? const BackupState(configured: false);

  final BackupState initial;
  Object? downloadError;
  Object? restoreError;
  Uint8List? downloadBytes;
  final List<String> downloadedIds = [];
  final List<Map<String, Object?>> restoreCalls = [];
  int connects = 0;
  int refreshes = 0;

  @override
  BackupState build() => initial;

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
  Future<Uint8List> downloadBackup(String fileId) async {
    downloadedIds.add(fileId);
    final failure = downloadError;
    if (failure != null) {
      throw failure;
    }
    return downloadBytes!;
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
    restoreCalls.add({
      'bytes': bytes,
      'password': password,
      'recoveryKey': recoveryKey,
      'allowPartial': allowPartial,
      'syncWithCloud': syncWithCloud,
    });
    final failure = restoreError;
    if (failure != null) {
      throw failure;
    }
    return RestoreOutcome(
      document: null,
      metadata: _metadata,
      adoptedVault: true,
      noteCount: 2,
      attachmentCount: 0,
    );
  }
}

late _FakeFileSelector _selector;
late Uint8List _sealedBytes;
late VaultMetadata _metadata;

Future<Uint8List> _makeSealedBackup() async {
  final crypto = VaultCrypto(
    memoryKib: 16 * 1024,
    iterations: 2,
    parallelism: 1,
  );
  final creation = await crypto.createVault(password: 'senha-backup');
  _metadata = creation.metadata;
  return SnapshotFile.seal(
    document: SnapshotDocument(
      schemaVersion: SnapshotDocument.currentSchemaVersion,
      createdAt: DateTime.utc(2026, 12, 19),
      deviceId: 'device-restore',
      appVersion: '0.22.41',
      notebooks: const [],
      notes: const [],
      tags: const [],
      noteTags: const [],
      attachments: const [],
      settings: const [],
      syncIds: const [],
      tombstones: const [],
    ),
    metadata: creation.metadata,
    masterKey: creation.masterKey,
  );
}

Future<void> _pumpRestoreScreen(
  WidgetTester tester, {
  required BackupController controller,
  bool configuredDrive = false,
}) async {
  tester.view.physicalSize = const Size(900, 1600);
  tester.view.devicePixelRatio = 1;
  addTearDown(tester.view.resetPhysicalSize);
  addTearDown(tester.view.resetDevicePixelRatio);
  await tester.pumpWidget(
    ProviderScope(
      overrides: [
        backupControllerProvider.overrideWith(() => controller),
        googleDriveServiceProvider.overrideWithValue(
          GoogleDriveService(_FakeAuth(configured: configuredDrive)),
        ),
      ],
      child: MaterialApp(
        theme: AppTheme.light(),
        locale: const Locale('pt', 'BR'),
        supportedLocales: const [Locale('pt', 'BR'), Locale('en', 'US')],
        localizationsDelegates: const [
          GlobalMaterialLocalizations.delegate,
          GlobalCupertinoLocalizations.delegate,
          GlobalWidgetsLocalizations.delegate,
        ],
        home: Builder(
          builder: (context) => Scaffold(
            body: Center(
              child: TextButton(
                onPressed: () => Navigator.of(context).push(
                  MaterialPageRoute<void>(
                    builder: (_) => const RestoreOnboardingScreen(),
                  ),
                ),
                child: const Text('abrir restauração'),
              ),
            ),
          ),
        ),
      ),
    ),
  );
  await tester.tap(find.text('abrir restauração'));
  await tester.pumpAndSettle();
}

void main() {
  setUp(() async {
    _selector = _FakeFileSelector();
    FileSelectorPlatform.instance = _selector;
    _sealedBytes = await _makeSealedBackup();
  });

  tearDown(() => AppStrings.updateLocale(const Locale('en', 'US')));

  testWidgets('restore onboarding shows backup controller errors', (
    tester,
  ) async {
    await tester.pumpWidget(
      ProviderScope(
        overrides: [
          backupControllerProvider.overrideWith(_ErrorBackupController.new),
          googleDriveServiceProvider.overrideWithValue(
            GoogleDriveService(_FakeAuth()),
          ),
        ],
        child: MaterialApp(
          theme: AppTheme.light(),
          home: const RestoreOnboardingScreen(),
        ),
      ),
    );
    await tester.pump();

    expect(find.text('Falha do Google Drive no onboarding'), findsOneWidget);

    await tester.pumpWidget(const SizedBox.shrink());
  });

  testWidgets('restore onboarding rejects oversized Drive backups', (
    tester,
  ) async {
    tester.view.physicalSize = const Size(800, 1600);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    await tester.pumpWidget(
      ProviderScope(
        overrides: [
          backupControllerProvider.overrideWith(_HugeBackupController.new),
          googleDriveServiceProvider.overrideWithValue(
            GoogleDriveService(const _FakeAuth(configured: true)),
          ),
        ],
        child: MaterialApp(
          theme: AppTheme.light(),
          home: const RestoreOnboardingScreen(),
        ),
      ),
    );
    await tester.pump();

    expect(find.text('huge.fnec'), findsOneWidget);
    await tester.tap(find.byTooltip('Download and use'));
    await tester.pump();

    expect(find.textContaining('allowed size limit'), findsOneWidget);

    await tester.pumpWidget(const SizedBox.shrink());
  });

  testWidgets(
    'picks a file, validates secret, switches to recovery key and restores',
    (tester) async {
      AppStrings.updateLocale(const Locale('pt', 'BR'));
      addTearDown(() => AppStrings.updateLocale(const Locale('en', 'US')));
      final controller = _RestoreFakeBackupController();
      await _pumpRestoreScreen(tester, controller: controller);

      // Invalid .fnec contents show a parse error and no preview panel.
      _selector.next = XFile.fromData(
        Uint8List.fromList([1, 2, 3]),
        path: 'ruim.fnec',
      );
      await tester.tap(find.text('Escolher .fnec'));
      await tester.pumpAndSettle();
      expect(find.textContaining('muito curto'), findsOneWidget);
      expect(find.text('Abra o cofre'), findsNothing);

      // Unreadable file reports the read failure.
      _selector.next = _ThrowingXFile(StateError('sem acesso'), 'erro.fnec');
      await tester.tap(find.text('Escolher .fnec'));
      await tester.pumpAndSettle();
      expect(find.textContaining('Falha ao ler o arquivo:'), findsOneWidget);

      // Valid backup shows metadata preview.
      _selector.next = XFile.fromData(_sealedBytes, path: 'meu.fnec');
      await tester.tap(find.text('Escolher .fnec'));
      await tester.pumpAndSettle();
      expect(find.textContaining('meu.fnec'), findsOneWidget);
      expect(find.text('Abra o cofre'), findsOneWidget);

      // Empty secret is rejected before calling restore.
      await tester.tap(find.text('Restaurar este backup'));
      await tester.pump();
      expect(
        find.text('Informe a senha ou a chave de recuperação.'),
        findsOneWidget,
      );
      expect(controller.restoreCalls, isEmpty);

      // Switch to recovery key and see the restore failure.
      await tester.tap(find.text('Chave de recuperação'));
      await tester.pumpAndSettle();
      await tester.enterText(
        find.widgetWithText(TextField, 'Chave de recuperação'),
        'CHAVE-RECUPERACAO',
      );
      controller.restoreError = StateError('chave inválida');
      await tester.tap(find.text('Restaurar este backup'));
      await tester.pumpAndSettle();
      expect(controller.restoreCalls, hasLength(1));
      expect(controller.restoreCalls.single['password'], isNull);
      expect(
        controller.restoreCalls.single['recoveryKey'],
        'CHAVE-RECUPERACAO',
      );
      expect(controller.restoreCalls.single['allowPartial'], isTrue);
      expect(controller.restoreCalls.single['syncWithCloud'], isTrue);
      expect(
        find.textContaining('Não foi possível restaurar:'),
        findsOneWidget,
      );

      // Successful restore pops the screen and shows the welcome snack.
      controller.restoreError = null;
      await tester.tap(find.text('Restaurar este backup'));
      await tester.pumpAndSettle();
      expect(controller.restoreCalls, hasLength(2));
      expect(find.text('abrir restauração'), findsOneWidget);
      expect(find.text('Restore backup'), findsNothing);
      expect(
        find.text('Backup restaurado. Bem-vindo de volta!'),
        findsOneWidget,
      );

      await tester.pumpWidget(const SizedBox.shrink());
      await tester.pump(const Duration(milliseconds: 50));
    },
  );

  testWidgets('restores with password and shows success after restore', (
    tester,
  ) async {
    AppStrings.updateLocale(const Locale('pt', 'BR'));
    addTearDown(() => AppStrings.updateLocale(const Locale('en', 'US')));
    final controller = _RestoreFakeBackupController();
    await _pumpRestoreScreen(tester, controller: controller);
    _selector.next = XFile.fromData(_sealedBytes, path: 'senha.fnec');
    await tester.tap(find.text('Escolher .fnec'));
    await tester.pumpAndSettle();

    await tester.enterText(
      find.widgetWithText(TextField, 'Senha do cofre'),
      'minha-senha',
    );
    await tester.tap(find.text('Restaurar este backup'));
    await tester.pumpAndSettle();

    expect(controller.restoreCalls, hasLength(1));
    expect(controller.restoreCalls.single['password'], 'minha-senha');
    expect(controller.restoreCalls.single['recoveryKey'], isNull);
    expect(controller.restoreCalls.single['syncWithCloud'], isTrue);
    expect(find.text('abrir restauração'), findsOneWidget);
    expect(find.text('Backup restaurado. Bem-vindo de volta!'), findsOneWidget);

    await tester.pumpWidget(const SizedBox.shrink());
    await tester.pump(const Duration(milliseconds: 50));
  });

  testWidgets('downloads a Drive backup and reports download errors', (
    tester,
  ) async {
    AppStrings.updateLocale(const Locale('pt', 'BR'));
    addTearDown(() => AppStrings.updateLocale(const Locale('en', 'US')));
    final file = DriveBackupFile(
      id: 'file-1',
      name: 'drive.fnec',
      size: _sealedBytes.length,
      createdAt: DateTime.utc(2026, 12, 19),
    );
    final controller = _RestoreFakeBackupController(
      initial: BackupState(configured: true, connected: true, backups: [file]),
      downloadBytes: _sealedBytes,
    );
    await _pumpRestoreScreen(
      tester,
      controller: controller,
      configuredDrive: true,
    );
    expect(find.text('drive.fnec'), findsOneWidget);

    await tester.tap(find.byTooltip('Baixar e usar'));
    await tester.pumpAndSettle();
    expect(controller.downloadedIds, ['file-1']);
    expect(find.textContaining('drive.fnec'), findsWidgets);
    expect(find.text('Abra o cofre'), findsOneWidget);

    controller.downloadError = StateError('rede caiu');
    await tester.tap(find.byTooltip('Baixar e usar'));
    await tester.pumpAndSettle();
    expect(find.textContaining('Falha ao baixar:'), findsOneWidget);

    // Refresh and connect actions are wired to the controller.
    await tester.tap(find.text('Atualizar'));
    await tester.pumpAndSettle();
    expect(controller.refreshes, 1);

    await tester.pumpWidget(const SizedBox.shrink());
    await tester.pump(const Duration(milliseconds: 50));
  });
}
