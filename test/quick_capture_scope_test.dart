import 'package:drift/native.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_localizations/flutter_localizations.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:forevernote/core/app_theme.dart';
import 'package:forevernote/data/app_database.dart';
import 'package:forevernote/features/notes/quick_capture_scope.dart';
import 'package:forevernote/l10n/app_strings.dart';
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
    throw StateError('captura falhou');
  }
}

void _mockSharedText(String? initial) {
  final messenger =
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
  messenger.setMockMethodCallHandler(ShareTargetBridge.channel, (call) async {
    if (call.method == 'getSharedText') {
      return initial;
    }
    return null;
  });
  addTearDown(
    () => messenger.setMockMethodCallHandler(ShareTargetBridge.channel, null),
  );
}

Future<void> _sendSharedText(String text) async {
  await TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
      .handlePlatformMessage(
        ShareTargetBridge.channel.name,
        const StandardMethodCodec().encodeMethodCall(
          MethodCall('onSharedText', text),
        ),
        (_) {},
      );
}

Future<GoRouter> _pumpScope(
  WidgetTester tester, {
  required ProviderContainer container,
  Size size = const Size(900, 900),
}) async {
  tester.view.physicalSize = size;
  tester.view.devicePixelRatio = 1;
  addTearDown(tester.view.resetPhysicalSize);
  addTearDown(tester.view.resetDevicePixelRatio);
  final router = GoRouter(
    initialLocation: '/',
    routes: [
      GoRoute(
        path: '/',
        builder: (context, state) =>
            const QuickCaptureScope(child: Scaffold(body: Text('início'))),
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
    UncontrolledProviderScope(
      container: container,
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
  return router;
}

Future<void> _settleCapture(WidgetTester tester) async {
  for (var attempt = 0; attempt < 10; attempt++) {
    await tester.pump(const Duration(milliseconds: 20));
  }
  await tester.pumpAndSettle();
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  setUp(() => AppStrings.updateLocale(const Locale('pt', 'BR')));
  tearDown(() => AppStrings.updateLocale(const Locale('en', 'US')));

  testWidgets('captures initial shared text and live share intents', (
    tester,
  ) async {
    _mockSharedText('Texto compartilhado XYZ');
    final database = AppDatabase(NativeDatabase.memory());
    addTearDown(database.close);
    final container = ProviderContainer(
      overrides: [databaseProvider.overrideWithValue(database)],
    );
    addTearDown(container.dispose);
    await _pumpScope(tester, container: container);
    await _settleCapture(tester);

    var notes = await database.allNotes();
    final first = notes.singleWhere(
      (note) => note.plainText.contains('Texto compartilhado XYZ'),
    );
    expect(first.title, 'Texto compartilhado XYZ');
    expect(container.read(selectedNoteIdProvider), first.id);
    expect(find.text('Captura rápida criada.'), findsOneWidget);

    await _sendSharedText('Segundo texto compartilhado XYZ');
    await _settleCapture(tester);
    notes = await database.allNotes();
    final second = notes.singleWhere(
      (note) => note.plainText.contains('Segundo texto compartilhado XYZ'),
    );
    expect(second.id, isNot(first.id));
    expect(container.read(selectedNoteIdProvider), second.id);

    await tester.pumpWidget(const SizedBox.shrink());
    await tester.pump(const Duration(milliseconds: 20));
  });

  testWidgets('ignores absent share payload and navigates on narrow screens', (
    tester,
  ) async {
    _mockSharedText(null);
    final database = AppDatabase(NativeDatabase.memory());
    addTearDown(database.close);
    final container = ProviderContainer(
      overrides: [databaseProvider.overrideWithValue(database)],
    );
    addTearDown(container.dispose);
    await _pumpScope(tester, container: container);
    await _settleCapture(tester);
    expect(
      (await database.allNotes()).every(
        (note) => !note.plainText.contains('Texto compartilhado'),
      ),
      isTrue,
    );

    // New scope with a pending narrow-screen share navigates to the note.
    final narrow = ProviderContainer(
      overrides: [databaseProvider.overrideWithValue(database)],
    );
    addTearDown(narrow.dispose);
    await tester.pumpWidget(const SizedBox.shrink());
    await tester.pump(const Duration(milliseconds: 20));
    // Re-install the mocked channel after disposing the previous scope.
    _mockSharedText('Captura estreita XYZ');
    await _pumpScope(tester, container: narrow, size: const Size(600, 900));
    await _settleCapture(tester);

    final note = (await database.allNotes()).singleWhere(
      (item) => item.plainText.contains('Captura estreita XYZ'),
    );
    expect(find.text('nota ${note.id}'), findsOneWidget);
    expect(narrow.read(selectedNoteIdProvider), note.id);

    await tester.pumpWidget(const SizedBox.shrink());
    await tester.pump(const Duration(milliseconds: 20));
  });

  testWidgets('shows a snack when quick capture fails', (tester) async {
    _mockSharedText('vai falhar');
    final database = AppDatabase(NativeDatabase.memory());
    addTearDown(database.close);
    final service = _FailingCaptureService(
      database,
      WebClipperService(
        client: MockClient((_) async => http.Response('', 500)),
        htmlService: const HtmlService(),
      ),
    );
    final container = ProviderContainer(
      overrides: [
        databaseProvider.overrideWithValue(database),
        quickCaptureServiceProvider.overrideWithValue(service),
      ],
    );
    addTearDown(container.dispose);
    await _pumpScope(tester, container: container);
    await _settleCapture(tester);

    expect(find.text('Não foi possível criar a captura.'), findsOneWidget);
    expect(
      (await database.allNotes()).any(
        (note) => note.title.contains('vai falhar'),
      ),
      isFalse,
    );

    await tester.pumpWidget(const SizedBox.shrink());
    await tester.pump(const Duration(milliseconds: 20));
  });
}
