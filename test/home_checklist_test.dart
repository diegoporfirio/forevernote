import 'dart:convert';

import 'package:drift/native.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:forevernote/data/app_database.dart';
import 'package:forevernote/features/home/home_checklist.dart';
import 'package:forevernote/l10n/app_strings.dart';

String _delta(List<Map<String, dynamic>> ops) => jsonEncode(ops);

void main() {
  setUp(() => AppStrings.updateLocale(const Locale('pt', 'BR')));
  tearDown(() => AppStrings.updateLocale(const Locale('en', 'US')));

  group('parseChecklistLines', () {
    test('extracts checklist lines with indices, formatting and embeds', () {
      final content = _delta([
        {'insert': 'Introdução\n\n'},
        {'insert': 'Tarefa '},
        {
          'insert': 'importante',
          'attributes': {'bold': true},
        },
        {
          'insert': '\n',
          'attributes': {'list': 'unchecked'},
        },
        {'insert': 'Feita'},
        {
          'insert': '\n',
          'attributes': {'list': 'checked'},
        },
        {
          'insert': {'image': 'x'},
        },
        {'insert': 'Imagem'},
        {
          'insert': '\n',
          'attributes': {'list': 'unchecked'},
        },
      ]);

      final lines = parseChecklistLines(content);
      expect(lines, hasLength(3));
      expect(lines[0].lineIndex, 2);
      expect(lines[0].text, 'Tarefa importante');
      expect(lines[0].checked, isFalse);
      expect(lines[1].lineIndex, 3);
      expect(lines[1].text, 'Feita');
      expect(lines[1].checked, isTrue);
      expect(lines[2].lineIndex, 4);
      expect(lines[2].text, 'Imagem');
      expect(lines[2].checked, isFalse);
    });

    test('returns empty on invalid or non-delta json', () {
      expect(parseChecklistLines('not json'), isEmpty);
      expect(parseChecklistLines('{"insert":"x"}'), isEmpty);
      expect(parseChecklistLines('[]'), isEmpty);
    });
  });

  group('setChecklistLineChecked', () {
    test('checks and unchecks a line while preserving other attributes', () {
      final content = _delta([
        {'insert': 'Tarefa '},
        {
          'insert': 'importante',
          'attributes': {'bold': true},
        },
        {
          'insert': '\n',
          'attributes': {'list': 'unchecked', 'indent': 1},
        },
        {'insert': 'Outra'},
        {
          'insert': '\n',
          'attributes': {'list': 'unchecked'},
        },
      ]);

      final checked = setChecklistLineChecked(
        content,
        lineIndex: 0,
        checked: true,
      );
      expect(checked, isNotNull);
      final checkedLines = parseChecklistLines(checked!);
      expect(checkedLines[0].checked, isTrue);
      expect(checkedLines[0].text, 'Tarefa importante');
      expect(checkedLines[1].checked, isFalse);
      final decoded = jsonDecode(checked) as List;
      final newlineOp = decoded[2] as Map<String, dynamic>;
      expect(newlineOp['attributes'], {'list': 'checked', 'indent': 1});
      expect((decoded[1] as Map)['attributes'], {'bold': true});

      final unchecked = setChecklistLineChecked(
        checked,
        lineIndex: 0,
        checked: false,
      );
      expect(parseChecklistLines(unchecked!).first.checked, isFalse);
    });

    test('returns the original content when already in the target state', () {
      final content = _delta([
        {'insert': 'Item'},
        {
          'insert': '\n',
          'attributes': {'list': 'unchecked'},
        },
      ]);
      expect(
        setChecklistLineChecked(content, lineIndex: 0, checked: false),
        same(content),
      );
    });

    test('splits an operation carrying several newlines safely', () {
      final content = _delta([
        {
          'insert': 'A\nB\n',
          'attributes': {'list': 'unchecked'},
        },
        {'insert': 'C'},
        {
          'insert': '\n',
          'attributes': {'list': 'unchecked'},
        },
      ]);
      final updated = setChecklistLineChecked(
        content,
        lineIndex: 1,
        checked: true,
      );
      expect(updated, isNotNull);
      final lines = parseChecklistLines(updated!);
      expect(lines.map((line) => line.text), ['A', 'B', 'C']);
      expect(lines.map((line) => line.checked), [false, true, false]);
    });

    test('returns null for missing, non-checklist or malformed content', () {
      final content = _delta([
        {'insert': 'Texto\n\n'},
        {'insert': 'Item'},
        {
          'insert': '\n',
          'attributes': {'list': 'unchecked'},
        },
      ]);
      expect(
        setChecklistLineChecked(content, lineIndex: 99, checked: true),
        isNull,
      );
      expect(
        setChecklistLineChecked(content, lineIndex: 0, checked: true),
        isNull,
      );
      expect(
        setChecklistLineChecked('not-json', lineIndex: 0, checked: true),
        isNull,
      );
      expect(
        setChecklistLineChecked('{}', lineIndex: 0, checked: true),
        isNull,
      );
    });
  });

  group('HomeChecklistService', () {
    test('lists open tasks and completes them in their source note', () async {
      final database = AppDatabase(NativeDatabase.memory());
      addTearDown(database.close);
      final service = HomeChecklistService(database);
      final noteId = await database.createNote(
        title: 'Projeto',
        content: _delta([
          {'insert': 'Introdução\n\n'},
          {'insert': 'Comprar café'},
          {
            'insert': '\n',
            'attributes': {'list': 'unchecked'},
          },
          {'insert': 'Já feita'},
          {
            'insert': '\n',
            'attributes': {'list': 'checked'},
          },
          {'insert': 'Revisar contrato'},
          {
            'insert': '\n',
            'attributes': {'list': 'unchecked'},
          },
        ]),
      );
      final otherNoteId = await database.createNote(
        title: 'Outra nota',
        content: _delta([
          {'insert': 'Tarefa importante'},
          {
            'insert': '\n',
            'attributes': {'list': 'unchecked'},
          },
        ]),
      );
      final trashedId = await database.createNote(
        title: 'Lixeira',
        content: _delta([
          {'insert': 'Tarefa apagada'},
          {
            'insert': '\n',
            'attributes': {'list': 'unchecked'},
          },
        ]),
      );
      await database.setTrashed(trashedId, true);

      final tasks = await service.watchOpenTasks().first;
      expect(tasks.map((task) => task.text), [
        'Tarefa importante',
        'Comprar café',
        'Revisar contrato',
      ]);
      expect(tasks.map((task) => task.noteTitle), [
        'Outra nota',
        'Projeto',
        'Projeto',
      ]);

      final before = (await database.getNote(noteId))!;
      final projectTask = tasks.firstWhere(
        (task) => task.noteId == noteId && task.lineIndex == 2,
      );
      expect(await service.completeTask(projectTask), isTrue);
      final after = (await database.getNote(noteId))!;
      expect(after.revision, before.revision + 1);
      final lines = parseChecklistLines(after.content);
      expect(lines.map((line) => line.checked), [true, true, false]);

      final remaining = await service.watchOpenTasks().first;
      expect(remaining.map((task) => task.text), [
        'Tarefa importante',
        'Revisar contrato',
      ]);
      expect(remaining.any((task) => task.noteId == otherNoteId), isTrue);

      expect(await service.completeTask(remaining.first), isTrue);
      expect(await service.completeTask(remaining.last), isTrue);
      expect(await service.watchOpenTasks().first, isEmpty);
    });

    test('refuses missing, trashed or stale tasks', () async {
      final database = AppDatabase(NativeDatabase.memory());
      addTearDown(database.close);
      final service = HomeChecklistService(database);
      final noteId = await database.createNote(
        title: 'Nota',
        content: _delta([
          {'insert': 'Tarefa'},
          {
            'insert': '\n',
            'attributes': {'list': 'unchecked'},
          },
        ]),
      );
      final task = (await service.watchOpenTasks().first).single;
      await database.setTrashed(noteId, true);
      expect(await service.completeTask(task), isFalse);
      expect(
        await service.completeTask(
          const HomeTask(
            noteId: 9999,
            noteTitle: 'Sumiu',
            lineIndex: 0,
            text: 'Nada',
          ),
        ),
        isFalse,
      );
      final plainId = await database.createNote(
        title: 'Sem checklist',
        content: _delta([
          {'insert': 'Só texto\n'},
        ]),
      );
      expect(
        await service.completeTask(
          HomeTask(
            noteId: plainId,
            noteTitle: 'Sem checklist',
            lineIndex: 0,
            text: 'Só texto',
          ),
        ),
        isFalse,
      );
    });
  });
}
