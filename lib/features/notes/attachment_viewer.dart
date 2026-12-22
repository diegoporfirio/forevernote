import 'dart:convert';
import 'dart:typed_data';

import 'package:flutter/material.dart';

import '../../core/app_theme.dart';
import '../../core/formatting.dart';
import '../../data/app_database.dart';
import '../../l10n/app_strings.dart';
import 'pdf_attachment_view.dart';

enum AttachmentViewerKind { pdf, image, text, other }

bool isPdfAttachment(String mimeType, String name) {
  final mime = mimeType.toLowerCase();
  final lowerName = name.toLowerCase();
  return mime == 'application/pdf' || lowerName.endsWith('.pdf');
}

AttachmentViewerKind attachmentViewerKind(Attachment attachment) {
  final mime = attachment.mimeType.toLowerCase();
  final name = attachment.name.toLowerCase();
  if (isPdfAttachment(attachment.mimeType, attachment.name)) {
    return AttachmentViewerKind.pdf;
  }
  if (mime.startsWith('image/') ||
      RegExp(r'\.(png|jpe?g|gif|webp|bmp|heic|heif|tiff?)$').hasMatch(name)) {
    return AttachmentViewerKind.image;
  }
  if (mime.startsWith('text/') ||
      RegExp(r'\.(txt|md|markdown|csv|json|xml|log)$').hasMatch(name)) {
    return AttachmentViewerKind.text;
  }
  return AttachmentViewerKind.other;
}

Future<void> showAttachmentViewer(
  BuildContext context,
  Attachment attachment, {
  int initialPage = 1,
}) {
  return showDialog<void>(
    context: context,
    barrierDismissible: true,
    builder: (context) => _AttachmentViewerDialog(
      attachment: attachment,
      initialPage: initialPage,
    ),
  );
}

/// Opens a zoomable full-screen viewer for an image embedded in a note.
Future<void> showImageBytesViewer(
  BuildContext context,
  Uint8List bytes, {
  String? title,
}) {
  return showDialog<void>(
    context: context,
    barrierDismissible: true,
    builder: (context) =>
        _ImageViewerDialog(bytes: bytes, title: title ?? context.tr('Imagem')),
  );
}

class _ImageViewerDialog extends StatelessWidget {
  const _ImageViewerDialog({required this.bytes, required this.title});

  final Uint8List bytes;
  final String title;

  @override
  Widget build(BuildContext context) {
    final palette = context.palette;
    return Dialog(
      key: const ValueKey('image-viewer-dialog'),
      insetPadding: const EdgeInsets.all(20),
      clipBehavior: Clip.antiAlias,
      child: ConstrainedBox(
        constraints: const BoxConstraints(maxWidth: 1100, maxHeight: 900),
        child: Column(
          children: [
            Container(
              padding: const EdgeInsets.fromLTRB(18, 12, 8, 12),
              decoration: BoxDecoration(
                color: palette.surface,
                border: Border(bottom: BorderSide(color: palette.divider)),
              ),
              child: Row(
                children: [
                  Icon(Icons.image_outlined, size: 18, color: palette.accent),
                  const SizedBox(width: 10),
                  Expanded(
                    child: Text(
                      title,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: context.texts.titleSmall?.copyWith(
                        fontWeight: FontWeight.w600,
                      ),
                    ),
                  ),
                  IconButton(
                    tooltip: context.tr('Fechar'),
                    onPressed: () => Navigator.of(context).pop(),
                    icon: const Icon(Icons.close),
                  ),
                ],
              ),
            ),
            Expanded(
              child: ColoredBox(
                color: palette.paper,
                child: _ImageViewer(bytes: bytes),
              ),
            ),
          ],
        ),
      ),
    );
  }
}

class _AttachmentViewerDialog extends StatelessWidget {
  const _AttachmentViewerDialog({
    required this.attachment,
    required this.initialPage,
  });

  final Attachment attachment;
  final int initialPage;

