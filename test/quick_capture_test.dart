import 'dart:convert';
import 'dart:io';

import 'package:drift/native.dart';
import 'package:flutter/material.dart';
import 'package:flutter_localizations/flutter_localizations.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:forevernote/core/app_theme.dart';
import 'package:forevernote/data/app_database.dart';
import 'package:forevernote/features/notes/quick_capture_dialog.dart';
import 'package:forevernote/providers.dart';
import 'package:forevernote/services/html_service.dart';
import 'package:forevernote/services/quick_capture_service.dart';
import 'package:forevernote/services/web_clipper_service.dart';
import 'package:go_router/go_router.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';

class _FailingCaptureService extends QuickCaptureService {
  _FailingCaptureService(super.database, super.webClipper);

  @override
  Future<int> capture({
    required String text,
    String? title,
    String? url,
    int? notebookId,
  }) async {
    throw StateError('falha na captura');
  }
}

Future<ProviderContainer> _pumpCaptureDialog(
  WidgetTester tester, {
  required AppDatabase database,
  QuickCaptureService? service,
  Size size = const Size(900, 1000),
}) async {
  tester.view.physicalSize = size;
  tester.view.devicePixelRatio = 1;
  addTearDown(tester.view.resetPhysicalSize);
  addTearDown(tester.view.resetDevicePixelRatio);
  final container = ProviderContainer(
    overrides: [
      databaseProvider.overrideWithValue(database),
      if (service != null)
        quickCaptureServiceProvider.overrideWithValue(service),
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
        home: Scaffold(
          body: Consumer(
            builder: (context, ref, _) => TextButton(
              onPressed: () => showQuickCaptureDialog(context, ref),
              child: const Text('abrir'),
            ),
          ),
        ),
      ),
    ),
  );
  await tester.tap(find.text('abrir'));
  await tester.pumpAndSettle();
  return container;
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  test('parses extension and URL-scheme capture payloads', () {
    final payload = parseQuickCaptureUri(
      Uri.parse(
        'https://app.local/?captureTitle=T%C3%ADtulo&captureUrl=https%3A%2F%2Fexample.com&captureText=Ol%C3%A1',
      ),
    );
    expect(payload?.title, 'Título');
    expect(payload?.url, 'https://example.com');
    expect(payload?.text, 'Olá');

    final scheme = parseQuickCaptureUri(
      Uri.parse('forevernote://capture?title=Nota&text=Conte%C3%BAdo'),
    );
    expect(scheme?.title, 'Nota');
    expect(scheme?.text, 'Conteúdo');
    expect(parseQuickCaptureUri(Uri.parse('https://app.local/')), isNull);
    // Generic aliases are not accepted on the web path: any link to the app
    // origin must not be able to inject a note.
    expect(
      parseQuickCaptureUri(
        Uri.parse('https://app.local/?text=injetado&title=x'),
      ),
      isNull,
    );
    // Oversized external payloads are rejected outright.
    final huge = 'a' * (maxQuickCaptureTextLength + 1);
    expect(
      parseQuickCaptureUri(Uri.parse('https://app.local/?captureText=$huge')),
      isNull,
    );
  });

  test('creates a plain text capture note', () async {
    final database = AppDatabase(NativeDatabase.memory());
    addTearDown(database.close);
    final service = QuickCaptureService(
      database,
      WebClipperService(
        client: MockClient((_) async => http.Response('', 500)),
        htmlService: const HtmlService(),
      ),
    );
    final id = await service.capture(
      title: 'Minha ideia',
      text: 'Primeira linha\nSegunda linha',
    );
    final note = await database.getNote(id);
    expect(note?.title, 'Minha ideia');
    expect(note?.plainText, contains('Primeira linha'));
    expect(note?.plainText, contains('Segunda linha'));
  });

  test('clips a URL capture and falls back to a link note', () async {
    final database = AppDatabase(NativeDatabase.memory());
    addTearDown(database.close);
    final okService = QuickCaptureService(
      database,
      WebClipperService(
        client: MockClient(
          (_) async => http.Response.bytes(
            utf8.encode(
              '<html><head><title>Página teste</title></head>'
              '<body><article><h1>Olá</h1><p>Texto da página</p></article></body></html>',
            ),
            200,
            headers: {'content-type': 'text/html; charset=utf-8'},
          ),
        ),
        htmlService: const HtmlService(),
      ),
    );
    final clippedId = await okService.capture(
      text: 'https://example.com/artigo',
    );
    final clipped = await database.getNote(clippedId);
    expect(clipped?.title, 'Página teste');
    expect(clipped?.plainText, contains('Texto da página'));

    final failService = QuickCaptureService(
      database,
      WebClipperService(
        client: MockClient((_) async => http.Response('erro', 500)),
        htmlService: const HtmlService(),
      ),
    );
    final fallbackId = await failService.capture(
      text: 'https://example.com/falha',
    );
    final fallback = await database.getNote(fallbackId);
    expect(fallback?.title, 'example.com');
    expect(fallback?.plainText, contains('https://example.com/falha'));
  });

  test('platform manifests expose share targets and browser extension', () {
    final manifest = File('android/app/src/main/AndroidManifest.xml')
        .readAsStringSync();
    expect(manifest, contains('android.intent.action.SEND'));
    expect(manifest, contains('text/plain'));
    final activity = File(
      'android/app/src/main/kotlin/com/forevernote/MainActivity.kt',
    ).readAsStringSync();
    expect(activity, contains('forevernote/share_target'));
    expect(activity, contains('onSharedText'));

    final plist = File('ios/Runner/Info.plist').readAsStringSync();
    expect(plist, contains('<string>forevernote</string>'));
    final appDelegate = File('ios/Runner/AppDelegate.swift').readAsStringSync();
    expect(appDelegate, contains('forevernote/share_target'));
    expect(appDelegate, contains('extractCaptureText'));

    final extension = jsonDecode(
      File('browser_extension/manifest.json').readAsStringSync(),
    ) as Map<String, dynamic>;
    expect(extension['manifest_version'], 3);
    expect(extension['permissions'], contains('scripting'));
    // activeTab + user gesture is enough for scripting; no persistent
    // <all_urls> host access.
    expect(extension.containsKey('host_permissions'), isFalse);
    final popup = File('browser_extension/popup.js').readAsStringSync();
    expect(popup, contains('chrome.storage.local'));
    expect(popup, isNot(contains('chrome.storage.sync')));
    expect(popup, contains('captureText'));
    expect(popup, contains('captureTitle'));
    expect(popup, contains('captureUrl'));

    final shell = File('lib/features/shell/app_shell.dart').readAsStringSync();
    expect(shell, contains('LogicalKeyboardKey.keyN'));
    expect(shell, contains('showQuickCaptureDialog'));
  });

  testWidgets('quick capture dialog creates a note', (tester) async {
    final database = AppDatabase(NativeDatabase.memory());
    addTearDown(database.close);
    final container = ProviderContainer(
      overrides: [databaseProvider.overrideWithValue(database)],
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
          home: Scaffold(
            body: Consumer(
              builder: (context, ref, _) => TextButton(
                onPressed: () => showQuickCaptureDialog(context, ref),
                child: const Text('abrir'),
              ),
            ),
          ),
        ),
      ),
    );
    await tester.tap(find.text('abrir'));
    await tester.pumpAndSettle();
    await tester.enterText(
      find.byKey(const ValueKey('quick-capture-title')),
      'Captura teste',
    );
    await tester.enterText(
      find.byKey(const ValueKey('quick-capture-text')),
      'Conteúdo capturado',
    );
    await tester.tap(find.text('Capturar'));
    await tester.pumpAndSettle();

    final notes = await database.allNotes();
    final captured = notes.singleWhere((note) => note.title == 'Captura teste');
    expect(captured.plainText, contains('Conteúdo capturado'));
    expect(container.read(selectedNoteIdProvider), captured.id);

    await tester.pumpWidget(const SizedBox.shrink());
    await tester.pump(const Duration(milliseconds: 10));
  });

  testWidgets('quick capture validates text and respects selected notebook', (
    tester,
  ) async {
    final database = AppDatabase(NativeDatabase.memory());
    addTearDown(database.close);
    final notebookId = await database.createNotebook('Ideias');
    final container = await _pumpCaptureDialog(tester, database: database);

    await tester.tap(find.text('Capturar'));
    await tester.pump();
    expect(find.text('Digite ou cole um texto.'), findsOneWidget);

    await tester.tap(find.text('Sem caderno'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Ideias').last);
    await tester.pumpAndSettle();
    await tester.enterText(
      find.byKey(const ValueKey('quick-capture-text')),
      'Guardar nesta pasta',
    );
    await tester.tap(find.text('Capturar'));
    await tester.pumpAndSettle();

    final notes = await database.allNotes();
    final note = notes.singleWhere(
      (item) => item.plainText.contains('Guardar nesta pasta'),
    );
    expect(note.notebookId, notebookId);
    expect(container.read(selectedNoteIdProvider), note.id);
    expect(find.text('Captura rápida'), findsNothing);

    await tester.pumpWidget(const SizedBox.shrink());
    await tester.pump(const Duration(milliseconds: 10));
  });

  testWidgets('quick capture shows failure error and can be cancelled', (
    tester,
  ) async {
    final database = AppDatabase(NativeDatabase.memory());
    addTearDown(database.close);
    final service = _FailingCaptureService(
      database,
      WebClipperService(
        client: MockClient((_) async => http.Response('', 500)),
        htmlService: const HtmlService(),
      ),
    );
    await _pumpCaptureDialog(tester, database: database, service: service);
    await tester.enterText(
      find.byKey(const ValueKey('quick-capture-text')),
      'vai falhar',
    );
    await tester.tap(find.text('Capturar'));
    await tester.pumpAndSettle();
    expect(find.textContaining('Não foi possível capturar:'), findsOneWidget);
    expect(find.byType(AlertDialog), findsOneWidget);

    await tester.tap(find.text('Cancelar'));
    await tester.pumpAndSettle();
    expect(find.byType(AlertDialog), findsNothing);

    await tester.pumpWidget(const SizedBox.shrink());
    await tester.pump(const Duration(milliseconds: 10));
  });

  testWidgets('quick capture navigates to the created note on narrow screens', (
    tester,
  ) async {
    final database = AppDatabase(NativeDatabase.memory());
    addTearDown(database.close);
    tester.view.physicalSize = const Size(600, 900);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    final router = GoRouter(
      initialLocation: '/',
      routes: [
        GoRoute(
          path: '/',
          builder: (context, state) => Scaffold(
            body: Consumer(
              builder: (context, ref, _) => TextButton(
                onPressed: () => showQuickCaptureDialog(context, ref),
                child: const Text('abrir'),
              ),
            ),
          ),
        ),
        GoRoute(
          path: '/note/:id',
          builder: (context, state) =>
              Scaffold(body: Text('nota ${state.pathParameters['id']}')),
        ),
      ],
    );
    addTearDown(router.dispose);
    await tester.pumpWidget(
      ProviderScope(
        overrides: [databaseProvider.overrideWithValue(database)],
        child: MaterialApp.router(
          theme: AppTheme.light(),
          locale: const Locale('pt', 'BR'),
          supportedLocales: const [Locale('pt', 'BR'), Locale('en', 'US')],
          localizationsDelegates: const [
            GlobalMaterialLocalizations.delegate,
            GlobalCupertinoLocalizations.delegate,
            GlobalWidgetsLocalizations.delegate,
          ],
          routerConfig: router,
        ),
      ),
    );
    await tester.tap(find.text('abrir'));
    await tester.pumpAndSettle();
    await tester.enterText(
      find.byKey(const ValueKey('quick-capture-text')),
      'Nota estreita',
    );
    await tester.tap(find.text('Capturar'));
    await tester.pumpAndSettle();

    final note = (await database.allNotes()).singleWhere(
      (item) => item.plainText.contains('Nota estreita'),
    );
    expect(find.text('nota ${note.id}'), findsOneWidget);

    await tester.pumpWidget(const SizedBox.shrink());
    await tester.pump(const Duration(milliseconds: 10));
  });
}
