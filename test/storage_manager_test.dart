import 'dart:convert';
import 'dart:typed_data';

import 'package:drift/native.dart';
import 'package:flutter/material.dart';
import 'package:flutter_localizations/flutter_localizations.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:forevernote/core/app_theme.dart';
import 'package:forevernote/data/app_database.dart';
import 'package:forevernote/features/settings/storage_manager_screen.dart';
import 'package:forevernote/providers.dart';
import 'package:forevernote/services/maintenance/storage_manager.dart';
import 'package:go_router/go_router.dart';

const _tinyPng =
    'data:image/png;base64,iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAYAAAAfFcSJAAAADUlEQVR42mP8z8BQDwAEhQGAhKmMIQAAAABJRU5ErkJggg==';
const _otherPng =
    'data:image/png;base64,iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAYAAAAfFcSJAAAADUlEQVR42mNkYPhfDwAChwGA60e6kgAAAABJRU5ErkJggg==';

class _FakeStorageManager extends StorageManager {
  _FakeStorageManager(super.database, this.report);

  StorageReport report;
  Object? analyzeError;
  Object? removeError;
  Object? purgeError;
  int analyzeCalls = 0;
  final List<int> purgedDays = [];
  final List<Set<String>> removedHashes = [];

  @override
  Future<StorageReport> analyze() async {
    analyzeCalls++;
    final failure = analyzeError;
    if (failure != null) {
      // Let FutureBuilder subscribe before the asynchronous error arrives.
      await Future<void>.delayed(const Duration(milliseconds: 20));
      throw failure;
    }
    return report;
  }

  @override
  Future<int> removeOrphanMedia(StorageReport report) async {
    removedHashes.add(report.orphanMediaHashes);
    final failure = removeError;
    if (failure != null) {
      throw failure;
    }
    return report.orphanMediaHashes.length;
  }

  @override
  Future<int> purgeTrashOlderThanDays(int days) async {
    purgedDays.add(days);
    final failure = purgeError;
    if (failure != null) {
      throw failure;
    }
    return 2;
  }
}

StorageReport _report({int trash30 = 1}) => StorageReport(
  totalNoteBytes: 2048,
  totalAttachmentBytes: 512,
  totalMediaBytes: 128,
  largestNotes: const [
    StorageNoteEntry(id: 7, title: 'Nota analisada', bytes: 2048),
  ],
  largestAttachments: const [],
  duplicateAttachments: const [],
  duplicateWastedBytes: 0,
  orphanMediaHashes: const {'hash-1'},
  orphanMediaBytes: 128,
  trashTotal: 3,
  trashCandidates30Days: trash30,
  trashCandidates90Days: 0,
  cutoff30Days: DateTime(2026, 11, 1),
  cutoff90Days: DateTime(2026, 9, 1),
);

