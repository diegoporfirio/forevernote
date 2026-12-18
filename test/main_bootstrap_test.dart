import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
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

    await tester.tap(find.text('Try again'));
    await tester.pumpAndSettle();

    expect(attempts, 2);
    expect(find.text('Try again'), findsOneWidget);
    expect(find.byType(CircularProgressIndicator), findsNothing);
  });
}
