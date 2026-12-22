import 'dart:typed_data';

import 'package:flutter/material.dart';
import 'package:flutter_localizations/flutter_localizations.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:forevernote/core/app_theme.dart';
import 'package:forevernote/features/backup/backup_screen.dart';
import 'package:forevernote/features/backup/file_backup_scope.dart';
import 'package:forevernote/providers.dart';
import 'package:forevernote/security/vault_models.dart';
import 'package:forevernote/services/backup/file_backup_service.dart';
import 'package:forevernote/services/backup/google_auth.dart';
import 'package:forevernote/services/backup/google_drive_service.dart';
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

class _StaticBackupController extends BackupController {
  @override
  BackupState build() => const BackupState(configured: false);
}

class _HealthBackupController extends BackupController {
  @override
  BackupState build() {
    return BackupState(
      configured: true,
      connected: true,
      lastAttemptAt: DateTime(2026, 12, 19, 10),
      lastSuccessAt: DateTime(2026, 12, 19, 9),
      lastHealthError: 'Falha simulada no backup',
      lastHealthOperation: 'sync',
      spaceSnapshotBytes: 2048,
      spaceDeltaBytes: 512,
    );
  }
}

class _ProgressBackupController extends BackupController {
  @override
  BackupState build() {
    return BackupState(
      configured: true,
      connected: true,
      busy: true,
      progress: 0.4,
      lastHealthOperation: 'sync',
    );
  }
}

class _LockedVaultController extends VaultController {
  @override
  VaultState build() => const VaultState(status: VaultStatus.locked);
}

class _UnlockedVaultController extends VaultController {
  @override
  VaultState build() => VaultState(
    status: VaultStatus.unlocked,
    metadata: VaultMetadata(
      version: 1,
      vaultId: 'teste-folder',
      createdAt: DateTime.now(),
      kdf: KdfParams(
        salt: Uint8List(16),
        memoryKib: 16 * 1024,
        iterations: 2,
        parallelism: 1,
        hashLength: 32,
      ),
      passwordKey: WrappedKey(
        nonce: Uint8List(12),
        cipherText: Uint8List(32),
        mac: Uint8List(16),
      ),
      recoveryKey: WrappedKey(
        nonce: Uint8List(12),
        cipherText: Uint8List(32),
        mac: Uint8List(16),
      ),
    ),
    masterKey: Uint8List(32),
  );
}

class _FailingBackupController extends BackupController {
  @override
  BackupState build() {
    return const BackupState(configured: true, connected: true);
  }

  @override
  Future<Uint8List> buildBackupBytes(VaultSession session) async {
    throw StateError('sem espaço');
  }

  @override
  Stream<List<int>> buildBackupStream(VaultSession session) async* {
    throw StateError('sem espaço');
  }
}

class _RecordingSettingsController extends FileBackupSettingsController {
  _RecordingSettingsController(this.initial);

  final FileBackupSettings initial;

  @override
  Future<FileBackupSettings> build() async => initial;

  @override
  Future<void> markError(String message) async {
    state = AsyncData((state.value ?? initial).copyWith(lastError: message));
  }
}

class _FolderService extends FileBackupService {
  const _FolderService();

  @override
  bool get supportsFolder => true;

  @override
  Future<String> saveStream({
    required String folder,
    required String fileName,
    required Stream<List<int>> bytes,
    String? bookmark,
  }) async {
    await bytes.drain<void>();
    return '$folder/$fileName';
  }
}

class _StaticSettingsController extends FileBackupSettingsController {
  _StaticSettingsController(this.settings);

  final FileBackupSettings settings;

  @override
  Future<FileBackupSettings> build() async => settings;
}

