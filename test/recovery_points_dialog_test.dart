import 'dart:convert';
import 'dart:typed_data';

import 'package:drift/native.dart';
import 'package:flutter/material.dart';
import 'package:flutter_localizations/flutter_localizations.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:forevernote/core/app_theme.dart';
import 'package:forevernote/data/app_database.dart';
import 'package:forevernote/features/settings/recovery_points_dialog.dart';
import 'package:forevernote/l10n/app_strings.dart';
import 'package:forevernote/providers.dart';
import 'package:forevernote/services/backup/recovery_point_service.dart';
import 'package:intl/date_symbol_data_local.dart';

String _delta(String text) => jsonEncode([
  {'insert': '$text\n'},
]);

Future<void> _waitForCondition(
  WidgetTester tester,
  Future<bool> Function() condition,
) async {
  var matched = false;
  await tester.runAsync(() async {
    for (var attempt = 0; attempt < 150 && !matched; attempt++) {
      matched = await condition();
      if (!matched) {
        await Future<void>.delayed(const Duration(milliseconds: 20));
      }
    }
  });
  await tester.pump();
  expect(matched, isTrue);
}

Future<void> _pumpOpener(WidgetTester tester, AppDatabase database) async {
  await tester.pumpWidget(
    ProviderScope(
      overrides: [databaseProvider.overrideWithValue(database)],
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
              onPressed: () => showRecoveryPointsDialog(context, ref),
              child: const Text('abrir'),
            ),
          ),
        ),
      ),
    ),
  );
  await tester.pump();
}

Future<void> _closeDialogTest(WidgetTester tester) async {
  await tester.pumpWidget(const SizedBox.shrink());
  await tester.pump(const Duration(milliseconds: 10));
}

