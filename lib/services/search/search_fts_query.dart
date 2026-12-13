/// Builds a safe FTS5 MATCH expression from user input.
class SearchFtsQuery {
  const SearchFtsQuery._();

  static String? build(String raw) {
    final tokens = <String>[];
    for (final part in raw.trim().split(RegExp(r'\s+'))) {
      final token = part.replaceAll(RegExp(r'[^0-9A-Za-zÀ-ÿ]'), '').trim();
      if (token.isEmpty) {
        continue;
      }
      tokens.add('$token*');
    }
    if (tokens.isEmpty) {
      return null;
    }
    return tokens.join(' AND ');
  }
}
