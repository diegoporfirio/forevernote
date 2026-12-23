import 'package:drift/native.dart';
import 'package:flutter/material.dart';
import 'package:flutter_localizations/flutter_localizations.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:forevernote/core/app_theme.dart';
import 'package:forevernote/data/app_database.dart';
import 'package:forevernote/features/notes/web_clip_dialog.dart';
import 'package:forevernote/l10n/app_strings.dart';
import 'package:forevernote/providers.dart';
import 'package:forevernote/services/html_service.dart';
import 'package:forevernote/services/web_clipper_service.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';

class _FakeClipper extends WebClipperService {
  _FakeClipper({required this.canClip, this.page, this.error})
    : super(
        client: MockClient((_) async => http.Response('', 500)),
        htmlService: const HtmlService(),
      );

  final bool canClip;
  final ClippedPage? page;
  final Object? error;
  final List<String> clipped = [];

  @override
  bool get canClipExternalPages => canClip;

  @override
  Future<ClippedPage> clip(String rawUrl) async {
    clipped.add(rawUrl);
    final failure = error;
    if (failure != null) {
      throw failure;
    }
    return page!;
  }
}

Future<void> _pumpDialog(
  WidgetTester tester, {
  required AppDatabase database,
  required WebClipperService clipper,
}) async {
  await tester.pumpWidget(
    ProviderScope(
      overrides: [
        databaseProvider.overrideWithValue(database),
        webClipperServiceProvider.overrideWithValue(clipper),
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
            builder: (context, ref, child) => TextButton(
              onPressed: () => showWebClipDialog(context, ref),
              child: const Text('open'),
            ),
          ),
        ),
      ),
    ),
  );
  await tester.tap(find.text('open'));
  await tester.pumpAndSettle();
}

void main() {
  setUp(() => AppStrings.updateLocale(const Locale('pt', 'BR')));
  tearDown(() => AppStrings.updateLocale(const Locale('en', 'US')));

  testWidgets(
    'explains web limitation and disables clipping when unsupported',
    (tester) async {
      final database = AppDatabase(NativeDatabase.memory());
      final clipper = _FakeClipper(canClip: false);
      await _pumpDialog(tester, database: database, clipper: clipper);

      expect(find.textContaining('CORS/CSP'), findsOneWidget);
      final field = tester.widget<TextField>(find.byType(TextField));
      expect(field.enabled, isFalse);
      final button = tester.widget<FilledButton>(
        find.widgetWithText(FilledButton, 'Recortar'),
      );
      expect(button.onPressed, isNull);
      await tester.tap(find.text('Cancelar'));
      await tester.pumpAndSettle();
      expect(find.text('Recortar página da web'), findsNothing);
      await tester.pumpWidget(const SizedBox.shrink());
      await tester.pump(const Duration(milliseconds: 50));
      await tester.runAsync(database.close);
    },
  );

  testWidgets('clips a page into the selected notebook and closes', (
    tester,
  ) async {
    final database = AppDatabase(NativeDatabase.memory());
    final notebookId = await database.createNotebook('Notícias');
    final clipper = _FakeClipper(
      canClip: true,
      page: ClippedPage(
        title: 'Manchete',
        source: Uri.parse('https://example.com/post'),
        siteName: 'Example',
        deltaJson: '[{"insert":"conteúdo da página\\n"}]',
      ),
    );
    late ProviderContainer container;
    await tester.pumpWidget(
      ProviderScope(
        overrides: [
          databaseProvider.overrideWithValue(database),
          webClipperServiceProvider.overrideWithValue(clipper),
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
              builder: (context, ref, child) {
                container = ProviderScope.containerOf(context);
                return TextButton(
                  onPressed: () => showWebClipDialog(context, ref),
                  child: const Text('open'),
                );
              },
            ),
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();
    await tester.tap(find.text('open'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Sem caderno'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Notícias').last);
    await tester.pumpAndSettle();

    await tester.enterText(find.byType(TextField), 'https://example.com/post');
    await tester.tap(find.text('Recortar'));
    await tester.pumpAndSettle();

    expect(clipper.clipped, ['https://example.com/post']);
    final notes = await database.allNotes();
    final created = notes.singleWhere((note) => note.title == 'Manchete');
    expect(created.notebookId, notebookId);
    expect(created.plainText, contains('conteúdo da página'));
    expect(container.read(selectedNoteIdProvider), created.id);
    expect(find.text('Recortar página da web'), findsNothing);
    await tester.pumpWidget(const SizedBox.shrink());
    await tester.pump(const Duration(milliseconds: 50));
    await tester.runAsync(database.close);
  });

  testWidgets('shows WebClipException and generic clipping errors inline', (
    tester,
  ) async {
    final database = AppDatabase(NativeDatabase.memory());
    final clipper = _FakeClipper(
      canClip: true,
      error: const WebClipException('Falha pública de clip'),
    );
    await _pumpDialog(tester, database: database, clipper: clipper);
    await tester.enterText(find.byType(TextField), 'https://example.com/a');
    await tester.tap(find.text('Recortar'));
    await tester.pumpAndSettle();
    expect(find.text('Falha pública de clip'), findsOneWidget);
    expect(find.text('Recortar página da web'), findsOneWidget);

    await tester.pumpWidget(const SizedBox.shrink());
    await tester.pump(const Duration(milliseconds: 50));
    final generic = _FakeClipper(canClip: true, error: StateError('quebrou'));
    await _pumpDialog(tester, database: database, clipper: generic);
    await tester.enterText(find.byType(TextField), 'https://example.com/b');
    await tester.tap(find.text('Recortar'));
    await tester.pumpAndSettle();
    expect(
      find.textContaining('Não foi possível recortar a página:'),
      findsOneWidget,
    );
    await tester.pumpWidget(const SizedBox.shrink());
    await tester.pump(const Duration(milliseconds: 50));
    await tester.runAsync(database.close);
  });
}
