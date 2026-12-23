import 'package:flutter/material.dart';
import 'package:flutter_quill/flutter_quill.dart';

import '../../core/app_theme.dart';
import '../../core/delta_utils.dart';
import '../../core/formatting.dart';
import '../../data/app_database.dart';
import '../../l10n/app_strings.dart';
import 'attachment_viewer.dart';
import 'pdf_attachment_view.dart';

/// Inserts an inline PDF attachment embed at the current selection.
void insertPdfAttachmentEmbed(QuillController controller, String attachmentId) {
  final selection = controller.selection;
  final length = controller.document.length;
  final rawIndex = selection.isValid ? selection.start : length;
  final index = rawIndex < 0 ? 0 : (rawIndex > length ? length : rawIndex);
  controller.replaceText(
    index,
    0,
    BlockEmbed(pdfAttachmentEmbedType, attachmentId),
    TextSelection.collapsed(offset: index + 1),
  );
}

class PdfAttachmentEmbedBuilder extends EmbedBuilder {
  const PdfAttachmentEmbedBuilder({
    required this.loadAttachment,
    this.viewerBuilder,
  });

  final Future<Attachment?> Function(String attachmentId) loadAttachment;
  final Widget Function(Attachment attachment)? viewerBuilder;

  @override
  String get key => pdfAttachmentEmbedType;

  @override
  bool get expanded => true;

  @override
  String toPlainText(dynamic node) => AppStrings.tr('[PDF anexado]');

  @override
  Widget build(BuildContext context, EmbedContext embedContext) {
    final raw = embedContext.node.value.data;
    final attachmentId = raw is String ? raw.trim() : '';
    if (attachmentId.isEmpty) {
      return _PdfStatusCard(
        icon: Icons.picture_as_pdf_outlined,
        label: context.tr('PDF anexado inválido.'),
      );
    }
    return PdfAttachmentEmbed(
      attachmentId: attachmentId,
      loadAttachment: loadAttachment,
      viewerBuilder: viewerBuilder,
    );
  }
}

class PdfAttachmentEmbed extends StatefulWidget {
  const PdfAttachmentEmbed({
    super.key,
    required this.attachmentId,
    required this.loadAttachment,
    this.viewerBuilder,
  });

  final String attachmentId;
  final Future<Attachment?> Function(String attachmentId) loadAttachment;
  final Widget Function(Attachment attachment)? viewerBuilder;

  @override
  State<PdfAttachmentEmbed> createState() => _PdfAttachmentEmbedState();
}

class _PdfAttachmentEmbedState extends State<PdfAttachmentEmbed> {
  late Future<Attachment?> _attachmentFuture;

  @override
  void initState() {
    super.initState();
    _attachmentFuture = widget.loadAttachment(widget.attachmentId);
  }

  @override
  void didUpdateWidget(covariant PdfAttachmentEmbed oldWidget) {
    super.didUpdateWidget(oldWidget);
    // Only the attachment identity matters (see AttachmentEmbed): fresh
    // loader closures per parent build must not refetch the whole PDF.
    if (oldWidget.attachmentId != widget.attachmentId) {
      _attachmentFuture = widget.loadAttachment(widget.attachmentId);
    }
  }

  @override
  Widget build(BuildContext context) {
    return FutureBuilder<Attachment?>(
      future: _attachmentFuture,
      builder: (context, snapshot) {
        if (snapshot.connectionState != ConnectionState.done) {
          return _PdfStatusCard(
            key: const ValueKey('pdf-embed-loading'),
            progress: true,
            label: context.tr('Carregando PDF…'),
          );
        }
        if (snapshot.hasError) {
          return _PdfStatusCard(
            icon: Icons.picture_as_pdf_outlined,
            label: context.tr('Não foi possível carregar o PDF anexado.'),
          );
        }
        final attachment = snapshot.data;
        if (attachment == null) {
          return _PdfStatusCard(
            icon: Icons.picture_as_pdf_outlined,
            label: context.tr('PDF anexado não encontrado.'),
          );
        }
        if (attachment.bytes.isEmpty) {
          if (!attachment.cached && attachment.size > 0) {
            return _PdfStatusCard(
              icon: Icons.cloud_download_outlined,
              label: context.tr(
                'PDF na nuvem — conecte-se ao Google Drive para baixar.',
              ),
              actionLabel: context.tr('Tentar novamente'),
              onAction: () {
                setState(() {
                  _attachmentFuture = widget.loadAttachment(
                    widget.attachmentId,
                  );
                });
              },
            );
          }
          return _PdfStatusCard(
            icon: Icons.picture_as_pdf_outlined,
            label: context.tr('O PDF anexado está vazio.'),
          );
        }
        return PdfAttachmentCard(
          attachment: attachment,
          viewerBuilder: widget.viewerBuilder,
        );
      },
    );
  }
}

