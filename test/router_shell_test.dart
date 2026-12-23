import 'package:drift/native.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_localizations/flutter_localizations.dart';
import 'package:flutter_quill/flutter_quill.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:forevernote/app.dart';
import 'package:forevernote/core/app_theme.dart';
import 'package:forevernote/data/app_database.dart';
import 'package:forevernote/features/backup/backup_screen.dart';
import 'package:forevernote/features/import/import_screen.dart';
import 'package:forevernote/features/vault/create_vault_screen.dart';
import 'package:forevernote/features/vault/privacy_shield.dart';
import 'package:forevernote/features/notes/note_editor.dart';
import 'package:forevernote/features/reminders/reminder_center_screen.dart';
import 'package:forevernote/features/settings/settings_screen.dart';
import 'package:forevernote/features/settings/storage_manager_screen.dart';
import 'package:forevernote/features/shell/sidebar.dart';
import 'package:forevernote/l10n/app_strings.dart';
import 'package:forevernote/providers.dart';
import 'package:forevernote/services/reminders/reminder_scheduler.dart';
import 'package:forevernote/services/reminders/reminder_service.dart';

class _FakeScheduler implements ReminderScheduler {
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
  Future<void> cancelAll() async {}
}

class _UnlockedVault extends VaultController {
  @override
  VaultState build() => const VaultState(status: VaultStatus.unlocked);
}

class _AbsentVaultController extends VaultController {
  @override
  VaultState build() => const VaultState(status: VaultStatus.absent);
}

class _FakeBackup extends BackupController {
  @override
  BackupState build() => const BackupState(configured: false);
}

