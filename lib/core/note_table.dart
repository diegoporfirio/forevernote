import 'dart:convert';
import 'dart:math' as math;

const String tableEmbedType = 'table';
const int maxTableRows = 200;
const int maxTableColumns = 20;

const String _tableTokenPrefix = '\uE000FNTABLEPLACEHOLDER';
const String _tableTokenSuffix = 'Z';
final RegExp _tableTokenPattern = RegExp(
  '$_tableTokenPrefix([0-9a-f]+)-(\\d+)$_tableTokenSuffix',
);

/// Creates a per-import nonce that does not occur in [source], so literal
/// text in user content cannot collide with the table placeholder tokens.
String newTableTokenNonce(String source) {
  final random = math.Random.secure();
  for (var attempt = 0; attempt < 8; attempt++) {
    final nonce = List<String>.generate(
      8,
      (_) => random.nextInt(256).toRadixString(16).padLeft(2, '0'),
    ).join();
    if (!source.contains('$_tableTokenPrefix$nonce')) {
      return nonce;
    }
  }
  return DateTime.now().microsecondsSinceEpoch.toRadixString(16);
}

String tableToken(int index, {String nonce = '0'}) =>
    '$_tableTokenPrefix$nonce-$index$_tableTokenSuffix';

/// Structured data stored inside the `table` block embed.
class NoteTable {
  NoteTable._(
    this.rows,
    this.headerRow, {
    this.truncated = false,
    this.originalRowCount = 0,
    this.originalColumnCount = 0,
  });

  factory NoteTable({required List<List<String>> rows, bool headerRow = true}) {
    if (rows.isEmpty) {
      throw ArgumentError.value(rows, 'rows', 'must not be empty');
    }
    final rawColumns = rows.fold<int>(
      0,
      (maximum, row) => math.max(maximum, row.length),
    );
    if (rawColumns == 0) {
      throw ArgumentError.value(rows, 'rows', 'must have at least one cell');
    }
    final columnCount = math.min(rawColumns, maxTableColumns);
    final truncated =
        rows.length > maxTableRows || rawColumns > maxTableColumns;
    final normalized = <List<String>>[];
    for (final row in rows.take(maxTableRows)) {
      normalized.add(
        List<String>.unmodifiable(
          List<String>.generate(
            columnCount,
            (index) => index < row.length ? row[index] : '',
          ),
        ),
      );
    }
    return NoteTable._(
      List<List<String>>.unmodifiable(normalized),
      headerRow,
      truncated: truncated,
      originalRowCount: rows.length,
      originalColumnCount: rawColumns,
    );
  }

  factory NoteTable.empty({
    int rows = 3,
    int columns = 3,
    bool headerRow = true,
  }) {
    final safeRows = rows.clamp(1, maxTableRows);
    final safeColumns = columns.clamp(1, maxTableColumns);
    return NoteTable(
      rows: List<List<String>>.generate(
        safeRows,
        (_) => List<String>.filled(safeColumns, ''),
      ),
      headerRow: headerRow,
    );
  }

  final List<List<String>> rows;
  final bool headerRow;

  /// Whether rows or columns beyond the supported limits were dropped.
  final bool truncated;

  /// Row/column counts before any truncation, for user-facing warnings.
  final int originalRowCount;
  final int originalColumnCount;

  int get rowCount => rows.length;
  int get columnCount => rows.isEmpty ? 0 : rows.first.length;