  @override
  Widget build(BuildContext context) {
    final palette = context.palette;
    final kind = attachmentViewerKind(attachment);
    return Dialog(
      insetPadding: const EdgeInsets.all(20),
      clipBehavior: Clip.antiAlias,
      child: ConstrainedBox(
        constraints: const BoxConstraints(maxWidth: 1100, maxHeight: 900),
        child: Column(
          children: [
            Container(
              padding: const EdgeInsets.fromLTRB(18, 12, 8, 12),
              decoration: BoxDecoration(
                color: palette.surface,
                border: Border(bottom: BorderSide(color: palette.divider)),
              ),
              child: Row(
                children: [
                  Icon(_iconFor(kind), size: 18, color: palette.accent),
                  const SizedBox(width: 10),
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text(
                          attachment.name,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: context.texts.titleSmall?.copyWith(
                            fontWeight: FontWeight.w600,
                          ),
                        ),
                        Text(
                          '${formatBytes(attachment.size)} · ${attachment.mimeType}',
                          style: context.texts.bodySmall?.copyWith(
                            fontSize: 11,
                            color: palette.inkMuted,
                          ),
                        ),
                      ],
                    ),
                  ),
                  IconButton(
                    tooltip: context.tr('Fechar'),
                    onPressed: () => Navigator.of(context).pop(),
                    icon: const Icon(Icons.close),
                  ),
                ],
              ),
            ),
            Expanded(
              child: ColoredBox(
                color: palette.paper,
                child: switch (kind) {
                  AttachmentViewerKind.pdf => PdfAttachmentView(
                    bytes: attachment.bytes,
                    sourceName: attachment.id,
                    title: attachment.name,
                    initialPage: initialPage,
                    backgroundColor: palette.paper,
                  ),
                  AttachmentViewerKind.image => _ImageViewer(
                    bytes: attachment.bytes,
                  ),
                  AttachmentViewerKind.text => _TextViewer(
                    bytes: attachment.bytes,
                  ),
                  AttachmentViewerKind.other => _UnsupportedViewer(
                    attachment: attachment,
                  ),
                },
              ),
            ),
          ],
        ),
      ),
    );
  }

  IconData _iconFor(AttachmentViewerKind kind) {
    return switch (kind) {
      AttachmentViewerKind.pdf => Icons.picture_as_pdf_outlined,
      AttachmentViewerKind.image => Icons.image_outlined,
      AttachmentViewerKind.text => Icons.description_outlined,
      AttachmentViewerKind.other => Icons.attach_file,
    };
  }
}

class _ImageViewer extends StatelessWidget {
  const _ImageViewer({required this.bytes});

  final Uint8List bytes;

  @override
  Widget build(BuildContext context) {
    return InteractiveViewer(
      key: const ValueKey('image-viewer'),
      minScale: 0.5,
      maxScale: 6,
      child: Center(
        child: Image.memory(
          bytes,
          semanticLabel: context.tr('Imagem'),
          cacheWidth: 1600,
          fit: BoxFit.contain,
          errorBuilder: (context, error, stackTrace) => Center(
            child: Padding(
              padding: const EdgeInsets.all(24),
              child: Text(
                context.tr('Não foi possível abrir a imagem.'),
                textAlign: TextAlign.center,
              ),
            ),
          ),
        ),
      ),
    );
  }
}

class _TextViewer extends StatelessWidget {
  const _TextViewer({required this.bytes});

  final Uint8List bytes;

  @override
  Widget build(BuildContext context) {
    String text;
    try {
      text = utf8.decode(bytes, allowMalformed: true);
    } catch (_) {
      text = '';
    }
    return SingleChildScrollView(
      padding: const EdgeInsets.all(24),
      child: SelectableText(
        text.isEmpty ? context.tr('Arquivo de texto vazio.') : text,
        style: context.texts.bodyMedium?.copyWith(height: 1.5),
      ),
    );
  }
}

class _UnsupportedViewer extends StatelessWidget {
  const _UnsupportedViewer({required this.attachment});

  final Attachment attachment;

  @override
  Widget build(BuildContext context) {
    final palette = context.palette;
    return Center(
      child: Padding(
        padding: const EdgeInsets.all(24),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Icon(
              Icons.insert_drive_file_outlined,
              size: 42,
              color: palette.inkMuted,
            ),
            const SizedBox(height: 12),
            Text(
              context.tr('Pré-visualização indisponível para este formato.'),
              textAlign: TextAlign.center,
              style: context.texts.bodyMedium,
            ),
            const SizedBox(height: 6),
            Text(
              context.tr(
                'Use “Salvar como…” para abrir o arquivo em outro aplicativo.',
              ),
              textAlign: TextAlign.center,
              style: context.texts.bodySmall?.copyWith(color: palette.inkMuted),
            ),
          ],
        ),
      ),
    );
  }
}
