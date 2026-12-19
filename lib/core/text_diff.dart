/// A line in a simple before/after text diff.
enum DiffLineKind { unchanged, added, removed }

class DiffLine {
  const DiffLine(this.kind, this.text);

  final DiffLineKind kind;
  final String text;
}

/// Computes a line-oriented diff between [before] and [after].
///
/// Long inputs use a simple remove-all/add-all fallback after trimming the
/// common prefix and suffix to keep memory bounded.
List<DiffLine> diffLines(String before, String after) {
  final a = before.split('\n');
  final b = after.split('\n');
  var prefix = 0;
  while (prefix < a.length && prefix < b.length && a[prefix] == b[prefix]) {
    prefix++;
  }
  var suffix = 0;
  while (suffix < a.length - prefix &&
      suffix < b.length - prefix &&
      a[a.length - 1 - suffix] == b[b.length - 1 - suffix]) {
    suffix++;
  }
  final result = <DiffLine>[
    for (var i = 0; i < prefix; i++) DiffLine(DiffLineKind.unchanged, a[i]),
  ];
  final aMid = a.sublist(prefix, a.length - suffix);
  final bMid = b.sublist(prefix, b.length - suffix);
  if (aMid.length * bMid.length <= 250000) {
    final lcs = List.generate(
      aMid.length + 1,
      (_) => List<int>.filled(bMid.length + 1, 0),
    );
    for (var i = aMid.length - 1; i >= 0; i--) {
      for (var j = bMid.length - 1; j >= 0; j--) {
        lcs[i][j] = aMid[i] == bMid[j]
            ? lcs[i + 1][j + 1] + 1
            : (lcs[i + 1][j] >= lcs[i][j + 1] ? lcs[i + 1][j] : lcs[i][j + 1]);
      }
    }
    var i = 0;
    var j = 0;
    while (i < aMid.length && j < bMid.length) {
      if (aMid[i] == bMid[j]) {
        result.add(DiffLine(DiffLineKind.unchanged, aMid[i]));
        i++;
        j++;
      } else if (lcs[i + 1][j] >= lcs[i][j + 1]) {
        result.add(DiffLine(DiffLineKind.removed, aMid[i]));
        i++;
      } else {
        result.add(DiffLine(DiffLineKind.added, bMid[j]));
        j++;
      }
    }
    while (i < aMid.length) {
      result.add(DiffLine(DiffLineKind.removed, aMid[i++]));
    }
    while (j < bMid.length) {
      result.add(DiffLine(DiffLineKind.added, bMid[j++]));
    }
  } else {
    for (final line in aMid) {
      result.add(DiffLine(DiffLineKind.removed, line));
    }
    for (final line in bMid) {
      result.add(DiffLine(DiffLineKind.added, line));
    }
  }
  for (var i = a.length - suffix; i < a.length; i++) {
    result.add(DiffLine(DiffLineKind.unchanged, a[i]));
  }
  return result;
}
