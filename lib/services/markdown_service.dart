import 'dart:convert';

import 'package:flutter_quill/quill_delta.dart' show Delta;
import 'package:markdown/markdown.dart' as md;

import '../core/delta_utils.dart';
import '../core/note_table.dart';
import '../l10n/app_strings.dart';

import 'package:markdown_quill/markdown_quill.dart';

class MarkdownService {
  const MarkdownService();

  /// Converts a note Delta to Markdown for export.
  String exportDelta(String deltaJson) {
    try {
      final decoded = jsonDecode(deltaJsonForExport(deltaJson));
      if (decoded is! List) {
        return '';
      }
      final delta = Delta.fromJson(decoded);
      return DeltaToMarkdown(
        customEmbedHandlers: {
          tableEmbedType: (embed, out) {
            final table = NoteTable.tryDecode(embed.value.data);
            if (table == null) {
              out.write(AppStrings.tr('[tabela inválida]'));
              return;
            }
            out.write(table.toMarkdown());
          },
        },
      ).convert(delta);
    } catch (_) {
      return '';
    }
  }

  /// Converts imported Markdown into a Delta ready to be saved in the note.
  String importMarkdown(String markdown) {
    final prepared = _prepareMarkdown(markdown);
    final document = md.Document(
      encodeHtml: false,
      extensionSet: md.ExtensionSet.gitHubFlavored,
    );
    final converter = MarkdownToDelta(markdownDocument: document);
    final delta = converter.convert(prepared.markdown);
    if (prepared.tables.isEmpty) {
      return sanitizeDeltaLinks(jsonEncode(delta.toJson()));
    }
    final ops = replaceTablePlaceholdersInDelta(
      delta.toJson(),
      prepared.tables,
    );
    return sanitizeDeltaLinks(jsonEncode(ops));
  }
}

class _PreparedMarkdown {
  const _PreparedMarkdown(this.markdown, this.tables);

  final String markdown;
  final Map<String, NoteTable> tables;
}

_PreparedMarkdown _prepareMarkdown(String markdown) {
  final lines = markdown.replaceAll('\r\n', '\n').split('\n');
  final output = <String>[];
  final tables = <String, NoteTable>{};
  final nonce = newTableTokenNonce(markdown);
  var inCodeFence = false;
  var index = 0;
  while (index < lines.length) {
    final line = lines[index];
    final trimmed = line.trim();
    if (trimmed.startsWith('```')) {
      inCodeFence = !inCodeFence;
      output.add(line);
      index++;
      continue;
    }
    if (!inCodeFence && index + 1 < lines.length) {
      final headerCells = _splitMarkdownTableRow(line);
      final separatorCells = _splitMarkdownTableRow(lines[index + 1]);
      if (headerCells != null &&
          separatorCells != null &&
          headerCells.length == separatorCells.length &&
          separatorCells.every(_isTableSeparatorCell)) {
        final rows = <List<String>>[headerCells];
        var next = index + 2;
        while (next < lines.length) {
          final rowLine = lines[next];
          if (rowLine.trim().isEmpty) {
            break;
          }
          final cells = _splitMarkdownTableRow(rowLine);
          if (cells == null) {
            break;
          }
          rows.add(cells);
          next++;
        }
        final token = tableToken(tables.length, nonce: nonce);
        final blankHeader =
            rows.length > 1 && rows.first.every((cell) => cell.trim().isEmpty);
        tables[token] = NoteTable(
          rows: blankHeader ? rows.skip(1).toList() : rows,
          headerRow: !blankHeader,
        );
        output.add(token);
        index = next;
        continue;
      }
    }
    output.add(line);
    index++;
  }
  return _PreparedMarkdown(output.join('\n'), tables);
}

List<String>? _splitMarkdownTableRow(String line) {
  var trimmed = line.trim();
  if (trimmed.isEmpty || !trimmed.contains('|')) {
    return null;
  }
  if (trimmed.startsWith('|')) {
    trimmed = trimmed.substring(1);
  }
  if (trimmed.endsWith('|') && !trimmed.endsWith(r'\|')) {
    trimmed = trimmed.substring(0, trimmed.length - 1);
  }
  final cells = <String>[];
  final current = StringBuffer();
  var escaped = false;
  for (var index = 0; index < trimmed.length; index++) {
    final char = trimmed[index];
    if (escaped) {
      if (char == '|' || char == '\\') {
        current.write(char);
      } else {
        current
          ..write('\\')
          ..write(char);
      }
      escaped = false;
      continue;
    }
    if (char == '\\') {
      escaped = true;
      continue;
    }
    if (char == '|') {
      cells.add(_cleanMarkdownCell(current.toString()));
      current.clear();
      continue;
    }
    current.write(char);
  }
  if (escaped) {
    current.write('\\');
  }
  cells.add(_cleanMarkdownCell(current.toString()));
  return cells;
}

String _cleanMarkdownCell(String raw) {
  return raw.trim().replaceAll(
    RegExp(r'<br\s*/?>', caseSensitive: false),
    '\n',
  );
}

bool _isTableSeparatorCell(String cell) =>
    RegExp(r'^:?-+:?$').hasMatch(cell.trim());
