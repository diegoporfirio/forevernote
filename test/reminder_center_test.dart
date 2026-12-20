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
import 'package:forevernote/services/service_providers.dart';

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
}
