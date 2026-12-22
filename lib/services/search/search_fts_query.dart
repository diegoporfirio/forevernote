/// Builds a safe FTS5 MATCH expression from user input.
class SearchFtsQuery {
  const SearchFtsQuery._();

  static final RegExp _tokenSplit = RegExp(
    r'[^\p{L}\p{N}\p{M}]+',
    unicode: true,
  );
  static final RegExp _piecePattern = RegExp(r'"([^"]*)"|([^\s"]+)');

  static String? build(String raw) {
    final terms = _parse(raw);
    if (terms.isEmpty) {
      return null;
    }
    final quotedValues = <String>[];
    for (final term in terms) {
      if (term.phrase) {
        quotedValues.add('"${term.value.replaceAll('"', '""')}"');
      } else {
        quotedValues.add('"${term.value.replaceAll('"', '""')}"*');
      }
    }
    return quotedValues.join(' AND ');
  }

  /// Terms used by the non-FTS LIKE fallback. Quoted phrases stay together.
  static List<String> likeTerms(String raw) {
    return [for (final term in _parse(raw)) term.value];
  }

  static List<_SearchTerm> _parse(String raw) {
    final terms = <_SearchTerm>[];
    for (final match in _piecePattern.allMatches(raw.trim())) {
      final quoted = match.group(1);
      if (quoted != null) {
        final phrase = quoted.trim().replaceAll(RegExp(r'\s+'), ' ');
        if (phrase.isNotEmpty) {
          terms.add(_SearchTerm(phrase, phrase: true));
        }
        continue;
      }
      final piece = match.group(2);
      if (piece == null) {
        continue;
      }
      for (final part in piece.split(_tokenSplit)) {
        if (part.isNotEmpty) {
          terms.add(_SearchTerm(part, phrase: false));
        }
      }
    }
    return terms;
  }
}

class _SearchTerm {
  const _SearchTerm(this.value, {required this.phrase});

  final String value;
  final bool phrase;
}