Future<void> _pumpStorageScreen(
  WidgetTester tester, {
  required AppDatabase database,
  required StorageReport report,
  StorageManager? manager,
}) async {
  tester.view.physicalSize = const Size(900, 1600);
  tester.view.devicePixelRatio = 1;
  addTearDown(tester.view.resetPhysicalSize);
  addTearDown(tester.view.resetDevicePixelRatio);
  final router = GoRouter(
    initialLocation: '/',
    routes: [
      GoRoute(
        path: '/',
        builder: (context, state) => const StorageManagerScreen(),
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
      overrides: [
        databaseProvider.overrideWithValue(database),
        storageManagerProvider.overrideWithValue(
          manager ?? _FakeStorageManager(database, report),
        ),
      ],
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
  await tester.pumpAndSettle();
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  test('analyzes storage, orphan media, duplicates, and trash purge', () async {
    final database = AppDatabase(NativeDatabase.memory());
    addTearDown(database.close);
    final now = DateTime(2026, 12, 19, 12);
    final manager = StorageManager(database, now: () => now);

    final imageNote = await database.createNote(
      title: 'Com imagem',
      content: jsonEncode([
        {'insert': 'texto\n'},
        {
          'insert': {'image': _tinyPng},
        },
        {'insert': '\n'},
      ]),
    );
    await database.updateNoteContent(imageNote, '[{"insert":"editada\\n"}]');
    final orphanHash = await database.storeMediaDataUri(_otherPng);

    final note = await database.createNote(
      title: 'Nota grande',
      content: jsonEncode([
        {'insert': 'x' * 5000},
      ]),
    );
    await database.insertAttachment(
      AttachmentsCompanion.insert(
        id: 'dup-1',
        noteId: note,
        name: 'dup1.bin',
        mimeType: 'application/octet-stream',
        size: 100,
        sha256: 'same-hash',
        bytes: Uint8List(100),
      ),
      touchNote: false,
    );
    await database.insertAttachment(
      AttachmentsCompanion.insert(
        id: 'dup-2',
        noteId: note,
        name: 'dup2.bin',
        mimeType: 'application/octet-stream',
        size: 100,
        sha256: 'same-hash',
        bytes: Uint8List(100),
      ),
      touchNote: false,
    );
    await database.insertAttachment(
      AttachmentsCompanion.insert(
        id: 'unique',
        noteId: note,
        name: 'unique.bin',
        mimeType: 'application/octet-stream',
        size: 300,
        sha256: 'other-hash',
        bytes: Uint8List(300),
      ),
      touchNote: false,
    );

    final oldTrash = await database.createNote(
      title: 'Lixeira antiga',
      content: '[{"insert":"old\\n"}]',
    );
    await database.setTrashed(oldTrash, true);
    await database.updateNoteFields(
      oldTrash,
      title: 'Lixeira antiga 2',
      updatedAt: now.subtract(const Duration(days: 40)),
      recordVersion: false,
    );
    final recentTrash = await database.createNote(
      title: 'Lixeira recente',
      content: '[{"insert":"recent\\n"}]',
    );
    await database.setTrashed(recentTrash, true);
    await database.updateNoteFields(
      recentTrash,
      title: 'Lixeira recente 2',
      updatedAt: now.subtract(const Duration(days: 5)),
      recordVersion: false,
    );

    final report = await manager.analyze();
    expect(report.totalNoteBytes, greaterThan(5000));
    expect(report.totalAttachmentBytes, 500);
    expect(report.totalMediaBytes, greaterThan(0));
    expect(report.largestNotes.first.id, note);
    expect(report.largestAttachments.first.id, 'unique');
    expect(report.duplicateAttachments, hasLength(1));
    expect(report.duplicateAttachments.single.sha256, 'same-hash');
    expect(report.duplicateAttachments.single.wastedBytes, 100);
    expect(report.orphanMediaHashes, contains(orphanHash));
    expect(report.orphanMediaBytes, greaterThan(0));
    expect(report.trashTotal, 2);
    expect(report.trashCandidates30Days, 1);
    expect(report.trashCandidates90Days, 0);

    expect(await manager.removeOrphanMedia(report), 1);
    expect(await database.mediaBlobsForHashes([orphanHash]), isEmpty);
    expect(await manager.purgeTrashOlderThanDays(30), 1);
    expect((await database.getNote(oldTrash)), isNull);
    expect((await database.getNote(recentTrash))?.isTrashed, isTrue);
  });

  testWidgets('storage manager screen shows analysis and cleans orphan media', (
    tester,
  ) async {
    final database = AppDatabase(NativeDatabase.memory());
    addTearDown(database.close);
    await database.createNote(
      title: 'Nota média',
      content: '[{"insert":"conteúdo\\n"}]',
    );
    final orphan = await database.storeMediaDataUri(_otherPng);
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
          home: const StorageManagerScreen(),
        ),
      ),
    );
    await tester.pumpAndSettle();

    expect(find.text('Gerenciador de armazenamento'), findsOneWidget);
    expect(find.text('Mídia órfã'), findsOneWidget);
    expect(find.text('Maiores notas'), findsOneWidget);
    expect(find.text('Limpar mídia órfã'), findsOneWidget);

    await tester.ensureVisible(find.text('Limpar mídia órfã'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Limpar mídia órfã'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Limpar'));
    await tester.pumpAndSettle();
    expect(await database.mediaBlobsForHashes([orphan]), isEmpty);

    await tester.pumpWidget(const SizedBox.shrink());
    await tester.pump(const Duration(milliseconds: 10));
  });

  testWidgets(
    'storage manager deletes real trash, confirms actions and opens notes',
    (tester) async {
      final database = AppDatabase(NativeDatabase.memory());
      addTearDown(database.close);
      final noteId = await database.createNote(
        title: 'Nota aberta',
        content: '[{"insert":"conteúdo\\n"}]',
      );
      final oldTrash = await database.createNote(
        title: 'Lixeira antiga',
        content: '[{"insert":"antiga\\n"}]',
      );
      await database.setTrashed(oldTrash, true);
      await database.updateNoteFields(
        oldTrash,
        title: 'Lixeira antiga 2',
        updatedAt: DateTime.now().subtract(const Duration(days: 40)),
        recordVersion: false,
      );

      tester.view.physicalSize = const Size(900, 1700);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);
      final router = GoRouter(
        initialLocation: '/',
        routes: [
          GoRoute(
            path: '/',
            builder: (context, state) => const StorageManagerScreen(),
          ),
          GoRoute(
            path: '/note/:id',
            builder: (context, state) =>
                Scaffold(body: Text('nota ${state.pathParameters['id']}')),
          ),
        ],
      );
      addTearDown(router.dispose);
      late ProviderContainer container;
      await tester.pumpWidget(
        ProviderScope(
          overrides: [databaseProvider.overrideWithValue(database)],
          child: Consumer(
            builder: (context, ref, _) {
              container = ProviderScope.containerOf(context);
              return MaterialApp.router(
                theme: AppTheme.light(),
                locale: const Locale('pt', 'BR'),
                supportedLocales: const [
                  Locale('pt', 'BR'),
                  Locale('en', 'US'),
                ],
                localizationsDelegates: const [
                  GlobalMaterialLocalizations.delegate,
                  GlobalCupertinoLocalizations.delegate,
                  GlobalWidgetsLocalizations.delegate,
                ],
                routerConfig: router,
              );
            },
          ),
        ),
      );
      await tester.pumpAndSettle();
      expect(find.textContaining('Limpar +30 dias (1)'), findsOneWidget);

      await tester.ensureVisible(find.textContaining('Limpar +30 dias (1)'));
      await tester.tap(find.textContaining('Limpar +30 dias (1)'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Cancelar'));
      await tester.pumpAndSettle();
      expect(await database.getNote(oldTrash), isNotNull);

      await tester.tap(find.textContaining('Limpar +30 dias (1)'));
      await tester.pumpAndSettle();
      await tester.tap(
        find.descendant(
          of: find.byType(AlertDialog),
          matching: find.widgetWithText(FilledButton, 'Limpar'),
        ),
      );
      await tester.pumpAndSettle();
      expect(await database.getNote(oldTrash), isNull);
      expect(find.text('1 notas removidas da lixeira.'), findsOneWidget);

      await tester.ensureVisible(find.text('Nota aberta'));
      await tester.tap(find.text('Nota aberta'));
      await tester.pumpAndSettle();
      expect(find.text('nota $noteId'), findsOneWidget);
      expect(container.read(selectedNoteIdProvider), noteId);

      await tester.pumpWidget(const SizedBox.shrink());
      await tester.pump(const Duration(milliseconds: 10));
    },
  );

  testWidgets('storage manager reports cleanup errors and retries analysis', (
    tester,
  ) async {
    final database = AppDatabase(NativeDatabase.memory());
    addTearDown(database.close);
    final manager = _FakeStorageManager(database, _report());
    await _pumpStorageScreen(
      tester,
      database: database,
      report: _report(),
      manager: manager,
    );

    manager.removeError = StateError('sem permissão');
    await tester.ensureVisible(find.text('Limpar mídia órfã'));
    await tester.tap(find.text('Limpar mídia órfã'));
    await tester.pumpAndSettle();
    await tester.tap(find.widgetWithText(FilledButton, 'Limpar'));
    await tester.pumpAndSettle();
    expect(
      find.textContaining('Não foi possível limpar a mídia órfã:'),
      findsOneWidget,
    );

    manager.purgeError = StateError('falha ao limpar');
    await tester.ensureVisible(find.textContaining('Limpar +30 dias (1)'));
    await tester.tap(find.textContaining('Limpar +30 dias (1)'));
    await tester.pumpAndSettle();
    await tester.tap(find.widgetWithText(FilledButton, 'Limpar'));
    await tester.pumpAndSettle();
    expect(
      find.textContaining('Não foi possível limpar a lixeira:'),
      findsOneWidget,
    );

    manager.analyzeError = StateError('disco indisponível');
    await tester.tap(find.byTooltip('Atualizar'));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 30));
    await tester.pumpAndSettle();
    expect(
      find.textContaining('Não foi possível analisar o armazenamento:'),
      findsOneWidget,
    );
    expect(find.textContaining('disco indisponível'), findsOneWidget);
    expect(manager.analyzeCalls, 2);

    manager.analyzeError = null;
    await tester.tap(find.byTooltip('Atualizar'));
    await tester.pumpAndSettle();
    expect(find.text('Nota analisada'), findsOneWidget);
    expect(manager.analyzeCalls, 3);

    await tester.pumpWidget(const SizedBox.shrink());
    await tester.pump(const Duration(milliseconds: 10));
  });
}