  static NoteTable? fromJson(Map<String, dynamic>? json) {
    if (json == null) {
      return null;
    }
    final rawRows = json['rows'];
    if (rawRows is! List || rawRows.isEmpty) {
      return null;
    }
    var rawColumns = 0;
    for (final row in rawRows) {
      if (row is! List) {
        return null;
      }
      if (row.length > rawColumns) {
        rawColumns = row.length;
      }
    }
    if (rawColumns == 0) {
      return null;
    }
    final columnCount = math.min(rawColumns, maxTableColumns);
    final parsedRows = <List<String>>[];
    // Only materialize cells that can survive the table limits.
    for (final row in rawRows.take(maxTableRows)) {
      final cells = row is List ? row : const <Object?>[];
      parsedRows.add(
        List<String>.unmodifiable(
          List<String>.generate(
            columnCount,
            (column) => column < cells.length && cells[column] != null
                ? cells[column].toString()
                : '',
          ),
        ),
      );
    }
    final truncated =
        json['truncated'] == true ||
        rawRows.length > maxTableRows ||
        rawColumns > maxTableColumns;
    final originalRowCount = json['originalRowCount'];
    final originalColumnCount = json['originalColumnCount'];
    return NoteTable._(
      List<List<String>>.unmodifiable(parsedRows),
      json['headerRow'] is bool ? json['headerRow'] as bool : true,
      truncated: truncated,
      originalRowCount:
          originalRowCount is int && originalRowCount >= rawRows.length
          ? originalRowCount
          : rawRows.length,
      originalColumnCount:
          originalColumnCount is int && originalColumnCount >= rawColumns
          ? originalColumnCount
          : rawColumns,
    );
  }

  static NoteTable? tryDecode(Object? value) {
    if (value is! String || value.trim().isEmpty) {
      return null;
    }
    try {
      final decoded = jsonDecode(value);
      if (decoded is! Map) {
        return null;
      }
      return fromJson(decoded.cast<String, dynamic>());
    } catch (_) {
      // Malformed/untrusted embed payloads render as an empty placeholder.
      return null;
    }
  }

  String encode() => jsonEncode({
    'version': 1,
    'headerRow': headerRow,
    'rows': rows,
    if (truncated) 'truncated': true,
    if (truncated) 'originalRowCount': originalRowCount,
    if (truncated) 'originalColumnCount': originalColumnCount,
  });

  NoteTable _copyWithRows(List<List<String>> nextRows, {bool? headerRow}) {
    return NoteTable._(
      List<List<String>>.unmodifiable(nextRows),
      headerRow ?? this.headerRow,
      truncated: truncated,
      originalRowCount: originalRowCount,
      originalColumnCount: originalColumnCount,
    );
  }

  NoteTable withHeaderRow(bool value) {
    return _copyWithRows(rows, headerRow: value);
  }

  NoteTable withCell(int row, int column, String value) {
    if (row < 0 || row >= rowCount || column < 0 || column >= columnCount) {
      return this;
    }
    final updated = rows.map((cells) => cells.toList()).toList();
    updated[row][column] = value;
    return _copyWithRows(updated);
  }

  NoteTable addRow() {
    if (rowCount >= maxTableRows) {
      return this;
    }
    return _copyWithRows([...rows, List<String>.filled(columnCount, '')]);
  }

  NoteTable removeRow(int index) {
    if (rowCount <= 1 || index < 0 || index >= rowCount) {
      return this;
    }
    final updated = rows.map((cells) => cells.toList()).toList()
      ..removeAt(index);
    return _copyWithRows(updated);
  }

  NoteTable addColumn() {
    if (columnCount >= maxTableColumns) {
      return this;
    }
    return _copyWithRows([
      for (final cells in rows) [...cells, ''],
    ]);
  }

  NoteTable removeColumn(int index) {
    if (columnCount <= 1 || index < 0 || index >= columnCount) {
      return this;
    }
    return _copyWithRows([
      for (final cells in rows)
        [
          for (var column = 0; column < cells.length; column++)
            if (column != index) cells[column],
        ],
    ]);
  }

  String toPlainText() => rows.map((row) => row.join('  ')).join('\n');

  String toMarkdown() {
    String escapeCell(String cell) => cell
        .replaceAll('\r\n', '\n')
        .replaceAll('\r', '\n')
        .replaceAll('\\', r'\\')
        .replaceAll('\n', '<br>')
        .replaceAll('|', r'\|');
    final header = headerRow
        ? rows.first
        : List<String>.filled(columnCount, '');
    final body = headerRow ? rows.skip(1) : rows;
    final buffer = StringBuffer()
      ..writeln('| ${header.map(escapeCell).join(' | ')} |')
      ..writeln('| ${List<String>.filled(columnCount, '---').join(' | ')} |');
    for (final row in body) {
      buffer.writeln('| ${row.map(escapeCell).join(' | ')} |');
    }
    return buffer.toString().trimRight();
  }

