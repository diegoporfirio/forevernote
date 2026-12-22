import 'package:flutter_test/flutter_test.dart';
import 'package:forevernote/core/text_truncation.dart';

void main() {
  test('returns the original string when it fits', () {
    expect(truncateText('hello', 5), 'hello');
  });

  test('truncates ASCII text at the requested length', () {
    expect(truncateText('hello world', 5), 'hello');
  });

  test('returns empty for non-positive limits', () {
    expect(truncateText('hello', 0), '');
    expect(truncateText('hello', -3), '');
  });

  test('does not split a surrogate pair at the boundary', () {
    // 😀 (U+1F600) is two UTF-16 code units.
    expect(truncateText('ab😀cd', 3), 'ab');
    expect(truncateText('ab😀cd', 4), 'ab😀');
  });

  test('keeps a lone high surrogate when it is not part of a pair', () {
    expect(truncateText('\uD83Dx', 1), '');
  });
}
