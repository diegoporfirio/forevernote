import 'package:flutter/material.dart';
import 'package:flutter_quill/flutter_quill.dart';

import '../../core/app_theme.dart';
import '../../core/delta_utils.dart';
import '../../core/formatting.dart';
import '../../core/text_decoding.dart';
import '../../data/app_database.dart';
import '../../l10n/app_strings.dart';
import 'attachment_viewer.dart';
import 'pdf_embed.dart';

/// Inserts an inline attachment embed at the current selection.
void insertAttachmentEmbed(QuillController controller, String attachmentId) {
  final selection = controller.selection;
  final length = controller.document.length;
  final rawIndex = selection.isValid ? selection.start : length;
  final index = rawIndex < 0 ? 0 : (rawIndex > length ? length : rawIndex);
  controller.replaceText(
    index,
    0,
    BlockEmbed(attachmentEmbedType, attachmentId),
    TextSelection.collapsed(offset: index + 1),
  );
}

class AttachmentEmbedBuilder extends EmbedBuilder {
  const AttachmentEmbedBuilder({
    required this.loadAttachment,
    this.pdfViewerBuilder,
  });

  final Future<Attachment?> Function(String attachmentId) loadAttachment;
  final Widget Function(Attachment attachment)? pdfViewerBuilder;

  @override
  String get key => attachmentEmbedType;

  @override
  bool get expanded => true;

  @override
  String toPlainText(dynamic node) => AppStrings.tr('[anexo]');

  @override
  Widget build(BuildContext context, EmbedContext embedContext) {
    final raw = embedContext.node.value.data;
    final attachmentId = raw is String ? raw.trim() : '';
    if (attachmentId.isEmpty) {
      return _AttachmentStatusCard(
        icon: Icons.attach_file,
        label: context.tr('Anexo inválido.'),
      );
    }
    return AttachmentEmbed(
      attachmentId: attachmentId,
      loadAttachment: loadAttachment,
      pdfViewerBuilder: pdfViewerBuilder,
    );
  }
}

/// Renders an attached file inline in the note body.
///
/// Images, PDFs and text files show a real preview; other formats show a file
/// card. Every kind can be opened in the full-screen attachment viewer.
class AttachmentEmbed extends StatefulWidget {
  const AttachmentEmbed({
    super.key,
    required this.attachmentId,
    required this.loadAttachment,
    this.pdfViewerBuilder,
  });

  final String attachmentId;
  final Future<Attachment?> Function(String attachmentId) loadAttachment;
  final Widget Function(Attachment attachment)? pdfViewerBuilder;

  @override
  State<AttachmentEmbed> createState() => _AttachmentEmbedState();
}

class _AttachmentEmbedState extends State<AttachmentEmbed> {
  late Future<Attachment?> _attachmentFuture;

  @override
  void initState() {
    super.initState();
    _attachmentFuture = widget.loadAttachment(widget.attachmentId);
  }

  @override
  void didUpdateWidget(covariant AttachmentEmbed oldWidget) {
    super.didUpdateWidget(oldWidget);
    // Only the attachment identity matters: parents pass fresh closures on
    // every build, so comparing loader identity would refetch (and flicker)
    // the full payload on each editor rebuild.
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
          return _AttachmentStatusCard(
            key: const ValueKey('attachment-embed-loading'),
            progress: true,
            label: context.tr('Carregando anexo…'),
          );
        }
        if (snapshot.hasError) {
          return _AttachmentStatusCard(
            icon: Icons.attach_file,
            label: context.tr('Não foi possível carregar o anexo.'),
          );
        }
        final attachment = snapshot.data;
        if (attachment == null) {
          return _AttachmentStatusCard(
            icon: Icons.attach_file,
            label: context.tr('Anexo não encontrado.'),
          );
        }
        if (attachment.bytes.isEmpty) {
          if (!attachment.cached && attachment.size > 0) {
            return _AttachmentStatusCard(
              icon: Icons.cloud_download_outlined,
              label: context.tr(
                'Anexo na nuvem — conecte-se ao Google Drive para baixar.',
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
          return _AttachmentStatusCard(
            icon: Icons.attach_file,
            label: context.tr('O anexo está vazio.'),
          );
        }
        return switch (attachmentViewerKind(attachment)) {
          AttachmentViewerKind.pdf => PdfAttachmentCard(
            attachment: attachment,
            viewerBuilder: widget.pdfViewerBuilder,
          ),
          AttachmentViewerKind.image => _ImageAttachmentCard(
            attachment: attachment,
          ),
          AttachmentViewerKind.text => _TextAttachmentCard(
            attachment: attachment,
          ),
          AttachmentViewerKind.word => _WordAttachmentCard(
            attachment: attachment,
          ),
          AttachmentViewerKind.other => _OtherAttachmentCard(
            attachment: attachment,
          ),
        };
      },
    );
  }
}

class _AttachmentCardShell extends StatelessWidget {
  const _AttachmentCardShell({
    required this.attachment,
    required this.icon,
    required this.body,
  });

  final Attachment attachment;
  final IconData icon;
  final Widget body;

