import 'package:drift/native.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:forevernote/data/app_database.dart';
import 'package:forevernote/main.dart';

void main() {
  testWidgets('error screen offers retry and opens the database again', (
    tester,
  ) async {
    var attempts = 0;
    await tester.pumpWidget(
      ForeverNoteBootstrap(
        openDatabase: () async {
          attempts++;
          throw StateError('database unavailable');
        },
      ),
    );
    await tester.pumpAndSettle();

    expect(attempts, 1);
    expect(find.text('Could not open the local vault.'), findsOneWidget);
    expect(find.text('Try again'), findsOneWidget);
    expect(find.text('Recreate local database'), findsOneWidget);

    await tester.tap(find.text('Try again'));
    await tester.pumpAndSettle();

    expect(attempts, 2);
    expect(find.text('Try again'), findsOneWidget);
    expect(find.byType(CircularProgressIndicator), findsNothing);
  });

  testWidgets('error screen can archive and recreate the local database', (
    tester,
  ) async {
    var attempts = 0;
    var resetCalls = 0;
    AppDatabase? opened;
    addTearDown(() async => opened?.close());

    await tester.pumpWidget(
      ForeverNoteBootstrap(
        openDatabase: () async {
          attempts++;
          if (attempts == 1) {
            throw StateError(
              'A chave do banco local não foi encontrada e já existe um banco criptografado. Restaure um backup (.fnec) para continuar.',
            );
          }
          opened = AppDatabase(NativeDatabase.memory());
          return opened!;
        },
        resetDatabase: () async {
          resetCalls++;
          return '/tmp/forevernote.sqlite.recovery';
        },
      ),
    );
    await tester.pumpAndSettle();

    expect(attempts, 1);
    expect(
      find.textContaining('local database key was not found'),
      findsOneWidget,
    );

    await tester.tap(find.text('Recreate local database'));
    await tester.pumpAndSettle();
    expect(find.text('Recreate local database?'), findsOneWidget);

    await tester.tap(
      find.widgetWithText(FilledButton, 'Recreate local database'),
    );
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 200));

    expect(resetCalls, 1);
    expect(attempts, 2);
    expect(find.text('Could not open the local vault.'), findsNothing);
  });

  test(
    'safeDatabaseErrorSummary exposes safe causes without leaking SQL/keys',
    () {
      expect(
        safeDatabaseErrorSummary(
          StateError(
            'Não foi possível ler a chave do banco local no armazenamento seguro: PlatformException(-34018, err)',
          ),
        ),
        contains('-34018'),
      );
      expect(
        safeDatabaseErrorSummary(StateError('PRAGMA key = "x\'deadbeef\'"')),
        isNull,
      );
    },
  );
}
