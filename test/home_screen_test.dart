import 'dart:convert';

import 'package:drift/native.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_localizations/flutter_localizations.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:forevernote/core/app_theme.dart';
import 'package:forevernote/data/app_database.dart';
import 'package:forevernote/features/backup/sync_status_widgets.dart';
import 'package:forevernote/features/home/home_screen.dart';
import 'package:forevernote/l10n/app_strings.dart';
import 'package:forevernote/providers.dart';
import 'package:forevernote/services/html_service.dart';
import 'package:forevernote/services/quick_capture_service.dart';
import 'package:forevernote/services/web_clipper_service.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:intl/date_symbol_data_local.dart';

class _FakeBackupController extends BackupController {
  _FakeBackupController(this.initial);

  final BackupState initial;

  @override
  BackupState build() => initial;
}

class _FailingCaptureService extends QuickCaptureService {
  _FailingCaptureService(super.database, super.webClipper);

  @override
  Future<int> capture({
    required String text,
    String? title,
    String? url,
    int? notebookId,
  }) async {
    throw StateError('falha na nota rápida');
  }
}

QuickCaptureService _plainCaptureService(AppDatabase database) {
  return QuickCaptureService(
    database,
    WebClipperService(
      client: MockClient((_) async => http.Response('', 500)),
      htmlService: const HtmlService(),
    ),
  );
}

Future<ProviderContainer> _pumpHome(
  WidgetTester tester, {
  required AppDatabase database,
  BackupState backup = const BackupState(configured: false),
  QuickCaptureService? captureService,
  Size size = const Size(1100, 1000),
}) async {
  tester.view.physicalSize = size;
  tester.view.devicePixelRatio = 1;
  addTearDown(tester.view.resetPhysicalSize);
  addTearDown(tester.view.resetDevicePixelRatio);
  final container = ProviderContainer(
    overrides: [
      databaseProvider.overrideWithValue(database),
      backupControllerProvider.overrideWith(
        () => _FakeBackupController(backup),
      ),
      connectivityProvider.overrideWith((ref) => Stream<bool>.value(true)),
      if (captureService != null)
        quickCaptureServiceProvider.overrideWithValue(captureService),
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
        home: const Scaffold(body: HomeScreen()),
      ),
    ),
  );
  await tester.pumpAndSettle();
  return container;
}

Future<void> _finish(WidgetTester tester) async {
  await tester.pumpWidget(const SizedBox.shrink());
  await tester.pump(const Duration(milliseconds: 50));
}

String _delta(List<Map<String, dynamic>> ops) => jsonEncode(ops);

