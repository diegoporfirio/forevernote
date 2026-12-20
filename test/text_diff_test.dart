import 'package:flutter_test/flutter_test.dart';
import 'package:forevernote/core/text_diff.dart';

void main() {
  test('reports unchanged, added, and removed lines', () {
    final diff = diffLines('a\nb\nc', 'a\nx\nc\nd');
    expect(diff.map((line) => '${line.kind.name}:${line.text}').toList(), [
      'unchanged:a',
      'removed:b',
      'added:x',
      'unchanged:c',
      'added:d',
    ]);
  });

  test('handles equal and empty inputs', () {
    expect(
      diffLines(
        'same',
        'same',
      ).every((line) => line.kind == DiffLineKind.unchanged),
      isTrue,
    );
    expect(diffLines('', '').single.kind, DiffLineKind.unchanged);
    final added = diffLines('', 'novo');
    expect(
      added.any(
        (line) => line.kind == DiffLineKind.added && line.text == 'novo',
      ),
      isTrue,
    );
  });

  test('falls back safely for very large middle sections', () {
    final before = List.generate(600, (index) => 'old $index').join('\n');
    final after = List.generate(600, (index) => 'new $index').join('\n');
    final diff = diffLines(before, after);
    expect(
      diff.where((line) => line.kind == DiffLineKind.removed),
      hasLength(600),
    );
    expect(
      diff.where((line) => line.kind == DiffLineKind.added),
      hasLength(600),
    );
  });
}
