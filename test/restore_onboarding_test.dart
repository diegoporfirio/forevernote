import 'dart:typed_data';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:forevernote/core/app_theme.dart';
import 'package:forevernote/features/vault/restore_onboarding_screen.dart';
import 'package:forevernote/providers.dart';
import 'package:forevernote/services/backup/google_auth.dart';
import 'package:forevernote/services/backup/google_drive_service.dart';
import 'package:forevernote/services/backup/snapshot_file.dart';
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

void main() {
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
}
