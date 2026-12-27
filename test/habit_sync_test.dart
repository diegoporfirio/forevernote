import 'dart:convert';
import 'dart:typed_data';

import 'package:drift/native.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:forevernote/core/habit_schedule.dart';
import 'package:forevernote/data/app_database.dart';
import 'package:forevernote/services/backup/snapshot_document.dart';
import 'package:forevernote/services/backup/snapshot_restore_stream.dart';
import 'package:forevernote/services/sync/snapshot_merge_service.dart';

void main() {
  test(
    'snapshots include habits and entries in JSON and streaming restore',
    () async {
      final source = AppDatabase(NativeDatabase.memory());
      final restored = AppDatabase(NativeDatabase.memory());
      final streamed = AppDatabase(NativeDatabase.memory());
      addTearDown(source.close);
      addTearDown(restored.close);
      addTearDown(streamed.close);

      final createdAt = DateTime(2026, 12, 20, 8);
      final habitId = await source.createHabit(
        title: 'Beber água',
        kind: 'build',
        anchor: 'depois do café',
        minimumAction: '1 copo',
        motivation: 'mais energia',
        ifThenPlan: '',
        reminderMinutes: 480,
        weekdays: habitWeekdaysMask([1, 2, 3, 4, 5]),
        weeklyTarget: 3,
        now: createdAt,
      );
      await source.updateHabit(
        id: habitId,
        title: 'Beber água',
        kind: 'build',
        anchor: 'depois do café',
        minimumAction: '1 copo',
        motivation: 'mais energia',
        ifThenPlan: '',
        reminderMinutes: 480,
        weekdays: habitWeekdaysMask([1, 2, 3, 4, 5]),
        weeklyTarget: 3,
        now: DateTime(2026, 12, 21, 8),
      );
      await source.setHabitEntry(
        habitId: habitId,
        day: '2026-12-21',
        done: true,
        updatedAt: DateTime(2026, 12, 21, 9),
      );
      await source.setHabitEntry(
        habitId: habitId,
        day: '2026-12-22',
        done: false,
        updatedAt: DateTime(2026, 12, 22, 9),
      );
      final archivedId = await source.createHabit(
        title: 'Caminhar',
        kind: 'quit',
        now: DateTime(2026, 12, 20, 10),
      );
      await source.setHabitArchived(
        archivedId,
        archived: true,
        now: DateTime(2026, 12, 23, 10),
      );

      final document = await SnapshotDocument.capture(source);
      expect(document.schemaVersion, SnapshotDocument.currentSchemaVersion);
      expect(document.schemaVersion, 9);
      expect(document.habits, hasLength(2));
      expect(document.habitEntries, hasLength(2));

      final json =
          jsonDecode(jsonEncode(document.toJson())) as Map<String, dynamic>;
      final decoded = SnapshotDocument.fromJson(json);
      expect(decoded.habits, hasLength(2));
      expect(decoded.habitEntries, hasLength(2));
      await decoded.restoreInto(restored);
      final restoredHabit = (await restored.getHabit(habitId))!;
      expect(restoredHabit.title, 'Beber água');
      expect(restoredHabit.anchor, 'depois do café');
      expect(restoredHabit.minimumAction, '1 copo');
      expect(restoredHabit.motivation, 'mais energia');
      expect(restoredHabit.reminderMinutes, 480);
      expect(restoredHabit.weekdays, habitWeekdaysMask([1, 2, 3, 4, 5]));
      expect(restoredHabit.weeklyTarget, 3);
      expect(restoredHabit.createdAt, createdAt);
      expect(restoredHabit.updatedAt, DateTime(2026, 12, 21, 8));
      expect((await restored.getHabit(archivedId))!.archivedAt, isNotNull);
      expect(
        (await restored.getHabitEntry(habitId, '2026-12-21'))!.done,
        isTrue,
      );
      expect(
        (await restored.getHabitEntry(habitId, '2026-12-22'))!.done,
        isFalse,
      );

      final plaintext = encodeSnapshotJson(document);
      final parsed = await SnapshotDocument.fromPlaintextStream(
        Stream.value(plaintext),
      );
      expect(parsed.habits, hasLength(2));
      expect(parsed.habitEntries, hasLength(2));
      final counts = await restoreSnapshotFromPlaintextStream(
        streamed,
        Stream.value(plaintext),
      );
      expect(counts.notes, greaterThanOrEqualTo(0));
      expect((await streamed.getHabit(habitId))!.title, 'Beber água');
      expect((await streamed.getHabit(habitId))!.weeklyTarget, 3);
      expect(
        (await streamed.getHabitEntry(habitId, '2026-12-21'))!.done,
        isTrue,
      );
      expect((await streamed.getHabit(archivedId))!.archivedAt, isNotNull);
    },
  );

  test('snapshots without weeklyTarget keep fixed-day habits', () async {
    final source = AppDatabase(NativeDatabase.memory());
    final restored = AppDatabase(NativeDatabase.memory());
    final merged = AppDatabase(NativeDatabase.memory());
    addTearDown(source.close);
    addTearDown(restored.close);
    addTearDown(merged.close);
    final id = await source.createHabit(
      title: 'Antigo',
      weekdays: habitWeekdaysMask([1, 3, 5]),
      weeklyTarget: 4,
    );
    final document = await SnapshotDocument.capture(source);
    final json =
        jsonDecode(jsonEncode(document.toJson())) as Map<String, dynamic>;
    final habits = json['habits'] as List<dynamic>;
    (habits.single as Map<String, dynamic>).remove('weeklyTarget');
    final legacy = SnapshotDocument.fromJson(json);
    await legacy.restoreInto(restored);
    final restoredHabit = (await restored.getHabit(id))!;
    expect(restoredHabit.weeklyTarget, isNull);
    expect(restoredHabit.weekdays, habitWeekdaysMask([1, 3, 5]));

    final result = await SnapshotMergeService(merged).merge(legacy);
    expect(result.habitsAdded, 1);
    final mergedHabit = (await merged.getHabit(id))!;
    expect(mergedHabit.weeklyTarget, isNull);
    expect(mergedHabit.weekdays, habitWeekdaysMask([1, 3, 5]));
  });

  test('older snapshots without habits sections still restore', () async {
    final target = AppDatabase(NativeDatabase.memory());
    addTearDown(target.close);
    await target.createHabit(title: 'Antigo');
    final legacy = <String, dynamic>{
      'schemaVersion': 8,
      'documentKind': 'snapshot',
      'notebooks': const [],
      'notes': [
        {'id': 1, 'title': 'Nota antiga', 'content': '[{"insert":"oi\\n"}]'},
      ],
      'syncIds': const [],
      'tombstones': const [],
      'tags': const [],
      'noteTags': const [],
      'attachments': const [],
      'settings': const [],
      'templates': const [],
      'reminders': const [],
    };
    final document = SnapshotDocument.fromJson(legacy);
    expect(document.habits, isEmpty);
    expect(document.habitEntries, isEmpty);
    await document.restoreInto(target);
    expect((await target.getNote(1))!.title, 'Nota antiga');
    expect(await target.allHabits(), isEmpty);
  });

  test('captureDelta includes habit and entry changes', () async {
    final database = AppDatabase(NativeDatabase.memory());
    addTearDown(database.close);
    final base = DateTime(2026, 12, 27, 8);
    final habitId = await database.createHabit(title: 'Ler', now: base);
    await database.setHabitEntry(
      habitId: habitId,
      day: '2026-12-27',
      done: true,
      updatedAt: base.add(const Duration(hours: 1)),
    );
    final entryOnly = await SnapshotDocument.captureDelta(
      database,
      since: base.add(const Duration(minutes: 30)),
    );
    expect(entryOnly, isNotNull);
    expect(entryOnly!.habits, isEmpty);
    expect(entryOnly.habitEntries, hasLength(1));
    expect(entryOnly.habitEntries.single['habitId'], habitId);
    expect(entryOnly.habitEntries.single['done'], isTrue);

    final habitOnly = await SnapshotDocument.captureDelta(
      database,
      since: base.subtract(const Duration(minutes: 1)),
    );
    expect(habitOnly!.habits, hasLength(1));
    expect(habitOnly.habitEntries, hasLength(1));

    final none = await SnapshotDocument.captureDelta(
      database,
      since: DateTime.now().add(const Duration(days: 1)),
    );
    expect(none, isNull);
  });

  test('merge adds habits and entries and resolves last-write-wins', () async {
    final a = AppDatabase(NativeDatabase.memory());
    final b = AppDatabase(NativeDatabase.memory());
    addTearDown(a.close);
    addTearDown(b.close);

    final t1 = DateTime(2026, 12, 20, 8);
    final t2 = DateTime(2026, 12, 21, 8);
    final id = await a.createHabit(
      title: 'Original',
      kind: 'build',
      anchor: 'de manhã',
      now: t1,
    );
    await a.setHabitEntry(
      habitId: id,
      day: '2026-12-20',
      done: true,
      updatedAt: t1,
    );
    final first = await SnapshotMergeService(b)
        .merge(await SnapshotDocument.capture(a));
    expect(first.habitsAdded, 1);
    expect(first.habitEntriesAdded, 1);
    expect((await b.getHabit(id))!.title, 'Original');
    expect((await b.getHabitEntry(id, '2026-12-20'))!.done, isTrue);

    // Newer remote edit wins; older remote edit does not overwrite.
    await a.updateHabit(
      id: id,
      title: 'Atualizado',
      kind: 'build',
      anchor: 'de manhã',
      minimumAction: '1 página',
      motivation: '',
      ifThenPlan: '',
      reminderMinutes: 420,
      weekdays: habitWeekdaysMask([1, 2, 3, 4, 5]),
      weeklyTarget: 4,
      now: t2,
    );
    await a.setHabitEntry(
      habitId: id,
      day: '2026-12-20',
      done: false,
      updatedAt: t2,
    );
    final second = await SnapshotMergeService(b)
        .merge(await SnapshotDocument.capture(a), now: t2);
    expect(second.habitsUpdated, 1);
    expect(second.habitEntriesUpdated, 1);
    var local = (await b.getHabit(id))!;
    expect(local.title, 'Atualizado');
    expect(local.minimumAction, '1 página');
    expect(local.reminderMinutes, 420);
    expect(local.weeklyTarget, 4);
    expect((await b.getHabitEntry(id, '2026-12-20'))!.done, isFalse);

    // Device B edits later. An older remote snapshot must not overwrite it.
    final t3 = DateTime(2026, 12, 22, 8);
    await b.updateHabit(
      id: id,
      title: 'Local mais novo',
      kind: 'build',
      anchor: 'de manhã',
      minimumAction: '1 página',
      motivation: '',
      ifThenPlan: '',
      reminderMinutes: null,
      weekdays: allWeekdaysMask,
      now: t3,
    );
    await b.setHabitEntry(
      habitId: id,
      day: '2026-12-20',
      done: true,
      updatedAt: t3,
    );
    final third = await SnapshotMergeService(b)
        .merge(await SnapshotDocument.capture(a), now: t3);
    expect(third.habitsUpdated, 0);
    expect(third.habitEntriesUpdated, 0);
    local = (await b.getHabit(id))!;
    expect(local.title, 'Local mais novo');
    expect(local.reminderMinutes, isNull);
    expect(local.weeklyTarget, isNull);
    expect((await b.getHabitEntry(id, '2026-12-20'))!.done, isTrue);

    // Archived state is just another last-write-wins field.
    final t4 = DateTime(2026, 12, 23, 8);
    await b.setHabitArchived(id, archived: true, now: t4);
    final archived = await SnapshotMergeService(a)
        .merge(await SnapshotDocument.capture(b), now: t4);
    expect(archived.habitsUpdated, 1);
    expect((await a.getHabit(id))!.archivedAt, t4);
  });

  test(
    'merge ignores entries for unknown habits and works from streams',
    () async {
      final source = AppDatabase(NativeDatabase.memory());
      final target = AppDatabase(NativeDatabase.memory());
      addTearDown(source.close);
      addTearDown(target.close);
      final now = DateTime(2026, 12, 27, 8);
      final id = await source.createHabit(title: 'Alongar', now: now);
      await source.setHabitEntry(
        habitId: id,
        day: '2026-12-27',
        done: true,
        updatedAt: now,
      );
      final document = await SnapshotDocument.capture(source);
      // Inject an orphan entry that references a habit not present anywhere.
      final json = document.toJson();
      (json['habitEntries'] as List).add({
        'habitId': 'missing-habit',
        'day': '2026-12-27',
        'done': true,
        'updatedAt': now.toUtc().toIso8601String(),
      });
      final plaintext = utf8.encode(jsonEncode(json));
      final parsed = await ParsedSnapshotData.fromPlaintextStream(
        Stream<List<int>>.value(Uint8List.fromList(plaintext)),
      );
      expect(parsed.habits, hasLength(1));
      expect(parsed.habitEntries, hasLength(2));
      final result = await SnapshotMergeService(target).mergeParsed(parsed);
      expect(result.habitsAdded, 1);
      expect(result.habitEntriesAdded, 1);
      expect(await target.allHabitEntries(), hasLength(1));
    },
  );
}
