import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:forevernote/core/app_theme.dart';
import 'package:forevernote/features/vault/restore_onboarding_screen.dart';
import 'package:forevernote/providers.dart';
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

class _ErrorBackupController extends BackupController {
  @override
  BackupState build() {
    return const BackupState(
      configured: false,
      error: 'Falha do Google Drive no onboarding',
    );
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
}
