import 'dart:convert';
import 'dart:ui' as ui;

import 'package:flutter/services.dart';
import 'package:flutter_quill/quill_delta.dart' show Delta;
import 'package:flutter_quill_to_pdf/flutter_quill_to_pdf.dart';
import 'package:pdf/widgets.dart' as pw;

import '../core/delta_utils.dart';
import '../core/note_table.dart';
import '../l10n/app_strings.dart';

class PdfService {
  const PdfService();

  static Future<pw.ThemeData>? _cachedTheme;

  static Future<pw.ThemeData> _theme() {
    return _cachedTheme ??= _loadTheme();
  }

  static Future<pw.ThemeData> _loadTheme() async {
    final base = pw.Font.ttf(
      await rootBundle.load('assets/fonts/Inter-Regular.ttf'),
    );
    final bold = pw.Font.ttf(
      await rootBundle.load('assets/fonts/Inter-SemiBold.ttf'),
    );
    final italic = pw.Font.ttf(
      await rootBundle.load('assets/fonts/Inter-Italic.ttf'),
    );
    return pw.ThemeData.withFont(base: base, bold: bold, italic: italic);
  }

  /// Generates a PDF from a note's Delta.
  Future<Uint8List> exportDelta(String deltaJson, {String? title}) async {
    final decoded = jsonDecode(deltaJsonForExport(deltaJson));
    if (decoded is! List) {
      throw FormatException(AppStrings.tr('Conteúdo da nota inválido.'));
    }
    final converter = PDFConverter(
      pageFormat: PDFPageFormat.a4,
      document: Delta.fromJson(_replaceTablesWithText(decoded)),
      fallbacks: const [],
      themeData: await _theme(),
      textDirection: ui.TextDirection.ltr,
    );
    final document = await converter.createDocument();
    if (document == null) {
      throw StateError(AppStrings.tr('Não foi possível gerar o PDF.'));
    }
    return Uint8List.fromList(await document.save());
  }

  List<dynamic> _replaceTablesWithText(List<dynamic> ops) {
    final result = <dynamic>[];
    for (final raw in ops) {
      if (raw is Map) {
        final op = raw.cast<String, dynamic>();
        final insert = op['insert'];
        if (insert is Map && insert.containsKey(tableEmbedType)) {
          final table = NoteTable.tryDecode(insert[tableEmbedType]);
          if (table != null) {
            for (var rowIndex = 0; rowIndex < table.rowCount; rowIndex++) {
              final row = table.rows[rowIndex];
              final isHeader = table.headerRow && rowIndex == 0;
              result.add(<String, dynamic>{
                'insert': row.join('  |  '),
                if (isHeader) 'attributes': {'bold': true},
              });
              result.add(<String, dynamic>{'insert': '\n'});
            }
            continue;
          }
        }
      }
      result.add(raw);
    }
    return result;
  }
}
