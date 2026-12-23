import 'dart:async';
import 'dart:typed_data';

import 'package:drift/native.dart';
import 'package:flutter/material.dart';
import 'package:flutter_localizations/flutter_localizations.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:forevernote/core/app_theme.dart';
import 'package:forevernote/data/app_database.dart';
import 'package:forevernote/features/reminders/reminder_scope.dart';
import 'package:forevernote/providers.dart';
import 'package:forevernote/security/vault_models.dart';
import 'package:forevernote/services/reminders/reminder_scheduler.dart';
import 'package:forevernote/services/reminders/reminder_service.dart';
import 'package:go_router/go_router.dart';

class _FakeScheduler implements ReminderScheduler {
  final StreamController<int> taps = StreamController<int>.broadcast();
  final List<int> scheduled = [];
  bool initialized = false;

  @override
  Stream<int> get noteTapNoteIds => taps.stream;

  @override
  bool get supportsBackgroundScheduling => true;

  @override
  Future<void> initialize() async {
    initialized = true;
  }

  @override
  Future<void> requestPermissions() async {}

  @override
  Future<void> schedule(
    Reminder reminder,
    String noteTitle, {
    bool showContent = false,
  }) async {
    scheduled.add(reminder.id);
  }

  @override
  Future<void> cancel(int reminderId) async {}

  @override
  Future<void> cancelAll() async {
    scheduled.clear();
  }
}

class _UnlockedVaultController extends VaultController {
  @override
  VaultState build() => VaultState(
    status: VaultStatus.unlocked,
    metadata: VaultMetadata(
      version: 1,
      vaultId: 'teste-lembretes',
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

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  testWidgets('evaluates a due reminder on time while the app stays open', (
    tester,
  ) async {
    final database = AppDatabase(NativeDatabase.memory());
    addTearDown(database.close);
    final noteId = await database.createNote(
      title: 'Nota vencida',
      content: '[{"insert":"texto\\n"}]',
    );
    var now = DateTime(2026, 12, 19, 10);
    final scheduler = _FakeScheduler();
    final service = ReminderService(
      database: database,
      scheduler: scheduler,
      now: () => now,
    );
    await database.createReminder(
      noteId: noteId,
      remindAt: now.add(const Duration(seconds: 10)),
      message: 'Revisar',
    );

    await tester.pumpWidget(
      ProviderScope(
        overrides: [
          databaseProvider.overrideWithValue(database),
          reminderServiceProvider.overrideWithValue(service),
          vaultControllerProvider.overrideWith(_UnlockedVaultController.new),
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
          home: const ReminderScope(child: Text('conteúdo')),
        ),
      ),
    );
    for (var attempt = 0; attempt < 10; attempt++) {
      await tester.pump(const Duration(milliseconds: 10));
    }
    expect(find.text('Lembretes vencidos'), findsNothing);

    now = now.add(const Duration(seconds: 11));
    await tester.pump(const Duration(seconds: 10));
    await tester.pump();

    expect(find.text('Lembretes vencidos'), findsOneWidget);
    expect(find.text('Nota vencida'), findsOneWidget);

    await tester.tap(find.text('Fechar'));
    await tester.pumpAndSettle();
    await tester.pumpWidget(const SizedBox.shrink());
    await tester.pump();
  });

  testWidgets('a reminder notification payload opens its note', (tester) async {
    tester.view.physicalSize = const Size(420, 800);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    final database = AppDatabase(NativeDatabase.memory());
    addTearDown(database.close);
    final scheduler = _FakeScheduler();
    final service = ReminderService(database: database, scheduler: scheduler);
    final router = GoRouter(
      initialLocation: '/',
      routes: [
        GoRoute(
          path: '/',
          builder: (context, state) =>
              const ReminderScope(child: Text('início')),
        ),
        GoRoute(
          path: '/note/:id',
          builder: (context, state) =>
              Text('nota ${state.pathParameters['id']}'),
        ),
      ],
    );
    addTearDown(router.dispose);

    await tester.pumpWidget(
      ProviderScope(
        overrides: [
          databaseProvider.overrideWithValue(database),
          reminderServiceProvider.overrideWithValue(service),
          vaultControllerProvider.overrideWith(_UnlockedVaultController.new),
        ],
        child: MaterialApp.router(
          theme: AppTheme.light(),
          routerConfig: router,
        ),
      ),
    );
    for (var attempt = 0; attempt < 10 && !scheduler.initialized; attempt++) {
      await tester.pump(const Duration(milliseconds: 10));
    }
    expect(scheduler.initialized, isTrue);

    scheduler.taps.add(7);
    await tester.pump();
    await tester.pumpAndSettle();

    expect(find.text('nota 7'), findsOneWidget);

    await tester.pumpWidget(const SizedBox.shrink());
    await tester.pump();
    await scheduler.taps.close();
  });
}
