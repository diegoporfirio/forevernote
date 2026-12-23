import 'package:drift/native.dart';
import 'package:flutter/material.dart';
import 'package:flutter_localizations/flutter_localizations.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:forevernote/core/app_theme.dart';
import 'package:forevernote/data/app_database.dart';
import 'package:forevernote/features/reminders/reminder_center_screen.dart';
import 'package:forevernote/providers.dart';
import 'package:forevernote/services/reminders/reminder_scheduler.dart';
import 'package:forevernote/services/reminders/reminder_service.dart';

class _FakeScheduler implements ReminderScheduler {
  _FakeScheduler({this.background = true});

  final bool background;

  @override
  Stream<int> get noteTapNoteIds => const Stream<int>.empty();

  @override
  bool get supportsBackgroundScheduling => background;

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

class _ThrowingReminderService extends ReminderService {
  _ThrowingReminderService({required super.database, required super.scheduler});

  @override
  Future<void> complete(Reminder reminder) async {
    throw StateError('falha-complete');
  }

  @override
  Future<void> delete(Reminder reminder) async {
    throw StateError('falha-delete');
  }

  @override
  Future<void> update({
    required Reminder reminder,
    required DateTime remindAt,
    required String message,
    required String noteTitle,
    String? recurrence,
  }) async {
    throw StateError('falha-update');
  }
}

Future<void> _pumpReminderCenter(
  WidgetTester tester, {
  required AppDatabase database,
  required ReminderService service,
}) async {
  tester.view.physicalSize = const Size(900, 1600);
  tester.view.devicePixelRatio = 1;
  addTearDown(tester.view.resetPhysicalSize);
  addTearDown(tester.view.resetDevicePixelRatio);
  await tester.pumpWidget(
    ProviderScope(
      overrides: [
        databaseProvider.overrideWithValue(database),
        reminderServiceProvider.overrideWithValue(service),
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
        home: const ReminderCenterScreen(),
      ),
    ),
  );
  await tester.pumpAndSettle();
}

Future<void> _chooseReminderAction(WidgetTester tester, String label) async {
  await tester.tap(find.byTooltip('Ações do lembrete').first);
  await tester.pumpAndSettle();
  await tester.tap(find.text(label).last);
  await tester.pumpAndSettle();
}

void main() {
  testWidgets('lists overdue and upcoming reminders with capabilities', (
    tester,
  ) async {
    final database = AppDatabase(NativeDatabase.memory());
    addTearDown(database.close);
    final noteId = await database.createNote(
      title: 'Nota com lembretes',
      content: '[{"insert":"texto\\n"}]',
    );
    final now = DateTime.now();
    await database.createReminder(
      noteId: noteId,
      remindAt: now.subtract(const Duration(minutes: 10)),
      message: 'Vencido',
    );
    await database.createReminder(
      noteId: noteId,
      remindAt: now.add(const Duration(days: 1)),
      message: 'Semanal',
      recurrence: 'weekly',
    );

    await tester.pumpWidget(
      ProviderScope(
        overrides: [
          databaseProvider.overrideWithValue(database),
          reminderServiceProvider.overrideWithValue(
            ReminderService(
              database: database,
              scheduler: _FakeScheduler(),
              now: () => now,
            ),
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
          home: const ReminderCenterScreen(),
        ),
      ),
    );
    await tester.pumpAndSettle();

    expect(find.text('Vencidos (1)'), findsOneWidget);
    expect(find.text('Próximos (1)'), findsOneWidget);
    expect(find.textContaining('Semanalmente'), findsOneWidget);
    expect(find.textContaining('• Vencido'), findsOneWidget);
    expect(find.byKey(const ValueKey('reminder-capability')), findsOneWidget);
    expect(find.textContaining('notificações do sistema'), findsOneWidget);

    await tester.pumpWidget(const SizedBox.shrink());
    await tester.pump(const Duration(milliseconds: 10));
  });

  testWidgets('shows empty state and web-only scheduling message', (
    tester,
  ) async {
    final database = AppDatabase(NativeDatabase.memory());
    addTearDown(database.close);
    final scheduler = _FakeScheduler(background: false);
    await _pumpReminderCenter(
      tester,
      database: database,
      service: ReminderService(database: database, scheduler: scheduler),
    );

    expect(find.text('Nenhum lembrete pendente'), findsOneWidget);
    expect(find.textContaining('Neste navegador'), findsOneWidget);
    expect(find.textContaining('Vencidos'), findsNothing);

    await tester.pumpWidget(const SizedBox.shrink());
    await tester.pump(const Duration(milliseconds: 10));
  });

  testWidgets(
    'completes, snoozes, deletes and reschedules recurring reminders',
    (tester) async {
      final database = AppDatabase(NativeDatabase.memory());
      addTearDown(database.close);
      final noteId = await database.createNote(
        title: 'Nota com lembretes',
        content: '[{"insert":"texto\\n"}]',
      );
      final now = DateTime.now();
      final r1 = await database.createReminder(
        noteId: noteId,
        remindAt: now.subtract(const Duration(minutes: 5)),
        message: 'Único',
      );
      final scheduler = _FakeScheduler();
      await _pumpReminderCenter(
        tester,
        database: database,
        service: ReminderService(
          database: database,
          scheduler: scheduler,
          now: () => now,
        ),
      );

      await _chooseReminderAction(tester, 'Concluir');
      expect(find.text('Lembrete concluído.'), findsOneWidget);
      var reminders = await database.allReminders();
      expect(reminders.singleWhere((r) => r.id == r1.id).done, isTrue);

      final r2 = await database.createReminder(
        noteId: noteId,
        remindAt: now.subtract(const Duration(minutes: 2)),
        message: 'Adiar',
      );
      await tester.pumpAndSettle();
      await _chooseReminderAction(tester, 'Adiar 10 minutos');
      expect(find.text('Lembrete adiado.'), findsOneWidget);
      reminders = await database.allReminders();
      final snoozed = reminders.singleWhere((r) => r.id == r2.id);
      expect(
        snoozed.remindAt.difference(now).inSeconds,
        inInclusiveRange(599, 600),
      );

      await _chooseReminderAction(tester, 'Adiar para amanhã');
      reminders = await database.allReminders();
      final tomorrow = reminders.singleWhere((r) => r.id == r2.id);
      expect(tomorrow.remindAt.hour, 9);
      expect(
        tomorrow.remindAt.day,
        DateTime(now.year, now.month, now.day + 1).day,
      );

      // Deleting asks for confirmation; cancel keeps the reminder.
      await _chooseReminderAction(tester, 'Excluir');
      await tester.tap(find.text('Cancelar'));
      await tester.pumpAndSettle();
      reminders = await database.allReminders();
      expect(reminders.any((r) => r.id == r2.id), isTrue);

      await _chooseReminderAction(tester, 'Excluir');
      await tester.tap(
        find.descendant(
          of: find.byType(AlertDialog),
          matching: find.widgetWithText(FilledButton, 'Excluir'),
        ),
      );
      await tester.pumpAndSettle();
      expect(find.text('Lembrete excluído.'), findsOneWidget);
      reminders = await database.allReminders();
      expect(reminders.any((r) => r.id == r2.id), isFalse);

      final recurring = await database.createReminder(
        noteId: noteId,
        remindAt: now.subtract(const Duration(days: 1)),
        message: 'Recorrente',
        recurrence: 'weekly',
      );
      await tester.pumpAndSettle();
      await _chooseReminderAction(tester, 'Concluir');
      expect(
        find.text('Próximo lembrete recorrente agendado.'),
        findsOneWidget,
      );
      reminders = await database.allReminders();
      final next = reminders.singleWhere((r) => r.id == recurring.id);
      expect(next.done, isFalse);
      expect(next.remindAt.isAfter(now), isTrue);

      await tester.pumpWidget(const SizedBox.shrink());
      await tester.pump(const Duration(milliseconds: 10));
    },
  );

  testWidgets('reports failures for complete, snooze and delete actions', (
    tester,
  ) async {
    final database = AppDatabase(NativeDatabase.memory());
    addTearDown(database.close);
    final noteId = await database.createNote(
      title: 'Nota com erro',
      content: '[{"insert":"texto\\n"}]',
    );
    await database.createReminder(
      noteId: noteId,
      remindAt: DateTime.now().subtract(const Duration(minutes: 1)),
      message: 'Erro',
    );
    final scheduler = _FakeScheduler();
    await _pumpReminderCenter(
      tester,
      database: database,
      service: _ThrowingReminderService(
        database: database,
        scheduler: scheduler,
      ),
    );

    await _chooseReminderAction(tester, 'Concluir');
    expect(
      find.textContaining('Não foi possível concluir o lembrete:'),
      findsOneWidget,
    );

    await _chooseReminderAction(tester, 'Adiar 10 minutos');
    expect(
      find.textContaining('Não foi possível adiar o lembrete:'),
      findsOneWidget,
    );

    await _chooseReminderAction(tester, 'Excluir');
    await tester.tap(
      find.descendant(
        of: find.byType(AlertDialog),
        matching: find.widgetWithText(FilledButton, 'Excluir'),
      ),
    );
    await tester.pumpAndSettle();
    expect(
      find.textContaining('Não foi possível concluir a ação:'),
      findsOneWidget,
    );

    await tester.pumpWidget(const SizedBox.shrink());
    await tester.pump(const Duration(milliseconds: 10));
  });
}
