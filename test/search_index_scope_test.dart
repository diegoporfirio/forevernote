import 'dart:convert';

import 'package:drift/drift.dart';
import 'package:drift/native.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:forevernote/core/app_theme.dart';
import 'package:forevernote/data/app_database.dart';
import 'package:forevernote/features/search/search_index_scope.dart';
import 'package:forevernote/providers.dart';
import 'package:forevernote/services/search/attachment_text_extractor.dart';
import 'package:forevernote/services/search/search_index_service.dart';

class _UnlockedVaultController extends VaultController {
  @override
  VaultState build() => const VaultState(status: VaultStatus.unlocked);
}

class _CountingExtractor implements AttachmentExtractor {
  _CountingExtractor(this.text);

  String text;
  int calls = 0;

  @override
  Future<AttachmentExtraction> extract(Attachment attachment) async {
    calls++;
    return AttachmentExtraction(text: text, status: 'done', source: 'fake');
  }

  @override
  Future<AttachmentExtraction> extractImage(Uint8List imageBytes) async {
    calls++;
    return AttachmentExtraction(text: text, status: 'done', source: 'ocr');
  }
}

void main() {
  testWidgets(
    'automatically indexes newly created notes, cached lazy blobs, and search queries',
    (tester) async {
      final database = AppDatabase(NativeDatabase.memory());
      final extractor = _CountingExtractor('fatura energia');
      final service = SearchIndexService(
        database: database,
        extractor: extractor,
      );
      addTearDown(() => tester.runAsync(database.close));

      await tester.pumpWidget(
        ProviderScope(
          overrides: [
            databaseProvider.overrideWithValue(database),
            vaultControllerProvider.overrideWith(_UnlockedVaultController.new),
            searchIndexServiceProvider.overrideWithValue(service),
          ],
          child: MaterialApp(
            theme: AppTheme.light(),
            home: const SearchIndexScope(
              debounce: Duration(milliseconds: 50),
              child: SizedBox.shrink(),
            ),
          ),
        ),
      );
      await tester.pump();
      await tester.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 80)),
      );

      // 1. Creating a note with an inline image triggers debounced indexing.
      await tester.runAsync(() async {
        await database.createNote(
          title: 'Conta',
          content: jsonEncode([
            {
              'insert': {'image': 'data:image/png;base64,AQID'},
            },
            {'insert': '\n'},
          ]),
        );
      });
      await tester.pump(const Duration(milliseconds: 80));
      await tester.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 100)),
      );
      expect(extractor.calls, 1);
      final matches = await tester.runAsync(
        () => database.watchNotes(query: 'energia').first,
      );
      expect(matches, hasLength(1));

      // 2. A lazy attachment downloaded later via cacheAttachmentBytes triggers
      // automatic indexing without manual reindex.
      extractor.text = 'contrato assinado';
      await tester.runAsync(() async {
        final noteId = await database.createNote(
          title: 'Anexo remoto',
          content: '[{"insert":"doc\\n"}]',
        );
        await database
            .into(database.attachments)
            .insert(
              AttachmentsCompanion.insert(
                id: 'lazy-att-scope',
                noteId: noteId,
                name: 'contrato.pdf',
                mimeType: 'application/pdf',
                size: 4,
                sha256: '1' * 64,
                bytes: Uint8List(0),
                cached: const Value(false),
              ),
            );
      });
      await tester.pump(const Duration(milliseconds: 80));
      await tester.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 80)),
      );
      expect(extractor.calls, 1);

      await tester.runAsync(
        () => database.cacheAttachmentBytes(
          'lazy-att-scope',
          Uint8List.fromList([1, 2, 3, 4]),
        ),
      );
      await tester.pump(const Duration(milliseconds: 80));
      await tester.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 100)),
      );
      expect(extractor.calls, 2);
      final pdfRow = await tester.runAsync(
        () => database.getAttachmentText('lazy-att-scope'),
      );
      expect(pdfRow?.status, 'done');
      expect(pdfRow?.content, 'contrato assinado');
    },
  );

  testWidgets('defers indexing during long operations and runs after', (
    tester,
  ) async {
    final database = AppDatabase(NativeDatabase.memory());
    final extractor = _CountingExtractor('texto adiado');
    final service = SearchIndexService(
      database: database,
      extractor: extractor,
    );
    addTearDown(() => tester.runAsync(database.close));

    await tester.pumpWidget(
      ProviderScope(
        overrides: [
          databaseProvider.overrideWithValue(database),
          vaultControllerProvider.overrideWith(_UnlockedVaultController.new),
          searchIndexServiceProvider.overrideWithValue(service),
        ],
        child: MaterialApp(
          theme: AppTheme.light(),
          home: const SearchIndexScope(
            debounce: Duration(milliseconds: 40),
            child: SizedBox.shrink(),
          ),
        ),
      ),
    );
    await tester.pump();
    await tester.runAsync(
      () => Future<void>.delayed(const Duration(milliseconds: 60)),
    );

    final container = ProviderScope.containerOf(
      tester.element(find.byType(SearchIndexScope)),
    );
    container.read(operationInProgressProvider.notifier).set(true);
    await tester.pump();

    await tester.runAsync(() async {
      final noteId = await database.createNote(
        title: 'Durante sync',
        content: '[{"insert":"ok\\n"}]',
      );
      await database.insertAttachment(
        AttachmentsCompanion.insert(
          id: 'deferred-att',
          noteId: noteId,
          name: 'doc.pdf',
          mimeType: 'application/pdf',
          size: 3,
          sha256: '2' * 64,
          bytes: Uint8List.fromList([1, 2, 3]),
        ),
      );
    });
    await tester.pump(const Duration(milliseconds: 80));
    await tester.runAsync(
      () => Future<void>.delayed(const Duration(milliseconds: 60)),
    );
    expect(extractor.calls, 0);

    container.read(operationInProgressProvider.notifier).set(false);
    await tester.pump();
    await tester.runAsync(
      () => Future<void>.delayed(const Duration(milliseconds: 100)),
    );
    expect(extractor.calls, 1);
    final row = await tester.runAsync(
      () => database.getAttachmentText('deferred-att'),
    );
    expect(row?.status, 'done');
  });

  testWidgets('retries transient failures on app resume', (tester) async {
    final database = AppDatabase(NativeDatabase.memory());
    var failFirst = true;
    final extractor = _FlakyScopeExtractor(() {
      if (failFirst) {
        failFirst = false;
        return const AttachmentExtraction(
          text: '',
          status: 'failed',
          source: 'ocr',
        );
      }
      return const AttachmentExtraction(
        text: 'texto apos resume',
        status: 'done',
        source: 'ocr',
      );
    });
    final service = SearchIndexService(
      database: database,
      extractor: extractor,
    );
    addTearDown(() async {
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
      await tester.runAsync(database.close);
    });

    await tester.runAsync(() async {
      final noteId = await database.createNote(
        title: 'Resume retry',
        content: '[{"insert":"ok\\n"}]',
      );
      await database.insertAttachment(
        AttachmentsCompanion.insert(
          id: 'resume-img',
          noteId: noteId,
          name: 'foto.png',
          mimeType: 'image/png',
          size: 3,
          sha256: '3' * 64,
          bytes: Uint8List.fromList([1, 2, 3]),
        ),
      );
    });

    await tester.pumpWidget(
      ProviderScope(
        overrides: [
          databaseProvider.overrideWithValue(database),
          vaultControllerProvider.overrideWith(_UnlockedVaultController.new),
          searchIndexServiceProvider.overrideWithValue(service),
        ],
        child: MaterialApp(
          theme: AppTheme.light(),
          home: const SearchIndexScope(
            debounce: Duration(milliseconds: 40),
            retryCooldown: Duration.zero,
            child: SizedBox.shrink(),
          ),
        ),
      ),
    );
    await tester.pump();
    await tester.runAsync(
      () => Future<void>.delayed(const Duration(milliseconds: 100)),
    );
    expect(
      (await tester.runAsync(() => database.getAttachmentText('resume-img')))
          ?.status,
      'failed',
    );

    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.inactive);
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
    await tester.pump();
    await tester.runAsync(
      () => Future<void>.delayed(const Duration(milliseconds: 100)),
    );
    final recovered = await tester.runAsync(
      () => database.getAttachmentText('resume-img'),
    );
    expect(recovered?.status, 'done');
    expect(recovered?.content, 'texto apos resume');
  });
}

class _FlakyScopeExtractor implements AttachmentExtractor {
  _FlakyScopeExtractor(this._next);

  final AttachmentExtraction Function() _next;

  @override
  Future<AttachmentExtraction> extract(Attachment attachment) async => _next();

  @override
  Future<AttachmentExtraction> extractImage(Uint8List imageBytes) async =>
      _next();
}
