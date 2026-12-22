import 'dart:js_interop';
import 'dart:typed_data';
import 'dart:ui_web' as ui_web;

import 'package:flutter/material.dart';
import 'package:web/web.dart' as web;

/// Embedded PDF preview for the browser.
///
/// PDFium via pdfrx injects a script tag that the app's Trusted Types CSP
/// blocks, so the web build hands the PDF bytes to the browser's native PDF
/// viewer through a blob URL in an iframe. This works without relaxing the
/// CSP and keeps the viewer interactive (scroll, zoom, download, print).
class PdfAttachmentView extends StatefulWidget {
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
  State<PdfAttachmentView> createState() => _PdfAttachmentViewState();
}

class _PdfAttachmentViewState extends State<PdfAttachmentView> {
  static int _nextViewId = 0;

  late String _viewType;
  late String _objectUrl;

  @override
  void initState() {
    super.initState();
    _configure();
  }

  @override
  void didUpdateWidget(covariant PdfAttachmentView oldWidget) {
    super.didUpdateWidget(oldWidget);
    final bytesChanged =
        oldWidget.bytes != widget.bytes ||
        oldWidget.sourceName != widget.sourceName;
    final pageChanged = oldWidget.initialPage != widget.initialPage;
    final titleChanged = oldWidget.title != widget.title;
    if (bytesChanged || pageChanged || titleChanged) {
      final previousUrl = _objectUrl;
      _configure();
      web.URL.revokeObjectURL(previousUrl);
    }
  }

  void _configure() {
    _objectUrl = createPdfBlobUrl(widget.bytes);
    final frameUrl = widget.initialPage > 1
        ? '$_objectUrl#page=${widget.initialPage}'
        : _objectUrl;
    _viewType = 'forevernote-pdf-${_nextViewId++}';
    final title = widget.title ?? widget.sourceName;
    ui_web.platformViewRegistry.registerViewFactory(_viewType, (int viewId) {
      return buildPdfViewerFrame(frameUrl: frameUrl, title: title);
    });
  }

  @override
  void dispose() {
    web.URL.revokeObjectURL(_objectUrl);
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final background = widget.backgroundColor;
    final child = HtmlElementView(viewType: _viewType);
    if (background == null) {
      return child;
    }
    return ColoredBox(color: background, child: child);
  }
}

@visibleForTesting
String createPdfBlobUrl(Uint8List bytes) {
  final blob = web.Blob(
    <JSAny>[bytes.toJS].toJS,
    web.BlobPropertyBag(type: 'application/pdf'),
  );
  return web.URL.createObjectURL(blob);
}

@visibleForTesting
web.HTMLIFrameElement buildPdfViewerFrame({
  required String frameUrl,
  required String title,
}) {
  final iframe = web.HTMLIFrameElement()
    ..src = frameUrl
    ..title = title;
  iframe.setAttribute(
    'style',
    'border:0;width:100%;height:100%;background:transparent;',
  );
  iframe.setAttribute('allowfullscreen', 'true');
  return iframe;
}