void main() {
  testWidgets('shows folder backup error and last successful backup', (
    tester,
  ) async {
    final settings = FileBackupSettings(
      folder: '/tmp/forevernote-backups',
      auto: true,
      lastBackupAt: DateTime(2026, 12, 19, 9, 30),
      lastError: 'Falha no backup automático na pasta: disco cheio',
    );
    await tester.pumpWidget(
      ProviderScope(
        overrides: [
          backupControllerProvider.overrideWith(_StaticBackupController.new),
          googleDriveServiceProvider.overrideWithValue(
            GoogleDriveService(_FakeAuth()),
          ),
          vaultControllerProvider.overrideWith(_LockedVaultController.new),
          fileBackupServiceProvider.overrideWithValue(const _FolderService()),
          fileBackupSettingsProvider.overrideWith(
            () => _StaticSettingsController(settings),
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
          home: const BackupScreen(),
        ),
      ),
    );
    await tester.pumpAndSettle();

    expect(find.byKey(const ValueKey('file-backup-error')), findsOneWidget);
    expect(
      find.text('Falha no backup automático na pasta: disco cheio'),
      findsOneWidget,
    );
    expect(find.textContaining('Último backup na pasta:'), findsOneWidget);

    await tester.pumpWidget(const SizedBox.shrink());
  });

  testWidgets('surfaces automatic folder backup failures in settings', (
    tester,
  ) async {
    const initial = FileBackupSettings(
      folder: '/tmp/forevernote-backups',
      auto: true,
    );
    late ProviderContainer container;
    await tester.pumpWidget(
      ProviderScope(
        overrides: [
          vaultControllerProvider.overrideWith(_UnlockedVaultController.new),
          backupControllerProvider.overrideWith(_FailingBackupController.new),
          fileBackupServiceProvider.overrideWithValue(const _FolderService()),
          fileBackupSettingsProvider.overrideWith(
            () => _RecordingSettingsController(initial),
          ),
        ],
        child: MaterialApp(
          theme: AppTheme.light(),
          home: Builder(
            builder: (context) {
              container = ProviderScope.containerOf(context);
              return const FileBackupScope(child: Text('child'));
            },
          ),
        ),
      ),
    );
    for (var attempt = 0; attempt < 20; attempt++) {
      await tester.pump(const Duration(milliseconds: 10));
      final error = container.read(fileBackupSettingsProvider).value?.lastError;
      if (error != null) {
        break;
      }
    }
    final settings = container.read(fileBackupSettingsProvider).value;
    expect(settings?.lastError, contains('sem espaço'));

    await tester.pumpWidget(const SizedBox.shrink());
    await tester.pump(const Duration(milliseconds: 50));
  });

  testWidgets('shows backup health last attempt, error, and used space', (
    tester,
  ) async {
    await tester.pumpWidget(
      ProviderScope(
        overrides: [
          backupControllerProvider.overrideWith(_HealthBackupController.new),
          googleDriveServiceProvider.overrideWithValue(
            GoogleDriveService(_FakeAuth()),
          ),
          vaultControllerProvider.overrideWith(_LockedVaultController.new),
          fileBackupServiceProvider.overrideWithValue(const _FolderService()),
          fileBackupSettingsProvider.overrideWith(
            () => _StaticSettingsController(const FileBackupSettings()),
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
          home: const BackupScreen(),
        ),
      ),
    );
    await tester.pumpAndSettle();

    expect(find.text('Saúde do backup'), findsOneWidget);
    expect(find.byKey(const ValueKey('backup-health-error')), findsOneWidget);
    expect(find.text('Falha simulada no backup'), findsOneWidget);
    expect(find.textContaining('2 KB'), findsWidgets);
    expect(find.byKey(const ValueKey('backup-test-restore')), findsOneWidget);

    await tester.pumpWidget(const SizedBox.shrink());
  });

  testWidgets('shows determinate sync progress and percentage', (tester) async {
    await tester.pumpWidget(
      ProviderScope(
        overrides: [
          backupControllerProvider.overrideWith(_ProgressBackupController.new),
          googleDriveServiceProvider.overrideWithValue(
            GoogleDriveService(_FakeAuth()),
          ),
          vaultControllerProvider.overrideWith(_UnlockedVaultController.new),
          fileBackupServiceProvider.overrideWithValue(const _FolderService()),
          fileBackupSettingsProvider.overrideWith(
            () => _StaticSettingsController(const FileBackupSettings()),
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
          home: const BackupScreen(),
        ),
      ),
    );
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 250));

    expect(find.text('Sincronizando…'), findsWidgets);
    expect(find.text('40%'), findsOneWidget);
    final progress = tester.widget<LinearProgressIndicator>(
      find.byType(LinearProgressIndicator),
    );
    expect(progress.value, 0.4);

    await tester.pumpWidget(const SizedBox.shrink());
  });
}
