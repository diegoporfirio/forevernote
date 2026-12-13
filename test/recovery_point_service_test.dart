import 'dart:convert';
import 'dart:typed_data';

import 'package:drift/native.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:forevernote/data/app_database.dart';
import 'package:forevernote/services/backup/recovery_point_service.dart';

String _delta(String text) => jsonEncode([
  {'insert': '$text\n'},
]);

void main() {
  test('captura, decodifica e restaura um ponto de recuperação', () async {
    final database = AppDatabase(NativeDatabase.memory());
    addTearDown(database.close);
    final service = RecoveryPointService(database);

    final id = await database.createNote(
      title: 'Importante',
      content: _delta('conteúdo que não pode sumir'),
    );
    final point = await service.capture('Antes de sincronizar');
    expect(point.noteCount, greaterThan(0));

    await database.deleteNotePermanently(id);
    expect(
      (await database.allNotes()).any((note) => note.title == 'Importante'),
      isFalse,
    );

    await service.restore(point);

    final restored = (await database.allNotes())
        .where((note) => note.title == 'Importante')
        .toList();
    expect(restored, hasLength(1));
    expect(restored.single.plainText, contains('não pode sumir'));

    final points = await database.allRecoveryPoints();
    expect(points.length, 2);
    expect(
      points.any(
        (row) => row.reason == 'Antes de restaurar um ponto de recuperação',
      ),
      isTrue,
    );
  });

  test('mantém no máximo cinco pontos e apaga os mais antigos', () async {
    final database = AppDatabase(NativeDatabase.memory());
    addTearDown(database.close);

    for (var index = 0; index < 7; index++) {
      await database.addRecoveryPoint(
        reason: 'Ponto $index',
        data: Uint8List.fromList([index]),
        noteCount: index,
        attachmentCount: 0,
      );
    }

    final points = await database.allRecoveryPoints();
    expect(points, hasLength(5));
    expect(points.map((row) => row.reason), contains('Ponto 6'));
    expect(points.map((row) => row.reason), isNot(contains('Ponto 0')));
  });

  test('pontos sobrevivem à restauração de um backup', () async {
    final database = AppDatabase(NativeDatabase.memory());
    addTearDown(database.close);
    final service = RecoveryPointService(database);

    await database.createNote(title: 'Nota', content: _delta('texto'));
    final point = await service.capture('Antes de restaurar backup');
    final document = await service.decode(point);

    await document.restoreInto(database);

    final points = await database.allRecoveryPoints();
    expect(points, hasLength(1));
    expect(points.single.reason, 'Antes de restaurar backup');
  });
}
