/// Start offset of a page inside the concatenated extracted text.
class PageStart {
  const PageStart({required this.page, required this.offset});

  final int page;
  final int offset;

  Map<String, dynamic> toJson() => {'page': page, 'offset': offset};

  static PageStart? tryParse(Object? value) {
    if (value is! Map) {
      return null;
    }
    final page = value['page'];
    final offset = value['offset'];
    if (page is! int || offset is! int || page < 1 || offset < 0) {
      return null;
    }
    return PageStart(page: page, offset: offset);
  }
}

/// Parses a JSON list of page starts, ignoring malformed entries.
List<PageStart> parsePageStarts(Object? value) {
  if (value is! List) {
    return const [];
  }
  return value
      .map(PageStart.tryParse)
      .whereType<PageStart>()
      .toList(growable: false);
}

/// Returns the 1-based page containing [offset], or 1 when unknown.
int pageForOffset(List<PageStart> starts, int offset) {
  var page = 1;
  for (final start in starts) {
    if (start.offset > offset) {
      break;
    }
    page = start.page;
  }
  return page;
}
