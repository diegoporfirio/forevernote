import 'package:drift/native.dart';
import 'package:flutter/material.dart';
import 'package:flutter_localizations/flutter_localizations.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:forevernote/core/app_theme.dart';
import 'package:forevernote/data/app_database.dart';
import 'package:forevernote/features/notes/reminder_dialog.dart';
import 'package:forevernote/l10n/app_strings.dart';
import 'package:forevernote/providers.dart';
import 'package:forevernote/services/reminders/reminder_scheduler.dart';
import 'package:forevernote/services/reminders/reminder_service.dart';

class _FailingScheduler implements ReminderScheduler {
  int scheduleAttempts = 0;

  @override
  bool get supportsBackgroundScheduling => true;

  @override
  Stream<int> get noteTapNoteIds => const Stream<int>.empty();

  @override
  Future<void> initialize() async {}

  @override
  Future<void> requestPermissions() async {}

  @override
  Future<void> schedule(
    Reminder reminder,
    String noteTitle, {
    bool showContent = false,
  }) async {
    scheduleAttempts++;
    throw const ReminderSchedulingException('notificações negadas');
  }

  @override
  Future<void> cancel(int reminderId) async {}

  @override
  Future<void> cancelAll() async {}
}

Future<Note> _createNote(WidgetTester tester, AppDatabase database) async {
  final noteId = await tester.runAsync(
    () => database.createNote(title: 'Nota com lembrete'),
  );
  expect(noteId, isNotNull);
  final note = await tester.runAsync(() => database.getNote(noteId!));
  expect(note, isNotNull);
  return note!;
}

Future<void> _pumpReminderOpener(
  WidgetTester tester, {
  required AppDatabase database,
  required ReminderService service,
  required Note note,
}) async {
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
        home: Scaffold(
          body: Consumer(
            builder: (context, ref, _) => TextButton(
              onPressed: () => showReminderDialog(context, ref, note),
              child: const Text('abrir'),
            ),
          ),
        ),
      ),
    ),
  );
  await tester.pump();
}

Future<void> _closeDialogTest(WidgetTester tester, AppDatabase database) async {
  await tester.pumpWidget(const SizedBox.shrink());
  await tester.pump(const Duration(milliseconds: 100));
  await tester.runAsync(database.close);
}

void main() {
  setUp(() => AppStrings.updateLocale(const Locale('pt', 'BR')));
  tearDown(() => AppStrings.updateLocale(const Locale('en', 'US')));

  testWidgets('save failure surfaces an error and keeps the dialog open', (
    tester,
  ) async {
    final database = AppDatabase(NativeDatabase.memory());
    final scheduler = _FailingScheduler();
    final service = ReminderService(database: database, scheduler: scheduler);
    final note = await _createNote(tester, database);

    await _pumpReminderOpener(
      tester,
      database: database,
      service: service,
      note: note,
    );
    await tester.tap(find.text('abrir'));
    await tester.pumpAndSettle();

    expect(find.text('Adicionar lembrete'), findsOneWidget);

    await tester.tap(find.text('Salvar lembrete'));
    await tester.pump();
    await tester.runAsync(() async {
      for (
        var attempt = 0;
        attempt < 150 && scheduler.scheduleAttempts == 0;
        attempt++
      ) {
        await Future<void>.delayed(const Duration(milliseconds: 20));
      }
    });
    await tester.pumpAndSettle();

    expect(scheduler.scheduleAttempts, 1);
    expect(
      find.textContaining('Não foi possível criar o lembrete'),
      findsOneWidget,
    );
    expect(find.textContaining('notificações negadas'), findsOneWidget);
    expect(find.text('Adicionar lembrete'), findsOneWidget);

    final pending = await tester.runAsync(() => database.pendingReminders());
    expect(pending, isEmpty);

    await tester.tap(find.text('Cancelar'));
    await tester.pumpAndSettle();
    expect(find.text('Adicionar lembrete'), findsNothing);

    await _closeDialogTest(tester, database);
  });

  testWidgets('edit dialog is titled as editing and prefilled', (tester) async {
    final database = AppDatabase(NativeDatabase.memory());
    final service = ReminderService(
      database: database,
      scheduler: _FailingScheduler(),
    );
    final note = await _createNote(tester, database);
    final reminder = await tester.runAsync(
      () => database.createReminder(
        noteId: note.id,
        remindAt: DateTime.now().add(const Duration(days: 1)),
        message: 'Mensagem existente',
      ),
    );
    expect(reminder, isNotNull);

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
          home: Scaffold(
            body: Consumer(
              builder: (context, ref, _) => TextButton(
                onPressed: () =>
                    showEditReminderDialog(context, ref, reminder!, note.title),
                child: const Text('abrir'),
              ),
            ),
          ),
        ),
      ),
    );
    await tester.tap(find.text('abrir'));
    await tester.pumpAndSettle();

    expect(find.text('Editar lembrete'), findsOneWidget);
    expect(find.text('Adicionar lembrete'), findsNothing);
    expect(find.text('Mensagem existente'), findsOneWidget);

    await tester.tap(find.text('Cancelar'));
    await tester.pumpAndSettle();
    await _closeDialogTest(tester, database);
  });

  testWidgets('opens with message and recurrence fields and cancel closes it', (
    tester,
  ) async {
    final database = AppDatabase(NativeDatabase.memory());
    final service = ReminderService(
      database: database,
      scheduler: _FailingScheduler(),
    );
    final note = await _createNote(tester, database);

    await _pumpReminderOpener(
      tester,
      database: database,
      service: service,
      note: note,
    );
    await tester.tap(find.text('abrir'));
    await tester.pumpAndSettle();

    expect(find.text('Adicionar lembrete'), findsOneWidget);
    expect(find.text('Mensagem (opcional)'), findsOneWidget);
    expect(find.text('Repetição'), findsOneWidget);
    expect(find.text('Não repetir'), findsOneWidget);
    expect(find.text('Diariamente'), findsOneWidget);
    expect(find.text('Salvar lembrete'), findsOneWidget);

    await tester.tap(find.text('Cancelar'));
    await tester.pumpAndSettle();
    expect(find.text('Adicionar lembrete'), findsNothing);

    await _closeDialogTest(tester, database);
  });
}
