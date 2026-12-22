/// Accent-insensitive text folding used by search snippets.
String foldForSearch(String value) {
  return foldForSearchMapped(value).text;
}

/// Folded text plus a boundary map from folded UTF-16 offsets back to the
/// original string, so snippet slicing and highlight ranges stay correct for
/// decomposed accents and other length-changing case folds.
class FoldedSearchText {
  const FoldedSearchText(this.text, this.offsets);

  final String text;

  /// `offsets[i]` is the original offset for boundary `i` in [text].
  final List<int> offsets;

  int originalStart(int foldedIndex) => offsets[foldedIndex];
  int originalEnd(int foldedIndex) => offsets[foldedIndex];
}

FoldedSearchText foldForSearchMapped(String value) {
  final buffer = StringBuffer();
  final offsets = <int>[0];
  var offset = 0;
  for (final rune in value.runes) {
    final runeLength = rune > 0xFFFF ? 2 : 1;
    final start = offset;
    final end = offset + runeLength;
    offset = end;
    final lower = String.fromCharCode(rune).toLowerCase();
    for (final lowerRune in lower.runes) {
      if (_isCombiningMark(lowerRune)) {
        // A combining mark belongs to the previous grapheme: extend the
        // preceding boundary to include it in the highlighted match.
        if (offsets.length > 1) {
          offsets[offsets.length - 1] = end;
        }
        continue;
      }
      final char = String.fromCharCode(lowerRune);
      final folded = _folded[char] ?? char;
      buffer.write(folded);
      for (var unit = 0; unit < folded.length; unit++) {
        offsets.add(unit == folded.length - 1 ? end : start);
      }
    }
  }
  return FoldedSearchText(buffer.toString(), offsets);
}

bool _isCombiningMark(int rune) =>
    (rune >= 0x0300 && rune <= 0x036F) ||
    (rune >= 0x1AB0 && rune <= 0x1AFF) ||
    (rune >= 0x1DC0 && rune <= 0x1DFF) ||
    (rune >= 0x20D0 && rune <= 0x20FF) ||
    (rune >= 0xFE20 && rune <= 0xFE2F);

final RegExp _searchTokenSplit = RegExp(r'[^\p{L}\p{N}]+', unicode: true);

const Map<String, String> _folded = {
  'á': 'a',
  'à': 'a',
  'â': 'a',
  'ã': 'a',
  'ä': 'a',
  'å': 'a',
  'é': 'e',
  'è': 'e',
  'ê': 'e',
  'ë': 'e',
  'í': 'i',
  'ì': 'i',
  'î': 'i',
  'ï': 'i',
  'ó': 'o',
  'ò': 'o',
  'ô': 'o',
  'õ': 'o',
  'ö': 'o',
  'ú': 'u',
  'ù': 'u',
  'û': 'u',
  'ü': 'u',
  'ç': 'c',
  'ñ': 'n',
  'ý': 'y',
  'ÿ': 'y',
};

enum SearchMatchSource { note, pdf, image, attachment }

class SearchMatch {
  const SearchMatch({
    required this.source,
    required this.snippet,
    required this.start,
    required this.end,
    this.label,
    this.sourceOffset,
    this.attachmentId,
    this.page,
  });

  final SearchMatchSource source;

  /// Text around the match, already trimmed to a readable size.
  final String snippet;

  /// Highlight range inside [snippet].
  final int start;
  final int end;

  /// File name or other source detail shown next to the snippet.
  final String? label;

  /// Offset of the match in the original source text.
  final int? sourceOffset;

  /// Attachment that contains the match, when the source is an attachment.
  final String? attachmentId;

  /// 1-based PDF page, when known.
  final int? page;

  SearchMatch copyWith({int? page}) {
    return SearchMatch(
      source: source,
      snippet: snippet,
      start: start,
      end: end,
      label: label,
      sourceOffset: sourceOffset,
      attachmentId: attachmentId,
      page: page ?? this.page,
    );
  }
}

/// Builds a snippet around the first occurrence of [query] in [text].
///
/// Matching is case- and accent-insensitive. Returns `null` when the text does
/// not contain the query. If the full phrase is absent, the first token is
/// highlighted instead (the FTS index matches tokens individually).
SearchMatch? buildSearchMatch({
  required String text,
  required String query,
  required SearchMatchSource source,
  String? label,
  String? attachmentId,
  int contextBefore = 42,
  int contextAfter = 90,
}) {
  final folded = foldForSearchMapped(text);
  final foldedText = folded.text;
  final foldedQuery = foldForSearch(query.trim());
  if (foldedQuery.isEmpty) {
    return null;
  }
  var foldedStart = foldedText.indexOf(foldedQuery);
  var foldedLength = foldedQuery.length;
  if (foldedStart < 0) {
    final token = foldedQuery
        .split(_searchTokenSplit)
        .firstWhere((part) => part.isNotEmpty, orElse: () => '');
    if (token.isEmpty) {
      return null;
    }
    foldedStart = foldedText.indexOf(token);
    foldedLength = token.length;
  }
  if (foldedStart < 0) {
    return null;
  }
  final index = folded.originalStart(foldedStart);
  final matchLength = folded.originalEnd(foldedStart + foldedLength) - index;
  if (matchLength <= 0) {
    return null;
  }

  var start = index - contextBefore;
  var end = index + matchLength + contextAfter;
  if (start < 0) {
    start = 0;
  }
  if (end > text.length) {
    end = text.length;
  }
  // Do not cut words in half at the snippet edges.
  if (start > 0) {
    final space = text.lastIndexOf(RegExp(r'\s'), start);
    if (space >= 0 && index - space < contextBefore) {
      start = space + 1;
    }
  }
  if (end < text.length) {
    final space = text.indexOf(RegExp(r'\s'), end);
    if (space >= 0 && space - (index + matchLength) < contextAfter) {
      end = space;
    }
  }

  final prefix = start > 0 ? '…' : '';
  final suffix = end < text.length ? '…' : '';
  final raw = text.substring(start, end).replaceAll(RegExp(r'\s+'), ' ').trim();
  final snippet = '$prefix$raw$suffix';
  final foldedSnippet = foldForSearchMapped(snippet);
  var highlightStart = foldedSnippet.text.indexOf(foldedQuery);
  var highlightLength = foldedQuery.length;
  if (highlightStart < 0) {
    final token = foldedQuery
        .split(_searchTokenSplit)
        .firstWhere((part) => part.isNotEmpty, orElse: () => '');
    highlightStart = foldedSnippet.text.indexOf(token);
    highlightLength = token.length;
  }
  if (highlightStart < 0) {
    return null;
  }
  final highlightOriginalStart = foldedSnippet.originalStart(highlightStart);
  final highlightOriginalEnd = foldedSnippet.originalEnd(
    highlightStart + highlightLength,
  );
  if (highlightOriginalEnd <= highlightOriginalStart) {
    return null;
  }
  return SearchMatch(
    source: source,
    snippet: snippet,
    start: highlightOriginalStart,
    end: highlightOriginalEnd,
    label: label,
    sourceOffset: index,
    attachmentId: attachmentId,
  );
}
