import 'dart:convert';

import 'package:drift/native.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:forevernote/data/app_database.dart';
import 'package:forevernote/l10n/app_strings.dart';
import 'package:forevernote/services/backup/snapshot_document.dart';
import 'package:forevernote/services/sync/snapshot_merge_service.dart';

String _delta(String text) => jsonEncode([
  {'insert': '$text\n'},
]);

void main() {
  setUp(() => AppStrings.updateLocale(const Locale('pt', 'BR')));
  tearDown(() => AppStrings.updateLocale(const Locale('en', 'US')));

  test(
    'creates default templates and allows creating and deleting them',
    () async {
      final db = AppDatabase(NativeDatabase.memory());
      addTearDown(db.close);

      final defaults = await db.allTemplates();
      expect(defaults.map((template) => template.name), contains('Reunião'));
      expect(defaults.map((template) => template.name), contains('Diário'));
      expect(defaults.map((template) => template.name), contains('Ideia'));
      expect(defaults.map((template) => template.name), contains('Checklist'));

      final id = await db.createTemplate(
        name: 'Projeto',
        title: 'Projeto novo',
        content: _delta('Objetivo'),
      );
      final templates = await db.watchTemplates().first;
      expect(templates.any((template) => template.id == id), isTrue);
      expect(
        templates.firstWhere((template) => template.id == id).plainText,
        contains('Objetivo'),
      );

      await db.deleteTemplate(id);
      expect(
        (await db.allTemplates()).any((template) => template.id == id),
        isFalse,
      );
      await db.ensureDefaultTemplates();
      expect(await db.allTemplates(), hasLength(4));
    },
  );

  test(
    'a snapshot carries templates and restores them on a new device',
    () async {
      final source = AppDatabase(NativeDatabase.memory());
      final target = AppDatabase(NativeDatabase.memory());
      addTearDown(source.close);
      addTearDown(target.close);

      await source.createTemplate(
        name: 'Viagem',
        title: 'Roteiro',
        content: _delta('Destino'),
      );
      final snapshot = await SnapshotDocument.capture(source);
      expect(snapshot.templates.any((row) => row['name'] == 'Viagem'), isTrue);

      await snapshot.restoreInto(target);
      final restored = await target.allTemplates();
      expect(restored.any((template) => template.name == 'Viagem'), isTrue);
      expect(restored, hasLength(5));
    },
  );

  test('restoring an old snapshot recreates the default templates', () async {
    final db = AppDatabase(NativeDatabase.memory());
    addTearDown(db.close);
    final legacy = SnapshotDocument(
      schemaVersion: 2,
      createdAt: DateTime.utc(2026, 1, 1),
      deviceId: 'antigo',
      appVersion: '0.6.0',
      notebooks: const [],
      notes: const [],
      tags: const [],
      noteTags: const [],
      attachments: const [],
      settings: const [],
      syncIds: const [],
      tombstones: const [],
    );
    await legacy.restoreInto(db);
    expect(await db.allTemplates(), hasLength(4));
  });

  test('sync merge preserves templates from both devices', () async {
    final a = AppDatabase(NativeDatabase.memory());
    final b = AppDatabase(NativeDatabase.memory());
    addTearDown(a.close);
    addTearDown(b.close);

    await a.createTemplate(
      name: 'Modelo A',
      title: 'A',
      content: _delta('modelo A'),
    );
    await b.createTemplate(
      name: 'Modelo B',
      title: 'B',
      content: _delta('modelo B'),
    );
    final snapshotA = await SnapshotDocument.capture(a);
    await SnapshotMergeService(b).merge(snapshotA);

    final names = (await b.allTemplates()).map((template) => template.name);
    expect(names, contains('Modelo A'));
    expect(names, contains('Modelo B'));
  });

  test('updates a template name, title, and content', () async {
    final db = AppDatabase(NativeDatabase.memory());
    addTearDown(db.close);
    final id = await db.createTemplate(
      name: 'Antigo',
      title: 'Título antigo',
      content: _delta('conteúdo antigo'),
    );

    await db.updateTemplate(
      id,
      name: '  Novo modelo  ',
      title: 'Novo título',
      content: _delta('conteúdo novo'),
    );

    final template = (await db.allTemplates()).firstWhere(
      (row) => row.id == id,
    );
    expect(template.name, 'Novo modelo');
    expect(template.title, 'Novo título');
    expect(template.plainText, contains('conteúdo novo'));
    expect(template.plainText, isNot(contains('conteúdo antigo')));
  });
}