  String toHtml() {
    const escape = HtmlEscape();
    String htmlCell(String cell) => escape
        .convert(cell.replaceAll('\r\n', '\n').replaceAll('\r', '\n'))
        .replaceAll('\n', '<br>');
    final buffer = StringBuffer(
      '<table border="1" cellpadding="6" cellspacing="0">',
    );
    if (headerRow) {
      buffer.write('<thead><tr>');
      for (final cell in rows.first) {
        buffer.write('<th>${htmlCell(cell)}</th>');
      }
      buffer.write('</tr></thead>');
    }
    buffer.write('<tbody>');
    final body = headerRow ? rows.skip(1) : rows;
    for (final row in body) {
      buffer.write('<tr>');
      for (final cell in row) {
        buffer.write('<td>${htmlCell(cell)}</td>');
      }
      buffer.write('</tr>');
    }
    buffer.write('</tbody></table>');
    return buffer.toString();
  }
}

/// Replaces placeholder tokens inserted in converted Markdown/HTML with table
/// embeds, preserving the surrounding Delta ops. Tables are block embeds, so a
/// line break is ensured before and after every table even when the converter
/// produced surrounding text inline.
List<Map<String, dynamic>> replaceTablePlaceholdersInDelta(
  List<dynamic> rawOps,
  Map<String, NoteTable> tables,
) {
  final result = <Map<String, dynamic>>[];
  var needsNewlineAfterEmbed = false;

  void addText(String text, Map<String, dynamic>? attributes) {
    if (text.isEmpty) {
      return;
    }
    if (needsNewlineAfterEmbed) {
      needsNewlineAfterEmbed = false;
      if (!text.startsWith('\n')) {
        result.add({'insert': '\n'});
      }
    }
    result.add({
      'insert': text,
      if (attributes != null)
        'attributes': Map<String, dynamic>.from(attributes),
    });
  }

  void addTable(NoteTable table) {
    if (result.isNotEmpty) {
      final last = result.last;
      final lastInsert = last['insert'];
      if (lastInsert is String) {
        if (!lastInsert.endsWith('\n')) {
          if (last['attributes'] == null) {
            result[result.length - 1] = {...last, 'insert': '$lastInsert\n'};
          } else {
            result.add({'insert': '\n'});
          }
        }
      } else if (lastInsert is Map) {
        result.add({'insert': '\n'});
      }
    }
    result.add({
      'insert': {tableEmbedType: table.encode()},
    });
    needsNewlineAfterEmbed = true;
  }

  for (final raw in rawOps) {
    if (raw is! Map) {
      continue;
    }
    final op = raw.cast<String, dynamic>();
    final insert = op['insert'];
    if (tables.isEmpty || insert is! String) {
      if (insert is Map && needsNewlineAfterEmbed) {
        result.add({'insert': '\n'});
        needsNewlineAfterEmbed = false;
      }
      result.add(op);
      continue;
    }
    final rawAttributes = op['attributes'];
    final attributes = rawAttributes is Map
        ? Map<String, dynamic>.from(rawAttributes)
        : null;
    var cursor = 0;
    var matched = false;
    for (final match in _tableTokenPattern.allMatches(insert)) {
      final table = tables[match.group(0)];
      if (table == null) {
        continue;
      }
      matched = true;
      if (match.start > cursor) {
        addText(insert.substring(cursor, match.start), attributes);
      }
      addTable(table);
      cursor = match.end;
    }
    if (!matched) {
      addText(insert, attributes);
      continue;
    }
    if (cursor < insert.length) {
      addText(insert.substring(cursor), attributes);
    }
  }
  if (needsNewlineAfterEmbed) {
    result.add({'insert': '\n'});
  }
  return result;
}
