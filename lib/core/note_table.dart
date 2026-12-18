import 'dart:convert';
import 'dart:math' as math;

const String tableEmbedType = 'table';
const int maxTableRows = 200;
const int maxTableColumns = 20;

const String _tableTokenPrefix = 'FNTABLEPLACEHOLDER';
const String _tableTokenSuffix = 'Z';
final RegExp _tableTokenPattern = RegExp(
  '$_tableTokenPrefix(\\d+)$_tableTokenSuffix',
);

String tableToken(int index) => '$_tableTokenPrefix$index$_tableTokenSuffix';

/// Structured data stored inside the `table` block embed.
class NoteTable {
  NoteTable._(this.rows, this.headerRow);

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
    return NoteTable._(List<List<String>>.unmodifiable(normalized), headerRow);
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
    final parsedRows = <List<String>>[];
    for (final row in rawRows) {
      if (row is! List) {
        return null;
      }
      parsedRows.add(
        row.map((cell) => cell == null ? '' : cell.toString()).toList(),
      );
    }
    try {
      return NoteTable(
        rows: parsedRows,
        headerRow: json['headerRow'] is bool ? json['headerRow'] as bool : true,
      );
    } on ArgumentError {
      return null;
    }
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
    } on FormatException {
      return null;
    }
  }

  String encode() =>
      jsonEncode({'version': 1, 'headerRow': headerRow, 'rows': rows});

  NoteTable withHeaderRow(bool value) {
    return NoteTable(rows: rows, headerRow: value);
  }

  NoteTable withCell(int row, int column, String value) {
    if (row < 0 || row >= rowCount || column < 0 || column >= columnCount) {
      return this;
    }
    final updated = rows.map((cells) => cells.toList()).toList();
    updated[row][column] = value;
    return NoteTable(rows: updated, headerRow: headerRow);
  }

  NoteTable addRow() {
    return NoteTable(
      rows: [...rows, List<String>.filled(columnCount, '')],
      headerRow: headerRow,
    );
  }

  NoteTable removeRow(int index) {
    if (rowCount <= 1 || index < 0 || index >= rowCount) {
      return this;
    }
    final updated = rows.map((cells) => cells.toList()).toList()
      ..removeAt(index);
    return NoteTable(rows: updated, headerRow: headerRow);
  }

  NoteTable addColumn() {
    return NoteTable(
      rows: [
        for (final cells in rows) [...cells, ''],
      ],
      headerRow: headerRow,
    );
  }

  NoteTable removeColumn(int index) {
    if (columnCount <= 1 || index < 0 || index >= columnCount) {
      return this;
    }
    return NoteTable(
      rows: [
        for (final cells in rows)
          [
            for (var column = 0; column < cells.length; column++)
              if (column != index) cells[column],
          ],
      ],
      headerRow: headerRow,
    );
  }

  String toPlainText() => rows.map((row) => row.join('  ')).join('\n');

  String toMarkdown() {
    String escapeCell(String cell) => cell
        .replaceAll('\r\n', '\n')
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
    final buffer = StringBuffer(
      '<table border="1" cellpadding="6" cellspacing="0">',
    );
    if (headerRow) {
      buffer.write('<thead><tr>');
      for (final cell in rows.first) {
        buffer.write('<th>${escape.convert(cell)}</th>');
      }
      buffer.write('</tr></thead>');
    }
    buffer.write('<tbody>');
    final body = headerRow ? rows.skip(1) : rows;
    for (final row in body) {
      buffer.write('<tr>');
      for (final cell in row) {
        buffer.write('<td>${escape.convert(cell)}</td>');
      }
      buffer.write('</tr>');
    }
    buffer.write('</tbody></table>');
    return buffer.toString();
  }
}

/// Replaces placeholder tokens inserted in converted Markdown/HTML with table
/// embeds, preserving the surrounding Delta ops.
List<Map<String, dynamic>> replaceTablePlaceholdersInDelta(
  List<dynamic> rawOps,
  Map<String, NoteTable> tables,
) {
  final result = <Map<String, dynamic>>[];
  for (final raw in rawOps) {
    if (raw is! Map) {
      continue;
    }
    final op = raw.cast<String, dynamic>();
    final insert = op['insert'];
    if (tables.isEmpty || insert is! String) {
      result.add(op);
      continue;
    }
    final attributes = op['attributes'];
    var cursor = 0;
    var matched = false;
    for (final match in _tableTokenPattern.allMatches(insert)) {
      final table = tables[match.group(0)];
      if (table == null) {
        continue;
      }
      matched = true;
      if (match.start > cursor) {
        result.add({
          'insert': insert.substring(cursor, match.start),
          if (attributes != null)
            'attributes': Map<String, dynamic>.from(attributes as Map),
        });
      }
      result.add({
        'insert': {tableEmbedType: table.encode()},
      });
      cursor = match.end;
    }
    if (!matched) {
      result.add(op);
      continue;
    }
    if (cursor < insert.length) {
      result.add({
        'insert': insert.substring(cursor),
        if (attributes != null)
          'attributes': Map<String, dynamic>.from(attributes as Map),
      });
    }
  }
  return result;
}
