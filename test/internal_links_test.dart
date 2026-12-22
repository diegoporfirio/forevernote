import 'dart:convert';

import 'package:drift/native.dart';
import 'package:flutter/material.dart';
import 'package:flutter_localizations/flutter_localizations.dart';
import 'package:flutter_quill/flutter_quill.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:forevernote/core/app_theme.dart';
import 'package:forevernote/core/internal_links.dart';
import 'package:forevernote/data/app_database.dart';
import 'package:forevernote/features/notes/note_editor.dart';
import 'package:forevernote/providers.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  test('annotates matching wiki links and strips them before saving', () {
    final delta = jsonEncode([
      {'insert': 'Veja '},
      {
        'insert': '[[Destino]]',
        'attributes': {'bold': true},
      },
      {'insert': ' e [[Inexistente]].\n'},
    ]);
    final annotated = annotateInternalLinks(
      delta,
      (title) => title == 'Destino' ? 42 : null,
    );
    final ops = jsonDecode(annotated) as List;
    final linked = ops.firstWhere(
      (op) => op is Map && op['insert'] == '[[Destino]]',
    ) as Map;
    expect((linked['attributes'] as Map)['link'], internalLinkUrl(42));
    expect((linked['attributes'] as Map)['bold'], isTrue);
    final plain = ops.firstWhere(
      (op) => op is Map && op['insert'] == ' e [[Inexistente]].\n',
    );
    expect(plain, isNotNull);
    expect(internalLinkNoteId(internalLinkUrl(42)), 42);
    expect(internalLinkNoteId('https://example.com'), isNull);

    final stripped = stripInternalLinks(annotated);
    final strippedOps = jsonDecode(stripped) as List;
    expect(
      strippedOps.any(
        (op) => op is Map && (op['attributes'] as Map?)?['link'] != null,
      ),
      isFalse,
    );
    expect(
      strippedOps.any((op) => op is Map && op['insert'] == '[[Destino]]'),
      isTrue,
    );
  });

  test('backlinks query finds active note mentions', () async {
    final database = AppDatabase(NativeDatabase.memory());
    addTearDown(database.close);
    final target = await database.createNote(
      title: 'Destino',
      content: '[{"insert":"nota destino\\n"}]',
    );
    final source = await database.createNote(
      title: 'Fonte',
      content: '[{"insert":"Veja [[Destino]] agora\\n"}]',
    );
    final trashed = await database.createNote(
      title: 'Lixeira',
      content: '[{"insert":"[[Destino]]\\n"}]',
    );
    await database.setTrashed(trashed, true);
    final backlinks = await database
        .watchBacklinks('Destino', excludeNoteId: target)
        .first;
    expect(backlinks.map((note) => note.id), [source]);
    expect(
      await database.watchBacklinks('Destino', excludeNoteId: source).first,
      isEmpty,
    );
  });

  testWidgets('editor annotates wiki links and shows backlinks', (
    tester,
  ) async {
    final database = AppDatabase(NativeDatabase.memory());
    addTearDown(database.close);
    final target = await database.createNote(
      title: 'Destino',
      content: '[{"insert":"nota destino\\n"}]',
    );
    final source = await database.createNote(
      title: 'Fonte',
      content: '[{"insert":"Veja [[Destino]] agora\\n"}]',
    );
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
            FlutterQuillLocalizations.delegate,
          ],
          home: NoteEditorPage(noteId: source),
        ),
      ),
    );
    await tester.pumpAndSettle();

    final editor = tester.widget<QuillEditor>(find.byType(QuillEditor));
    final ops = editor.controller.document.toDelta().toJson();
    final linked = ops.where(
      (op) =>
          op['insert'] is String &&
          (op['insert'] as String).contains('[[Destino]]') &&
          op['attributes'] is Map &&
          (op['attributes'] as Map)['link'] == internalLinkUrl(target),
    );
    expect(linked, isNotEmpty);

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
            FlutterQuillLocalizations.delegate,
          ],
          home: NoteEditorPage(noteId: target),
        ),
      ),
    );
    await tester.pumpAndSettle();
    expect(find.text('Mencionada em:'), findsOneWidget);
    expect(find.text('Fonte'), findsOneWidget);

    await tester.pumpWidget(const SizedBox.shrink());
    await tester.pump(const Duration(milliseconds: 50));
  });

  testWidgets('resolving a conflict works when the note has wiki links', (
    tester,
  ) async {
    final database = AppDatabase(NativeDatabase.memory());
    addTearDown(database.close);
    await database.createNote(
      title: 'Destino',
      content: '[{"insert":"nota destino\\n"}]',
    );
    final source = await database.createNote(
      title: 'Fonte',
      content: '[{"insert":"Veja [[Destino]] agora\\n"}]',
    );
    await database.recordNoteConflict(
      noteId: source,
      localTitle: 'Fonte',
      localContent: '[{"insert":"local\\n"}]',
      remoteTitle: 'Fonte',
      remoteContent: '[{"insert":"remoto\\n"}]',
    );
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
            FlutterQuillLocalizations.delegate,
          ],
          home: NoteEditorPage(noteId: source),
        ),
      ),
    );
    await tester.pumpAndSettle();
    expect(find.text('Manter atual'), findsOneWidget);

    await tester.tap(find.text('Manter atual'));
    await tester.pumpAndSettle();

    expect(await database.unresolvedConflictCount(), 0);
    expect(find.text('Conflito de sincronização'), findsNothing);

    await tester.pumpWidget(const SizedBox.shrink());
    await tester.pump(const Duration(milliseconds: 50));
  });
}
