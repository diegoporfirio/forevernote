import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:forevernote/services/backup/snapshot_json_stream.dart';

Future<List<SnapshotJsonEvent>> _parse(
  String json, {
  int chunkSize = 1 << 30,
}) async {
  final bytes = utf8.encode(json);
  final chunks = <List<int>>[
    for (var i = 0; i < bytes.length; i += chunkSize)
      bytes.sublist(i, (i + chunkSize).clamp(0, bytes.length)),
  ];
  return parseSnapshotJsonStream(Stream.fromIterable(chunks)).toList();
}

String _describe(List<SnapshotJsonEvent> events) {
  return events
      .map(
        (event) => switch (event) {
          SnapshotJsonScalar(:final key, :final value) => 'scalar:$key=$value',
          SnapshotJsonArrayStart(:final key) => 'start:$key',
          SnapshotJsonElement(:final key, :final value) =>
            'elem:$key=${jsonEncode(value)}',
          SnapshotJsonArrayEnd(:final key) => 'end:$key',
        },
      )
      .join('\n');
}

void main() {
  const sample = '''
{"schemaVersion":7,"documentKind":"snapshot","createdAt":"2026-01-01T00:00:00.000Z","deviceId":"dev-1","appVersion":"0.22.9","notebooks":[{"id":1,"name":"Caderno \\"um\\" ] [ ","color":null}],"notes":[{"id":5,"title":"Título émoji 😀","content":"[{\\"insert\\":\\"texto ] } \\\\\\\\n\\"}]","tags":[1,2,{"x":[true,null]}]}],"coversDeltaIds":["a","b"],"count":3,"ratio":1.5,"empty":[],"nothing":null}
''';

  test('yields scalars and elements regardless of chunk boundaries', () async {
    final whole = await _parse(sample);
    for (final chunkSize in [1, 2, 3, 7, 64]) {
      final events = await _parse(sample, chunkSize: chunkSize);
      expect(_describe(events), _describe(whole), reason: 'chunk $chunkSize');
    }

    final scalars = {
      for (final event in whole.whereType<SnapshotJsonScalar>())
        event.key: event.value,
    };
    expect(scalars['schemaVersion'], 7);
    expect(scalars['documentKind'], 'snapshot');
    expect(scalars['count'], 3);
    expect(scalars['ratio'], 1.5);
    expect(scalars['nothing'], isNull);

    final notebooks = whole
        .whereType<SnapshotJsonElement>()
        .where((event) => event.key == 'notebooks')
        .map((event) => event.value as Map<String, dynamic>)
        .toList();
    expect(notebooks.single['name'], 'Caderno "um" ] [ ');

    final notes = whole
        .whereType<SnapshotJsonElement>()
        .where((event) => event.key == 'notes')
        .map((event) => event.value as Map<String, dynamic>)
        .toList();
    expect(notes.single['title'], contains('😀'));

    final covers = whole
        .whereType<SnapshotJsonElement>()
        .where((event) => event.key == 'coversDeltaIds')
        .map((event) => event.value)
        .toList();
    expect(covers, ['a', 'b']);

    expect(whole.whereType<SnapshotJsonArrayStart>().map((e) => e.key), [
      'notebooks',
      'notes',
      'coversDeltaIds',
      'empty',
    ]);
    expect(whole.whereType<SnapshotJsonArrayEnd>().map((e) => e.key), [
      'notebooks',
      'notes',
      'coversDeltaIds',
      'empty',
    ]);
  });

  test('rejects truncated and malformed documents', () async {
    await expectLater(_parse('{"a": [1, 2'), throwsA(isA<FormatException>()));
    await expectLater(_parse('{"a" 1}'), throwsA(isA<FormatException>()));
    await expectLater(_parse('não-json'), throwsA(isA<FormatException>()));
    await expectLater(_parse('{"a":1} resto'), throwsA(isA<FormatException>()));
    await expectLater(_parse(''), throwsA(isA<FormatException>()));
  });
}