Future<ProviderContainer> _pumpApp(
  WidgetTester tester, {
  required AppDatabase database,
  Size size = const Size(1200, 900),
}) async {
  tester.view.physicalSize = size;
  tester.view.devicePixelRatio = 1;
  addTearDown(tester.view.resetPhysicalSize);
  addTearDown(tester.view.resetDevicePixelRatio);
  final container = ProviderContainer(
    overrides: [
      databaseProvider.overrideWithValue(database),
      vaultControllerProvider.overrideWith(_UnlockedVault.new),
      backupControllerProvider.overrideWith(_FakeBackup.new),
      reminderServiceProvider.overrideWithValue(
        ReminderService(database: database, scheduler: _FakeScheduler()),
      ),
    ],
  );
  addTearDown(container.dispose);
  final router = container.read(routerProvider);
  await tester.pumpWidget(
    UncontrolledProviderScope(
      container: container,
      child: MaterialApp.router(
        theme: AppTheme.light(),
        locale: const Locale('pt', 'BR'),
        supportedLocales: const [Locale('pt', 'BR'), Locale('en', 'US')],
        localizationsDelegates: const [
          GlobalMaterialLocalizations.delegate,
          GlobalCupertinoLocalizations.delegate,
          GlobalWidgetsLocalizations.delegate,
          FlutterQuillLocalizations.delegate,
        ],
        routerConfig: router,
      ),
    ),
  );
  await tester.pumpAndSettle();
  return container;
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  setUpAll(() async {
    final inter = FontLoader('Inter')
      ..addFont(rootBundle.load('assets/fonts/Inter-Regular.ttf'))
      ..addFont(rootBundle.load('assets/fonts/Inter-Medium.ttf'))
      ..addFont(rootBundle.load('assets/fonts/Inter-SemiBold.ttf'));
    await inter.load();
    final lora = FontLoader('Lora')
      ..addFont(rootBundle.load('assets/fonts/Lora-Regular.ttf'))
      ..addFont(rootBundle.load('assets/fonts/Lora-Medium.ttf'))
      ..addFont(rootBundle.load('assets/fonts/Lora-SemiBold.ttf'));
    await lora.load();
  });
  setUp(() => AppStrings.updateLocale(const Locale('pt', 'BR')));
  tearDown(() => AppStrings.updateLocale(const Locale('en', 'US')));

  testWidgets('router renders shell and all feature routes plus route error', (
    tester,
  ) async {
    final database = AppDatabase(NativeDatabase.memory());
    addTearDown(database.close);
    final container = await _pumpApp(tester, database: database);

    expect(find.byType(Sidebar), findsOneWidget);
    expect(find.text('Bem-vindo ao ForeverNote'), findsWidgets);

    final router = container.read(routerProvider);
    router.go('/note/1');
    await tester.pumpAndSettle();
    expect(find.byType(NoteEditorPage), findsOneWidget);

    router.go('/settings');
    await tester.pumpAndSettle();
    expect(find.byType(SettingsScreen), findsOneWidget);

    router.go('/backup');
    await tester.pumpAndSettle();
    expect(find.byType(BackupScreen), findsOneWidget);

    router.go('/reminders');
    await tester.pumpAndSettle();
    expect(find.byType(ReminderCenterScreen), findsOneWidget);

    router.go('/storage');
    await tester.pumpAndSettle();
    expect(find.byType(StorageManagerScreen), findsOneWidget);

    router.go('/import');
    await tester.pumpAndSettle();
    expect(find.byType(ImportScreen), findsOneWidget);

    router.go('/note/abc');
    await tester.pumpAndSettle();
    expect(find.text('Página não encontrada'), findsOneWidget);
    await tester.tap(find.text('Voltar ao início'));
    await tester.pumpAndSettle();
    expect(find.byType(Sidebar), findsOneWidget);

    router.go('/nao-existe');
    await tester.pumpAndSettle();
    expect(find.text('Página não encontrada'), findsOneWidget);

    await tester.pumpWidget(const SizedBox.shrink());
    await tester.pump(const Duration(milliseconds: 50));
  });

  testWidgets('app shell opens quick switcher and capture via shortcuts', (
    tester,
  ) async {
    final database = AppDatabase(NativeDatabase.memory());
    addTearDown(database.close);
    await _pumpApp(tester, database: database);

    await tester.sendKeyDownEvent(LogicalKeyboardKey.controlLeft);
    await tester.sendKeyEvent(LogicalKeyboardKey.keyK);
    await tester.sendKeyUpEvent(LogicalKeyboardKey.controlLeft);
    await tester.pumpAndSettle();
    expect(find.text('Ir para a nota'), findsOneWidget);
    await tester.tap(find.text('Fechar'));
    await tester.pumpAndSettle();

    await tester.sendKeyDownEvent(LogicalKeyboardKey.controlLeft);
    await tester.sendKeyDownEvent(LogicalKeyboardKey.shiftLeft);
    await tester.sendKeyEvent(LogicalKeyboardKey.keyN);
    await tester.sendKeyUpEvent(LogicalKeyboardKey.shiftLeft);
    await tester.sendKeyUpEvent(LogicalKeyboardKey.controlLeft);
    await tester.pumpAndSettle();
    expect(find.byType(AlertDialog), findsOneWidget);
    expect(
      find.descendant(
        of: find.byType(AlertDialog),
        matching: find.text('Captura rápida'),
      ),
      findsOneWidget,
    );
    await tester.tap(find.text('Cancelar'));
    await tester.pumpAndSettle();
    expect(find.byType(AlertDialog), findsNothing);

    await tester.pumpWidget(const SizedBox.shrink());
    await tester.pump(const Duration(milliseconds: 50));
  });

  testWidgets('narrow layout uses the drawer and navigates from sidebar', (
    tester,
  ) async {
    final database = AppDatabase(NativeDatabase.memory());
    addTearDown(database.close);
    await _pumpApp(tester, database: database, size: const Size(600, 900));

    expect(find.byType(Sidebar), findsNothing);
    expect(find.byTooltip('Menu'), findsOneWidget);
    await tester.tap(find.byTooltip('Menu'));
    await tester.pumpAndSettle();
    expect(find.byType(Sidebar), findsOneWidget);

    await tester.tap(find.text('Lembretes').last);
    await tester.pumpAndSettle();
    expect(find.byType(ReminderCenterScreen), findsOneWidget);

    await tester.pumpWidget(const SizedBox.shrink());
    await tester.pump(const Duration(milliseconds: 50));
  });

  testWidgets('ForeverNoteApp boots into vault creation with saved locale', (
    tester,
  ) async {
    final database = AppDatabase(NativeDatabase.memory());
    addTearDown(database.close);
    await database.setSetting('localeMode', 'pt');
    final container = ProviderContainer(
      overrides: [
        databaseProvider.overrideWithValue(database),
        vaultControllerProvider.overrideWith(() => _AbsentVaultController()),
        backupControllerProvider.overrideWith(_FakeBackup.new),
      ],
    );
    addTearDown(container.dispose);
    await tester.pumpWidget(
      UncontrolledProviderScope(
        container: container,
        child: const ForeverNoteApp(),
      ),
    );
    await tester.pumpAndSettle();

    expect(find.byType(CreateVaultScreen), findsOneWidget);
    expect(find.text('Proteja suas notas'), findsOneWidget);

    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.inactive);
    await tester.pump();
    expect(find.byKey(PrivacyShield.coverKey), findsOneWidget);
    expect(find.text('Conteúdo protegido'), findsOneWidget);
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.hidden);
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.paused);
    await tester.pump();
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.hidden);
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.inactive);
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
    await tester.pump();
    await tester.pumpAndSettle();
    expect(find.byKey(PrivacyShield.coverKey), findsNothing);

    await tester.pumpWidget(const SizedBox.shrink());
    await tester.pump(const Duration(milliseconds: 50));
  });
}
