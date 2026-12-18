import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_localizations/flutter_localizations.dart';
import 'package:flutter_quill/flutter_quill.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:forevernote/core/app_theme.dart';
import 'package:forevernote/features/notes/note_search_bar.dart';

Future<void> _pumpSearch(
  WidgetTester tester, {
  required QuillController controller,
  required VoidCallback onClose,
  double width = 420,
}) async {
  await tester.pumpWidget(
    MaterialApp(
      theme: AppTheme.light(),
      locale: const Locale('pt', 'BR'),
      supportedLocales: const [Locale('pt', 'BR')],
      localizationsDelegates: const [
        GlobalMaterialLocalizations.delegate,
        GlobalCupertinoLocalizations.delegate,
        GlobalWidgetsLocalizations.delegate,
        FlutterQuillLocalizations.delegate,
      ],
      home: Scaffold(
        body: Column(
          children: [
            SizedBox(
              width: width,
              child: NoteSearchBar(controller: controller, onClose: onClose),
            ),
          ],
        ),
      ),
    ),
  );
  await tester.pump();
}

QuillController _controller(String text) {
  final document = Document()..insert(0, text);
  return QuillController(
    document: document,
    selection: const TextSelection.collapsed(offset: 0),
  );
}

void main() {
  testWidgets('finds matches, navigates, and restores selection on close', (
    tester,
  ) async {
    var closed = false;
    final controller = _controller('alpha beta alpha');
    await _pumpSearch(
      tester,
      controller: controller,
      onClose: () => closed = true,
    );

    await tester.enterText(
      find.byKey(const ValueKey('note-search-field')),
      'alpha',
    );
    await tester.pump();
    expect(find.byKey(const ValueKey('note-search-count')), findsOneWidget);
    expect(find.text('1/2'), findsOneWidget);
    expect(controller.selection.baseOffset, 0);
    expect(controller.selection.extentOffset, 5);

    await tester.tap(find.byKey(const ValueKey('note-search-next')));
    await tester.pump();
    expect(find.text('2/2'), findsOneWidget);
    expect(controller.selection.baseOffset, 11);
    expect(controller.selection.extentOffset, 16);

    await tester.tap(find.byKey(const ValueKey('note-search-next')));
    await tester.pump();
    expect(find.text('1/2'), findsOneWidget);
    expect(controller.selection.baseOffset, 0);

    await tester.tap(find.byKey(const ValueKey('note-search-previous')));
    await tester.pump();
    expect(find.text('2/2'), findsOneWidget);
    expect(controller.selection.baseOffset, 11);

    await tester.tap(find.byKey(const ValueKey('note-search-close')));
    await tester.pump();
    expect(closed, isTrue);
    expect(controller.selection.isCollapsed, isTrue);
    expect(controller.selection.baseOffset, 0);
  });

  testWidgets('searches case-insensitively and reports no results', (
    tester,
  ) async {
    final controller = _controller('Alpha beta ALPHA');
    await _pumpSearch(tester, controller: controller, onClose: () {});

    await tester.enterText(
      find.byKey(const ValueKey('note-search-field')),
      'alpha',
    );
    await tester.pump();
    expect(find.text('1/2'), findsOneWidget);
    expect(controller.selection.baseOffset, 0);
    expect(controller.selection.extentOffset, 5);

    await tester.enterText(
      find.byKey(const ValueKey('note-search-field')),
      'gamma',
    );
    await tester.pump();
    expect(find.text('0/0'), findsOneWidget);
    expect(controller.selection.isCollapsed, isTrue);

    final next = tester.widget<InkWell>(
      find.descendant(
        of: find.byKey(const ValueKey('note-search-next')),
        matching: find.byType(InkWell),
      ),
    );
    expect(next.onTap, isNull);
  });

  testWidgets('clears the query and keeps the field open', (tester) async {
    final controller = _controller('nota com texto');
    await _pumpSearch(tester, controller: controller, onClose: () {});

    await tester.enterText(
      find.byKey(const ValueKey('note-search-field')),
      'texto',
    );
    await tester.pump();
    expect(find.text('1/1'), findsOneWidget);
    expect(controller.selection.baseOffset, 9);

    await tester.tap(find.byKey(const ValueKey('note-search-clear')));
    await tester.pump();
    expect(find.byKey(const ValueKey('note-search-count')), findsNothing);
    expect(controller.selection.isCollapsed, isTrue);
    expect(controller.selection.baseOffset, 0);
  });

  testWidgets('updates matches when the note content changes', (tester) async {
    final controller = _controller('alpha beta');
    await _pumpSearch(tester, controller: controller, onClose: () {});

    await tester.enterText(
      find.byKey(const ValueKey('note-search-field')),
      'beta',
    );
    await tester.pump();
    expect(find.text('1/1'), findsOneWidget);

    controller.document.insert(controller.document.length - 1, ' beta');
    await tester.pump();
    expect(find.text('1/2'), findsOneWidget);
  });

  testWidgets('lay out without overflow across screen widths', (tester) async {
    for (final width in [320.0, 360.0, 600.0, 820.0]) {
      final controller = _controller('texto para pesquisa');
      await _pumpSearch(
        tester,
        controller: controller,
        onClose: () {},
        width: width,
      );
      await tester.enterText(
        find.byKey(const ValueKey('note-search-field')),
        'pesquisa',
      );
      await tester.pump();
      expect(tester.takeException(), isNull, reason: 'width=$width');
      expect(find.text('1/1'), findsOneWidget);
      controller.dispose();
    }
  });

  testWidgets('closes on Escape', (tester) async {
    var closed = false;
    final controller = _controller('texto');
    await _pumpSearch(
      tester,
      controller: controller,
      onClose: () => closed = true,
    );
    await tester.tap(find.byKey(const ValueKey('note-search-field')));
    await tester.pump();
    await tester.sendKeyEvent(LogicalKeyboardKey.escape);
    await tester.pump();
    expect(closed, isTrue);
  });
}
