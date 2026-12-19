import 'dart:convert';

const String internalLinkScheme = 'forevernote';
const String _internalLinkPrefix = '$internalLinkScheme://note/';

final RegExp internalLinkPattern = RegExp(r'\[\[([^\[\]\n]+)\]\]');

String internalLinkUrl(int noteId) => '$_internalLinkPrefix$noteId';

int? internalLinkNoteId(String url) {
  if (!url.startsWith(_internalLinkPrefix)) {
    return null;
  }
  final raw = url.substring(_internalLinkPrefix.length);
  final id = int.tryParse(raw);
  return id != null && id > 0 ? id : null;
}

/// Converts matching `[[Title]]` text spans in a Delta into clickable links.
String annotateInternalLinks(
  String content,
  int? Function(String title) lookupNoteId,
) {
  if (!content.contains('[[')) {
    return content;
  }
  try {
    final decoded = jsonDecode(content);
    if (decoded is! List) {
      return content;
    }
    var changed = false;
    final result = <dynamic>[];
    for (final raw in decoded) {
      if (raw is! Map) {
        result.add(raw);
        continue;
      }
      final op = raw.cast<String, dynamic>();
      final insert = op['insert'];
      if (insert is! String || !insert.contains('[[')) {
        result.add(op);
        continue;
      }
      final baseAttributes = op['attributes'] is Map
          ? (op['attributes'] as Map).cast<String, dynamic>()
          : <String, dynamic>{};
      var cursor = 0;
      var matched = false;
      for (final match in internalLinkPattern.allMatches(insert)) {
        final title = match.group(1)?.trim() ?? '';
        final target = title.isEmpty ? null : lookupNoteId(title);
        if (target == null) {
          continue;
        }
        matched = true;
        if (match.start > cursor) {
          result.add({
            'insert': insert.substring(cursor, match.start),
            if (baseAttributes.isNotEmpty)
              'attributes': Map<String, dynamic>.from(baseAttributes),
          });
        }
        result.add({
          'insert': match.group(0),
          'attributes': {...baseAttributes, 'link': internalLinkUrl(target)},
        });
        cursor = match.end;
      }
      if (!matched) {
        result.add(op);
        continue;
      }
      changed = true;
      if (cursor < insert.length) {
        result.add({
          'insert': insert.substring(cursor),
          if (baseAttributes.isNotEmpty)
            'attributes': Map<String, dynamic>.from(baseAttributes),
        });
      }
    }
    return changed ? jsonEncode(result) : content;
  } catch (_) {
    return content;
  }
}

/// Removes internal-link attributes before persisting the Delta, keeping the
/// visible `[[Title]]` syntax stable.
String stripInternalLinks(String content) {
  if (!content.contains(_internalLinkPrefix)) {
    return content;
  }
  try {
    final decoded = jsonDecode(content);
    if (decoded is! List) {
      return content;
    }
    var changed = false;
    final result = <dynamic>[];
    for (final raw in decoded) {
      if (raw is Map && raw['attributes'] is Map) {
        final attributes = (raw['attributes'] as Map).cast<String, dynamic>();
        final link = attributes['link'];
        if (link is String && internalLinkNoteId(link) != null) {
          changed = true;
          final nextAttributes = Map<String, dynamic>.from(attributes)
            ..remove('link');
          final next = <String, dynamic>{...raw.cast<String, dynamic>()};
          if (nextAttributes.isEmpty) {
            next.remove('attributes');
          } else {
            next['attributes'] = nextAttributes;
          }
          result.add(next);
          continue;
        }
      }
      result.add(raw);
    }
    return changed ? jsonEncode(result) : content;
  } catch (_) {
    return content;
  }
}