  @override
  Widget build(BuildContext context) {
    final palette = context.palette;
    return Padding(
      key: ValueKey('attachment-embed-${attachment.id}'),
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
            mainAxisSize: MainAxisSize.min,
            children: [
              Container(
                padding: const EdgeInsets.fromLTRB(12, 6, 4, 6),
                decoration: BoxDecoration(
                  color: palette.surfaceMuted,
                  border: Border(bottom: BorderSide(color: palette.divider)),
                ),
                child: Row(
                  children: [
                    Icon(icon, size: 18, color: palette.accent),
                    const SizedBox(width: 8),
                    Expanded(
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
                    IconButton(
                      key: ValueKey('attachment-embed-open-${attachment.id}'),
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
              body,
            ],
          ),
        ),
      ),
    );
  }
}

class _ImageAttachmentCard extends StatelessWidget {
  const _ImageAttachmentCard({required this.attachment});

  final Attachment attachment;

  @override
  Widget build(BuildContext context) {
    final palette = context.palette;
    final previewHeight = (MediaQuery.sizeOf(context).height * 0.45)
        .clamp(180.0, 420.0)
        .toDouble();
    return _AttachmentCardShell(
      attachment: attachment,
      icon: Icons.image_outlined,
      body: InkWell(
        key: ValueKey('attachment-embed-image-${attachment.id}'),
        onTap: () => showAttachmentViewer(context, attachment),
        child: Container(
          width: double.infinity,
          constraints: BoxConstraints(maxHeight: previewHeight),
          color: palette.paper,
          alignment: Alignment.center,
          child: Image.memory(
            attachment.bytes,
            semanticLabel: attachment.name,
            // Bound decode size: previews never need more than this.
            cacheWidth: 1200,
            fit: BoxFit.contain,
            errorBuilder: (context, error, stackTrace) => Padding(
              padding: const EdgeInsets.all(16),
              child: Text(
                context.tr('Não foi possível abrir a imagem.'),
                style: context.texts.bodySmall?.copyWith(
                  color: palette.inkMuted,
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }
}

class _TextAttachmentCard extends StatelessWidget {
  const _TextAttachmentCard({required this.attachment});

  final Attachment attachment;

  static const int maxPreviewChars = 2000;

  @override
  Widget build(BuildContext context) {
    final palette = context.palette;
    final decoded = decodeTextBytes(attachment.bytes);
    final text = decoded.length > maxPreviewChars
        ? decoded.substring(0, maxPreviewChars)
        : decoded;
    return _AttachmentCardShell(
      attachment: attachment,
      icon: Icons.description_outlined,
      body: InkWell(
        key: ValueKey('attachment-embed-text-${attachment.id}'),
        onTap: () => showAttachmentViewer(context, attachment),
        child: Container(
          key: const ValueKey('attachment-embed-text'),
          width: double.infinity,
          constraints: const BoxConstraints(maxHeight: 220),
          padding: const EdgeInsets.all(12),
          color: palette.paper,
          child: text.trim().isEmpty
              ? Text(
                  context.tr('Arquivo de texto vazio.'),
                  style: context.texts.bodySmall?.copyWith(
                    color: palette.inkMuted,
                  ),
                )
              : Text(
                  text,
                  maxLines: 12,
                  overflow: TextOverflow.ellipsis,
                  style: context.texts.bodySmall?.copyWith(height: 1.5),
                ),
        ),
      ),
    );
  }
}

class _WordAttachmentCard extends StatelessWidget {
  const _WordAttachmentCard({required this.attachment});

  final Attachment attachment;

  @override
  Widget build(BuildContext context) {
    final palette = context.palette;
    return _AttachmentCardShell(
      attachment: attachment,
      icon: Icons.article_outlined,
      body: InkWell(
        key: ValueKey('attachment-embed-word-${attachment.id}'),
        onTap: () => showAttachmentViewer(context, attachment),
        child: Container(
          key: const ValueKey('attachment-embed-word'),
          width: double.infinity,
          padding: const EdgeInsets.all(14),
          color: palette.paper,
          child: Row(
            children: [
              Icon(Icons.article_outlined, size: 20, color: palette.accent),
              const SizedBox(width: 8),
              Expanded(
                child: Text(
                  context.tr('Documento do Word — toque para visualizar.'),
                  style: context.texts.bodySmall?.copyWith(
                    color: palette.inkMuted,
                  ),
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

class _OtherAttachmentCard extends StatelessWidget {
  const _OtherAttachmentCard({required this.attachment});

  final Attachment attachment;

  @override
  Widget build(BuildContext context) {
    final palette = context.palette;
    return _AttachmentCardShell(
      attachment: attachment,
      icon: Icons.insert_drive_file_outlined,
      body: InkWell(
        key: ValueKey('attachment-embed-file-${attachment.id}'),
        onTap: () => showAttachmentViewer(context, attachment),
        child: Container(
          key: const ValueKey('attachment-embed-file'),
          width: double.infinity,
          padding: const EdgeInsets.all(14),
          color: palette.paper,
          child: Row(
            children: [
              Icon(
                Icons.insert_drive_file_outlined,
                size: 20,
                color: palette.inkMuted,
              ),
              const SizedBox(width: 8),
              Expanded(
                child: Text(
                  context.tr(
                    'Pré-visualização indisponível para este formato.',
                  ),
                  style: context.texts.bodySmall?.copyWith(
                    color: palette.inkMuted,
                  ),
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

class _AttachmentStatusCard extends StatelessWidget {
  const _AttachmentStatusCard({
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
            Icon(icon ?? Icons.attach_file, size: 16, color: palette.inkMuted),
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
