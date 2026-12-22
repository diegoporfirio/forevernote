import 'dart:convert';
import 'dart:ui' as ui;

import 'package:flutter/services.dart';
import 'package:flutter_quill/quill_delta.dart' show Delta;
import 'package:flutter_quill_to_pdf/flutter_quill_to_pdf.dart';
import 'package:pdf/pdf.dart' show PdfColors;
import 'package:pdf/widgets.dart' as pw;

import '../core/delta_utils.dart';
import '../core/note_table.dart';
import '../l10n/app_strings.dart';

class PdfService {
  const PdfService();

  static Future<pw.ThemeData>? _cachedTheme;

  static Future<pw.ThemeData> _theme() {
    final cached = _cachedTheme;
    if (cached != null) {
      return cached;
    }
    final future = _loadTheme();
    _cachedTheme = future;
    // A failed asset load must not stay cached forever; a later export can
    // retry instead of failing for the rest of the process lifetime.
    future.then<void>(
      (_) {},
      onError: (Object error, StackTrace stackTrace) {
        if (identical(_cachedTheme, future)) {
          _cachedTheme = null;
        }
      },
    );
    return future;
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
      document: Delta.fromJson(decoded),
      fallbacks: const [],
      themeData: await _theme(),
      textDirection: ui.TextDirection.ltr,
      customBuilders: [_tableBuilder()],
    );
    final document = await converter.createDocument();
    if (document == null) {
      throw StateError(AppStrings.tr('Não foi possível gerar o PDF.'));
    }
    return Uint8List.fromList(await document.save());
  }

  CustomWidget _tableBuilder() {
    String? tableData(dynamic paragraph) {
      for (final line in paragraph.lines) {
        for (final fragment in line.fragments) {
          final data = fragment.data;
          if (data is Map && data[tableEmbedType] is String) {
            return data[tableEmbedType] as String;
          }
        }
      }
      return null;
    }

    return CustomWidget(
      predicate: (paragraph) {
        if (!paragraph.isEmbed) {
          return false;
        }
        return tableData(paragraph) != null;
      },
      widgetCallback: (paragraph, blockAttributes, [extra]) {
        final table = NoteTable.tryDecode(tableData(paragraph));
        if (table == null) {
          return pw.SizedBox();
        }
        return pw.Padding(
          padding: const pw.EdgeInsets.symmetric(vertical: 6),
          child: pw.Table(
            border: pw.TableBorder.all(width: 0.5, color: PdfColors.grey500),
            children: [
              for (var rowIndex = 0; rowIndex < table.rowCount; rowIndex++)
                pw.TableRow(
                  decoration: table.headerRow && rowIndex == 0
                      ? const pw.BoxDecoration(color: PdfColors.grey300)
                      : null,
                  children: [
                    for (final cell in table.rows[rowIndex])
                      pw.Padding(
                        padding: const pw.EdgeInsets.all(4),
                        child: pw.Text(
                          cell.isEmpty ? ' ' : cell,
                          style: table.headerRow && rowIndex == 0
                              ? pw.TextStyle(fontWeight: pw.FontWeight.bold)
                              : null,
                        ),
                      ),
                  ],
                ),
            ],
          ),
        );
      },
    );
  }
}
