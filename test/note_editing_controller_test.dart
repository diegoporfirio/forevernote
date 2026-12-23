import 'dart:async';
import 'dart:convert';

import 'package:drift/native.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:forevernote/data/app_database.dart';
import 'package:forevernote/features/notes/note_editing_controller.dart';
import 'package:forevernote/l10n/app_strings.dart';

String _delta(String text) => jsonEncode([
  {'insert': '$text\n'},
]);

class _ControllableDatabase extends AppDatabase {
  _ControllableDatabase() : super(NativeDatabase.memory());

  bool failUpdates = false;
  int updateAttempts = 0;
  Completer<void>? pauseUpdate;

  @override
  Future<void> updateNoteFields(
    int id, {
    String? title,
    String? content,
    DateTime? updatedAt,
    bool recordVersion = true,
  }) async {
    updateAttempts++;
    final pause = pauseUpdate;
    if (pause != null) {
      await pause.future;
    }
    if (failUpdates) {
      throw StateError('database unavailable');
    }
    return super.updateNoteFields(
      id,
      title: title,
      content: content,
      updatedAt: updatedAt,
      recordVersion: recordVersion,
    );
  }
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  test('debounces and persists content and title', () async {
    final database = _ControllableDatabase();
    addTearDown(database.close);
    final initialContent = _delta('inicial');
    final noteId = await database.createNote(
      title: 'Original',
      content: initialContent,
    );
    var content = initialContent;
    var title = 'Original';
    final savedAt = DateTime.utc(2026, 12, 19, 12);
    final controller = NoteEditingController(
      database: database,
      noteId: noteId,
      readContent: () => content,
      readTitle: () => title,
      saveDebounce: const Duration(milliseconds: 5),
      now: () => savedAt,
    );
    addTearDown(controller.dispose);
    controller.loadSaved(content: initialContent, title: 'Original');

    content = _delta('alterado');
    title = 'Novo título';
    controller.scheduleSave();
    await Future<void>.delayed(const Duration(milliseconds: 30));

    expect(controller.editorDiffersFromSaved(), isFalse);
    expect(controller.savedAt, savedAt);
    expect(controller.saving, isFalse);
    expect(controller.saveError, isNull);
    final persisted = await database.getNote(noteId);
    expect(persisted?.title, 'Novo título');
    expect(persisted?.content, _delta('alterado'));
  });

  test(
    'stops on failure and explicit retry preserves retry semantics',
    () async {
      final database = _ControllableDatabase();
      addTearDown(database.close);
      final initialContent = _delta('inicial');
      final noteId = await database.createNote(
        title: 'Original',
        content: initialContent,
      );
      var content = initialContent;
      var title = 'Original';
      final controller = NoteEditingController(
        database: database,
        noteId: noteId,
        readContent: () => content,
        readTitle: () => title,
        saveDebounce: const Duration(milliseconds: 1),
      );
      addTearDown(controller.dispose);
      controller.loadSaved(content: initialContent, title: 'Original');
      database.failUpdates = true;
      title = 'Digitado';
      await controller.save();
      expect(database.updateAttempts, 1);
      expect(controller.saveError, AppStrings.tr('Não foi possível salvar.'));
      expect(controller.editorDiffersFromSaved(), isTrue);
      expect((await database.getNote(noteId))?.title, 'Original');

      database.failUpdates = false;
      await controller.retrySave();
      expect(database.updateAttempts, 2);
      expect(controller.saveError, isNull);
      expect(controller.editorDiffersFromSaved(), isFalse);
      expect((await database.getNote(noteId))?.title, 'Digitado');
    },
  );

  test('serializes overlapping saves and flushes before conflicts', () async {
    final database = _ControllableDatabase();
    addTearDown(database.close);
    final initialContent = _delta('inicial');
    final noteId = await database.createNote(
      title: 'Original',
      content: initialContent,
    );
    var content = initialContent;
    var title = 'Original';
    final controller = NoteEditingController(
      database: database,
      noteId: noteId,
      readContent: () => content,
      readTitle: () => title,
    );
    addTearDown(controller.dispose);
    controller.loadSaved(content: initialContent, title: 'Original');

    final pause = Completer<void>();
    database.pauseUpdate = pause;
    title = 'Primeira';
    final firstSave = controller.save();
    await Future<void>.delayed(Duration.zero);
    title = 'Segunda';
    final secondSave = controller.save();
    pause.complete();
    await Future.wait([firstSave, secondSave]);
    database.pauseUpdate = null;

    expect(database.updateAttempts, 2);
    expect((await database.getNote(noteId))?.title, 'Segunda');

    title = 'Antes do conflito';
    final flushed = await controller.saveBeforeConflict();
    expect(flushed, isTrue);
    expect((await database.getNote(noteId))?.title, 'Antes do conflito');

    database.failUpdates = true;
    title = 'Falha no conflito';
    expect(await controller.saveBeforeConflict(), isFalse);
    expect(controller.editorDiffersFromSaved(), isTrue);
  });

