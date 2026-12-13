import 'package:flutter_test/flutter_test.dart';
import 'package:forevernote/services/search/page_start.dart';

void main() {
  test('parses valid page starts and ignores malformed entries', () {
    final starts = parsePageStarts([
      {'page': 1, 'offset': 0},
      {'page': 2, 'offset': 120},
      {'page': 0, 'offset': 5},
      {'page': 3, 'offset': -1},
      'invalid',
    ]);

    expect(starts, hasLength(2));
    expect(starts[1].page, 2);
    expect(starts[1].offset, 120);
  });

  test('finds the page containing an offset', () {
    const starts = [
      PageStart(page: 1, offset: 0),
      PageStart(page: 2, offset: 100),
      PageStart(page: 3, offset: 250),
    ];
    expect(pageForOffset(starts, 0), 1);
    expect(pageForOffset(starts, 99), 1);
    expect(pageForOffset(starts, 100), 2);
    expect(pageForOffset(starts, 249), 2);
    expect(pageForOffset(starts, 999), 3);
    expect(pageForOffset(const [], 999), 1);
  });
}