void main() {
  setUpAll(() async {
    await initializeDateFormatting();
  });
  setUp(() => AppStrings.updateLocale(const Locale('pt', 'BR')));
  tearDown(() => AppStrings.updateLocale(const Locale('en', 'US')));

  testWidgets('shows greeting, quick note, stats and recent notes', (
    tester,
  ) async {
    final database = AppDatabase(NativeDatabase.memory());
    addTearDown(database.close);
    final now = DateTime.now();
    final lastBackup = DateTime(now.year, now.month, now.day, 8, 15);
    await _pumpHome(
      tester,
      database: database,
      backup: BackupState(
        configured: true,
        connected: true,
        lastBackupAt: lastBackup,
        lastSyncAt: lastBackup,
        spaceSnapshotBytes: 2 * 1024 * 1024,
        spaceDeltaBytes: 512 * 1024,
      ),
    );

    expect(find.byKey(const ValueKey('home-screen')), findsOneWidget);
    expect(find.byKey(const ValueKey('home-quick-note')), findsOneWidget);
    expect(find.text('Nota rápida'), findsOneWidget);
    expect(find.text('O que você quer lembrar?'), findsOneWidget);
    expect(find.text('Salvar nota'), findsOneWidget);

    final notesStat = find.byKey(const ValueKey('home-stat-notes'));
    expect(
      find.descendant(of: notesStat, matching: find.text('1')),
      findsOneWidget,
    );
    final backupStat = find.byKey(const ValueKey('home-stat-backup'));
    expect(
      find.descendant(of: backupStat, matching: find.text('2.5 MB')),
      findsOneWidget,
    );
    expect(
      find.descendant(of: backupStat, matching: find.textContaining('08:15')),
      findsOneWidget,
    );
    expect(
      find.descendant(
        of: find.byKey(const ValueKey('home-stat-sync')),
        matching: find.byType(SyncStatusChip),
      ),
      findsOneWidget,
    );
    expect(find.text('Sincronizado'), findsOneWidget);

    final notes = await database.allNotes();
    final welcome = notes.single;
    expect(find.byKey(ValueKey('home-recent-${welcome.id}')), findsOneWidget);
    expect(find.text('Bem-vindo ao ForeverNote'), findsOneWidget);
    expect(find.text('Todas as notas'), findsOneWidget);

    await _finish(tester);
  });

  testWidgets('creates a quick note, clears the field and opens it on demand', (
    tester,
  ) async {
    final database = AppDatabase(NativeDatabase.memory());
    addTearDown(database.close);
    final container = await _pumpHome(
      tester,
      database: database,
      captureService: _plainCaptureService(database),
    );
    final field = find.byKey(const ValueKey('home-quick-note-field'));
    await tester.enterText(field, 'Lembrar de comprar pão');
    await tester.pump();
    await tester.tap(find.byKey(const ValueKey('home-quick-note-save')));
    await tester.pumpAndSettle();

    final notes = await database.allNotes();
    final created = notes.singleWhere(
      (note) => note.title == 'Lembrar de comprar pão',
    );
    expect(created.plainText, contains('Lembrar de comprar pão'));
    expect(tester.widget<TextField>(field).controller?.text, isEmpty);
    expect(find.text('Nota rápida criada.'), findsOneWidget);
    expect(find.text('Abrir'), findsOneWidget);
    expect(container.read(homeVisibleProvider), isTrue);

    await tester.tap(find.text('Abrir'));
    await tester.pumpAndSettle();
    expect(container.read(homeVisibleProvider), isFalse);
    expect(container.read(selectedNoteIdProvider), created.id);
    expect(find.byKey(ValueKey('home-recent-${created.id}')), findsOneWidget);

    await _finish(tester);
  });

  testWidgets('Ctrl+Enter saves a quick note as well', (tester) async {
    final database = AppDatabase(NativeDatabase.memory());
    addTearDown(database.close);
    await _pumpHome(
      tester,
      database: database,
      captureService: _plainCaptureService(database),
    );
    final field = find.byKey(const ValueKey('home-quick-note-field'));
    await tester.enterText(field, 'Atalho de teclado');
    await tester.pump();
    await tester.sendKeyDownEvent(LogicalKeyboardKey.controlLeft);
    await tester.sendKeyEvent(LogicalKeyboardKey.enter);
    await tester.sendKeyUpEvent(LogicalKeyboardKey.controlLeft);
    await tester.pumpAndSettle();

    final notes = await database.allNotes();
    expect(notes.any((note) => note.title == 'Atalho de teclado'), isTrue);
    await _finish(tester);
  });

  testWidgets('keeps the typed quick note when saving fails', (tester) async {
    final database = AppDatabase(NativeDatabase.memory());
    addTearDown(database.close);
    final failing = _FailingCaptureService(
      database,
      WebClipperService(
        client: MockClient((_) async => http.Response('', 500)),
        htmlService: const HtmlService(),
      ),
    );
    await _pumpHome(tester, database: database, captureService: failing);
    final field = find.byKey(const ValueKey('home-quick-note-field'));
    await tester.enterText(field, 'Não pode sumir');
    await tester.pump();
    await tester.tap(find.byKey(const ValueKey('home-quick-note-save')));
    await tester.pumpAndSettle();

    expect(find.text('Não foi possível salvar a nota rápida.'), findsOneWidget);
    expect(tester.widget<TextField>(field).controller?.text, 'Não pode sumir');
    expect(
      (await database.allNotes()).any((note) => note.title == 'Não pode sumir'),
      isFalse,
    );
    await _finish(tester);
  });

  testWidgets('shows open tasks, reminders and updates them in place', (
    tester,
  ) async {
    final database = AppDatabase(NativeDatabase.memory());
    addTearDown(database.close);
    final noteId = await database.createNote(
      title: 'Projeto',
      content: _delta([
        {'insert': 'Comprar pão'},
        {
          'insert': '\n',
          'attributes': {'list': 'unchecked'},
        },
        {'insert': 'Pagar conta'},
        {
          'insert': '\n',
          'attributes': {'list': 'unchecked'},
        },
        {'insert': 'Feito'},
        {
          'insert': '\n',
          'attributes': {'list': 'checked'},
        },
      ]),
    );
    final now = DateTime.now();
    final overdue = await database.createReminder(
      noteId: noteId,
      remindAt: now.subtract(const Duration(hours: 1)),
      message: 'Mensagem vencida',
    );
    final upcoming = await database.createReminder(
      noteId: noteId,
      remindAt: now.add(const Duration(days: 1)),
      message: 'Mensagem futura',
    );
    final container = await _pumpHome(tester, database: database);

    final tasksCard = find.byKey(const ValueKey('home-tasks-card'));
    expect(tasksCard, findsOneWidget);
    expect(
      find.descendant(of: tasksCard, matching: find.text('Comprar pão')),
      findsOneWidget,
    );
    expect(
      find.descendant(of: tasksCard, matching: find.text('Pagar conta')),
      findsOneWidget,
    );
    expect(
      find.descendant(of: tasksCard, matching: find.text('Feito')),
      findsNothing,
    );
    final remindersCard = find.byKey(const ValueKey('home-reminders-card'));
    expect(remindersCard, findsOneWidget);
    expect(
      find.descendant(
        of: remindersCard,
        matching: find.textContaining('Vencido'),
      ),
      findsOneWidget,
    );
    expect(
      find.descendant(
        of: remindersCard,
        matching: find.textContaining('Mensagem vencida'),
      ),
      findsOneWidget,
    );
    expect(
      find.descendant(
        of: remindersCard,
        matching: find.textContaining('Mensagem futura'),
      ),
      findsOneWidget,
    );
    expect(find.text('Projeto'), findsWidgets);
    expect(
      find.descendant(
        of: find.byKey(const ValueKey('home-stat-backup')),
        matching: find.text('Somente local'),
      ),
      findsOneWidget,
    );

    final checkbox = find.byKey(ValueKey('home-task-checkbox-$noteId-0'));
    expect(checkbox, findsOneWidget);
    await tester.tap(checkbox);
    await tester.pumpAndSettle();
    final updated = (await database.getNote(noteId))!;
    final lines = parseChecklistLines(updated.content);
    expect(lines.map((line) => line.checked), [true, false, true]);
    expect(find.byKey(ValueKey('home-task-$noteId-0')), findsNothing);
    expect(find.byKey(ValueKey('home-task-$noteId-1')), findsOneWidget);

    final overdueRow = find.byKey(ValueKey('home-reminder-${overdue.id}'));
    await tester.tap(
      find.descendant(of: overdueRow, matching: find.byTooltip('Concluir')),
    );
    await tester.pumpAndSettle();
    expect(find.text('Lembrete concluído.'), findsOneWidget);
    final reminders = await database.allReminders();
    expect(reminders.singleWhere((row) => row.id == overdue.id).done, isTrue);
    expect(reminders.singleWhere((row) => row.id == upcoming.id).done, isFalse);
    expect(overdueRow, findsNothing);

    // Tapping a recent note leaves home and selects it.
    await tester.ensureVisible(find.byKey(ValueKey('home-recent-$noteId')));
    await tester.tap(find.byKey(ValueKey('home-recent-$noteId')));
    await tester.pumpAndSettle();
    expect(container.read(homeVisibleProvider), isFalse);
    expect(container.read(selectedNoteIdProvider), noteId);
    await _finish(tester);
  });

  testWidgets('hides empty task and reminder sections and opens all notes', (
    tester,
  ) async {
    final database = AppDatabase(NativeDatabase.memory());
    addTearDown(database.close);
    final container = await _pumpHome(tester, database: database);
    expect(find.byKey(const ValueKey('home-tasks-card')), findsNothing);
    expect(find.byKey(const ValueKey('home-reminders-card')), findsNothing);

    await tester.tap(find.text('Todas as notas'));
    await tester.pumpAndSettle();
    expect(container.read(homeVisibleProvider), isFalse);
    expect(container.read(notesFilterProvider).view, NotesView.all);
    await _finish(tester);
  });

  testWidgets('stacks sections cleanly on a narrow phone width', (
    tester,
  ) async {
    final database = AppDatabase(NativeDatabase.memory());
    addTearDown(database.close);
    final noteId = await database.createNote(
      title: 'Nota longa para testar o layout em telas estreitas',
      content: _delta([
        {
          'insert': 'Tarefa muito comprida que deve quebrar em duas linhas sem estourar a largura da tela',
        },
        {
          'insert': '\n',
          'attributes': {'list': 'unchecked'},
        },
      ]),
    );
    await database.createReminder(
      noteId: noteId,
      remindAt: DateTime.now().add(const Duration(hours: 2)),
      message: 'Mensagem comprida para testar o layout',
    );
    await _pumpHome(tester, database: database, size: const Size(360, 800));
    expect(tester.takeException(), isNull);
    expect(find.byKey(const ValueKey('home-quick-note')), findsOneWidget);
    expect(find.byKey(const ValueKey('home-tasks-card')), findsOneWidget);
    expect(find.byKey(const ValueKey('home-reminders-card')), findsOneWidget);
    await tester.drag(
      find.byKey(const ValueKey('home-scroll')),
      const Offset(0, -600),
    );
    await tester.pumpAndSettle();
    expect(tester.takeException(), isNull);
    await _finish(tester);
  });
}
