import 'dart:typed_data';

import 'package:flutter/material.dart';
import 'package:pdfrx/pdfrx.dart';

/// Embedded PDF preview. Native platforms render through PDFium via pdfrx.
class PdfAttachmentView extends StatelessWidget {
  const PdfAttachmentView({
    super.key,
    required this.bytes,
    required this.sourceName,
    this.title,
    this.initialPage = 1,
    this.backgroundColor,
  });

  final Uint8List bytes;
  final String sourceName;
  final String? title;
  final int initialPage;
  final Color? backgroundColor;

  @override
  Widget build(BuildContext context) {
    return PdfViewer.data(
      bytes,
      sourceName: sourceName,
      initialPageNumber: initialPage,
      params: PdfViewerParams(
        backgroundColor: backgroundColor ?? Colors.transparent,
      ),
    );
  }
}