class PdfAttachmentCard extends StatelessWidget {
  const PdfAttachmentCard({
    super.key,
    required this.attachment,
    this.viewerBuilder,
  });

  final Attachment attachment;
  final Widget Function(Attachment attachment)? viewerBuilder;

  @override
  Widget build(BuildContext context) {
    final palette = context.palette;
    final previewHeight = (MediaQuery.sizeOf(context).height * 0.55)
        .clamp(240.0, 480.0)
        .toDouble();
    return Padding(
      key: const ValueKey('pdf-embed'),
      padding: const EdgeInsets.symmetric(vertical: 6),
      child: ConstrainedBox(
        constraints: const BoxConstraints(maxWidth: 760),
        child: Material(
          color: palette.surface,
          shape: RoundedRectangleBorder(
            borderRadius: BorderRadius.circular(12),
            side: BorderSide(color: palette.divider),
          ),
          clipBehavior: Clip.antiAlias,
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Container(
                padding: const EdgeInsets.fromLTRB(12, 6, 4, 6),
                decoration: BoxDecoration(
                  color: palette.surfaceMuted,
                  border: Border(bottom: BorderSide(color: palette.divider)),
                ),
                child: Row(
                  children: [
                    Icon(
                      Icons.picture_as_pdf_outlined,
                      size: 18,
                      color: palette.accent,
                    ),
                    const SizedBox(width: 8),
                    Expanded(
                      child: InkWell(
                        key: const ValueKey('pdf-embed-open-title'),
                        onTap: () => showAttachmentViewer(context, attachment),
                        child: Padding(
                          padding: const EdgeInsets.symmetric(vertical: 4),
                          child: Column(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            mainAxisSize: MainAxisSize.min,
                            children: [
                              Text(
                                attachment.name,
                                maxLines: 1,
                                overflow: TextOverflow.ellipsis,
                                style: context.texts.titleSmall?.copyWith(
                                  fontSize: 12.5,
                                  fontWeight: FontWeight.w600,
                                ),
                              ),
                              Text(
                                '${formatBytes(attachment.size)} · ${attachment.mimeType}',
                                maxLines: 1,
                                overflow: TextOverflow.ellipsis,
                                style: context.texts.bodySmall?.copyWith(
                                  fontSize: 10.5,
                                  color: palette.inkMuted,
                                ),
                              ),
                            ],
                          ),
                        ),
                      ),
                    ),
                    IconButton(
                      key: const ValueKey('pdf-embed-open'),
                      tooltip: context.tr('Abrir em tela cheia'),
                      visualDensity: VisualDensity.compact,
                      iconSize: 18,
                      onPressed: () =>
                          showAttachmentViewer(context, attachment),
                      icon: const Icon(Icons.open_in_full),
                    ),
                  ],
                ),
              ),
              SizedBox(
                key: const ValueKey('pdf-embed-viewer'),
                height: previewHeight,
                child: viewerBuilder != null
                    ? viewerBuilder!(attachment)
                    : PdfAttachmentView(
                        bytes: attachment.bytes,
                        sourceName: attachment.id,
                        title: attachment.name,
                        backgroundColor: palette.paper,
                      ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

class _PdfStatusCard extends StatelessWidget {
  const _PdfStatusCard({
    super.key,
    required this.label,
    this.icon,
    this.progress = false,
    this.actionLabel,
    this.onAction,
  });

  final String label;
  final IconData? icon;
  final bool progress;
  final String? actionLabel;
  final VoidCallback? onAction;

  @override
  Widget build(BuildContext context) {
    final palette = context.palette;
    return Container(
      margin: const EdgeInsets.symmetric(vertical: 4),
      padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 8),
      decoration: BoxDecoration(
        color: palette.surfaceMuted,
        borderRadius: BorderRadius.circular(8),
        border: Border.all(color: palette.divider),
      ),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          if (progress)
            const SizedBox(
              width: 14,
              height: 14,
              child: CircularProgressIndicator(strokeWidth: 2),
            )
          else
            Icon(
              icon ?? Icons.picture_as_pdf_outlined,
              size: 16,
              color: palette.inkMuted,
            ),
          const SizedBox(width: 8),
          Flexible(
            child: Text(
              label,
              style: context.texts.bodySmall?.copyWith(color: palette.inkMuted),
            ),
          ),
          if (actionLabel != null && onAction != null) ...[
            const SizedBox(width: 8),
            TextButton(
              onPressed: onAction,
              style: TextButton.styleFrom(
                visualDensity: VisualDensity.compact,
                padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 4),
              ),
              child: Text(actionLabel!),
            ),
          ],
        ],
      ),
    );
  }
}