  test('flushes pending debounced edits when disposed', () async {
    final database = _ControllableDatabase();
    addTearDown(database.close);
    final initialContent = _delta('inicial');
    final noteId = await database.createNote(
      title: 'Original',
      content: initialContent,
    );
    var title = 'Original';
    final controller = NoteEditingController(
      database: database,
      noteId: noteId,
      readContent: () => initialContent,
      readTitle: () => title,
      saveDebounce: const Duration(milliseconds: 50),
    );
    controller.loadSaved(content: initialContent, title: 'Original');
    title = 'Salvar ao sair';
    controller.scheduleSave();
    controller.dispose();
    await Future<void>.delayed(const Duration(milliseconds: 30));
    expect(database.updateAttempts, 1);
    expect((await database.getNote(noteId))?.title, 'Salvar ao sair');
  });

  test('flushes edits made while a save is in flight before dispose', () async {
    final database = _ControllableDatabase();
    addTearDown(database.close);
    final initialContent = _delta('inicial');
    final noteId = await database.createNote(
      title: 'Original',
      content: initialContent,
    );
    var content = initialContent;
    var title = 'Primeira';
    final controller = NoteEditingController(
      database: database,
      noteId: noteId,
      readContent: () => content,
      readTitle: () => title,
    );
    controller.loadSaved(content: initialContent, title: 'Original');

    final pause = Completer<void>();
    database.pauseUpdate = pause;
    final inFlight = controller.save();
    await Future<void>.delayed(Duration.zero);
    expect(database.updateAttempts, 1);

    // User keeps typing while the first save is still running, then leaves.
    content = _delta('digitado durante save');
    title = 'Última edição';
    controller.dispose();
    pause.complete();
    await inFlight;
    await Future<void>.delayed(const Duration(milliseconds: 30));
    database.pauseUpdate = null;

    expect(database.updateAttempts, 2);
    final persisted = await database.getNote(noteId);
    expect(persisted?.title, 'Última edição');
    expect(persisted?.content, _delta('digitado durante save'));
  });

  test(
    'does not persist edits on read-only notes on save or dispose',
    () async {
      final database = _ControllableDatabase();
      addTearDown(database.close);
      final initialContent = _delta('lixeira');
      final noteId = await database.createNote(
        title: 'Na lixeira',
        content: initialContent,
      );
      var title = 'Na lixeira';
      final controller = NoteEditingController(
        database: database,
        noteId: noteId,
        readContent: () => initialContent,
        readTitle: () => title,
      );
      controller.loadSaved(
        content: initialContent,
        title: 'Na lixeira',
        readOnly: true,
      );

      title = 'Alterado indevidamente';
      expect(controller.editorDiffersFromSaved(), isFalse);
      await controller.save();
      controller.dispose();
      await Future<void>.delayed(const Duration(milliseconds: 20));
      expect(database.updateAttempts, 0);
    },
  );

  test(
    'does not persist edits on read-only notes on save or dispose',
    () async {
      final database = _ControllableDatabase();
      addTearDown(database.close);
      final initialContent = _delta('lixeira');
      final noteId = await database.createNote(
        title: 'Na lixeira',
        content: initialContent,
      );
      var title = 'Na lixeira';
      final controller = NoteEditingController(
        database: database,
        noteId: noteId,
        readContent: () => initialContent,
        readTitle: () => title,
      );
      controller.loadSaved(
        content: initialContent,
        title: 'Na lixeira',
        readOnly: true,
      );

      title = 'Alterado indevidamente';
      expect(controller.editorDiffersFromSaved(), isFalse);
      await controller.save();
      controller.dispose();
      await Future<void>.delayed(const Duration(milliseconds: 20));
      expect(database.updateAttempts, 0);
    },
  );
}