void main() {
  setUpAll(() async {
    await initializeDateFormatting();
  });
  setUp(() => AppStrings.updateLocale(const Locale('pt', 'BR')));
  tearDown(() => AppStrings.updateLocale(const Locale('en', 'US')));

  testWidgets('shows the empty state when there are no recovery points', (
    tester,
  ) async {
    final database = AppDatabase(NativeDatabase.memory());
    addTearDown(database.close);

    await _pumpOpener(tester, database);
    await tester.tap(find.text('abrir'));
    await tester.pumpAndSettle();

    expect(find.text('Pontos de recuperação'), findsOneWidget);
    expect(
      find.textContaining('Ainda não há pontos de recuperação'),
      findsOneWidget,
    );
    expect(find.text('Restaurar'), findsNothing);

    await tester.tap(find.text('Fechar'));
    await tester.pumpAndSettle();
    expect(find.text('Pontos de recuperação'), findsNothing);

    await _closeDialogTest(tester);
  });

  testWidgets('renders seeded recovery points with counts and actions', (
    tester,
  ) async {
    final database = AppDatabase(NativeDatabase.memory());
    addTearDown(database.close);
    await database.addRecoveryPoint(
      reason: 'Antes de sincronizar',
      data: Uint8List.fromList([1]),
      noteCount: 3,
      attachmentCount: 2,
    );
    await database.addRecoveryPoint(
      reason: 'Antes de restaurar backup',
      data: Uint8List.fromList([2]),
      noteCount: 5,
      attachmentCount: 0,
    );

    await _pumpOpener(tester, database);
    await tester.tap(find.text('abrir'));
    await tester.pumpAndSettle();

    expect(find.text('Pontos de recuperação'), findsOneWidget);
    expect(find.text('Antes de sincronizar'), findsOneWidget);
    expect(find.text('Antes de restaurar backup'), findsOneWidget);
    expect(find.textContaining('3 nota(s), 2 anexo(s)'), findsOneWidget);
    expect(find.textContaining('5 nota(s), 0 anexo(s)'), findsOneWidget);
    expect(find.text('Restaurar'), findsNWidgets(2));
    expect(find.byTooltip('Apagar ponto'), findsNWidgets(2));

    await tester.tap(find.text('Fechar'));
    await tester.pumpAndSettle();
    expect(find.text('Pontos de recuperação'), findsNothing);

    await _closeDialogTest(tester);
  });

  testWidgets('cancelling a restore keeps the points dialog and the point', (
    tester,
  ) async {
    final database = AppDatabase(NativeDatabase.memory());
    addTearDown(database.close);
    await database.addRecoveryPoint(
      reason: 'Antes de sincronizar',
      data: Uint8List.fromList([1]),
      noteCount: 1,
      attachmentCount: 0,
    );

    await _pumpOpener(tester, database);
    await tester.tap(find.text('abrir'));
    await tester.pumpAndSettle();

    await tester.tap(find.text('Restaurar'));
    await tester.pumpAndSettle();

    expect(find.text('Restaurar este ponto?'), findsOneWidget);
    expect(find.textContaining('O estado atual será guardado'), findsOneWidget);

    await tester.tap(find.text('Cancelar'));
    await tester.pumpAndSettle();

    expect(find.text('Restaurar este ponto?'), findsNothing);
    expect(find.text('Pontos de recuperação'), findsOneWidget);
    final points = await tester.runAsync(() => database.allRecoveryPoints());
    expect(points, hasLength(1));

    await tester.tap(find.text('Fechar'));
    await tester.pumpAndSettle();

    await _closeDialogTest(tester);
  });

  testWidgets('deleting a point asks for confirmation first', (tester) async {
    final database = AppDatabase(NativeDatabase.memory());
    addTearDown(database.close);
    await database.addRecoveryPoint(
      reason: 'Ponto para apagar',
      data: Uint8List.fromList([1]),
      noteCount: 1,
      attachmentCount: 0,
    );

    await _pumpOpener(tester, database);
    await tester.tap(find.text('abrir'));
    await tester.pumpAndSettle();
    expect(find.text('Ponto para apagar'), findsOneWidget);

    await tester.tap(find.byIcon(Icons.delete_outline));
    await tester.pumpAndSettle();
    expect(find.text('Apagar ponto de recuperação?'), findsOneWidget);
    expect(find.text('Ponto para apagar'), findsOneWidget);

    await tester.tap(find.text('Cancelar'));
    await tester.pumpAndSettle();
    expect(find.text('Apagar ponto de recuperação?'), findsNothing);
    final stillThere = await tester.runAsync(
      () => database.allRecoveryPoints(),
    );
    expect(stillThere, hasLength(1));

    await tester.tap(find.byIcon(Icons.delete_outline));
    await tester.pumpAndSettle();
    await tester.tap(find.widgetWithText(FilledButton, 'Apagar'));
    await _waitForCondition(
      tester,
      () async => (await database.allRecoveryPoints()).isEmpty,
    );
    await tester.pumpAndSettle();

    expect(find.text('Ponto para apagar'), findsNothing);
    expect(
      find.textContaining('Ainda não há pontos de recuperação'),
      findsOneWidget,
    );

    await tester.tap(find.text('Fechar'));
    await tester.pumpAndSettle();

    await _closeDialogTest(tester);
  });

  testWidgets('confirming a restore brings the captured note back', (
    tester,
  ) async {
    final database = AppDatabase(NativeDatabase.memory());
    addTearDown(database.close);
    final service = RecoveryPointService(database);
    final noteId = await tester.runAsync(
      () => database.createNote(
        title: 'Nota recuperável',
        content: _delta('texto recuperável'),
      ),
    );
    expect(noteId, isNotNull);
    final point = await tester.runAsync(
      () => service.capture('Antes de sincronizar'),
    );
    expect(point, isNotNull);
    await tester.runAsync(() => database.deleteNotePermanently(noteId!));

    await _pumpOpener(tester, database);
    await tester.tap(find.text('abrir'));
    await tester.pumpAndSettle();
    expect(find.text('Antes de sincronizar'), findsOneWidget);

    await tester.tap(find.text('Restaurar'));
    await tester.pumpAndSettle();
    expect(find.text('Restaurar este ponto?'), findsOneWidget);

    await tester.tap(find.widgetWithText(FilledButton, 'Restaurar'));
    // The restore runs a database transaction started from the fake-async
    // zone: alternate fake pumps (letting its future advance) with real
    // async reads until the note is back. A plain pumpAndSettle here
    // never settles because the restore keeps scheduling frames.
    var restored = false;
    for (var attempt = 0; attempt < 100 && !restored; attempt++) {
      await tester.pump(const Duration(milliseconds: 50));
      restored =
          await tester.runAsync(() async {
            final notes = await database.allNotes();
            return notes.any((note) => note.title == 'Nota recuperável');
          }) ??
          false;
    }
    expect(restored, isTrue);
    for (
      var attempt = 0;
      attempt < 30 && find.text('Pontos de recuperação').evaluate().isNotEmpty;
      attempt++
    ) {
      await tester.pump(const Duration(milliseconds: 50));
    }

    expect(find.text('Pontos de recuperação'), findsNothing);
    expect(find.textContaining('Ponto restaurado'), findsOneWidget);
    final notes = await tester.runAsync(() => database.allNotes());
    expect(notes!.any((note) => note.title == 'Nota recuperável'), isTrue);

    await _closeDialogTest(tester);
  });
}
