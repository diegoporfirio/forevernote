import 'package:flutter/material.dart';

import '../../core/app_theme.dart';
import '../../core/formatting.dart';
import '../../data/app_database.dart';
import '../../l10n/app_strings.dart';

class AttachmentsBar extends StatelessWidget {
  const AttachmentsBar({
    super.key,
    required this.attachments,
    required this.onInsert,
    required this.onOpen,
    required this.onSave,
    required this.onDelete,
  });

  final List<AttachmentMetadata> attachments;
  final ValueChanged<AttachmentMetadata> onInsert;
  final ValueChanged<AttachmentMetadata> onOpen;
  final ValueChanged<AttachmentMetadata> onSave;
  final ValueChanged<AttachmentMetadata> onDelete;

  IconData _iconFor(String mime) {
    if (mime.startsWith('image/')) {
      return Icons.image_outlined;
    }
    if (mime == 'application/pdf') {
      return Icons.picture_as_pdf_outlined;
    }
    if (mime.startsWith('text/')) {
      return Icons.description_outlined;
    }
    return Icons.attach_file;
  }

  @override
  Widget build(BuildContext context) {
    final palette = context.palette;
    return LayoutBuilder(
      builder: (context, constraints) {
        final compact = constraints.maxWidth < 600;
        return Container(
          key: const ValueKey('note-attachments-bar'),
          width: double.infinity,
          padding: const EdgeInsets.fromLTRB(16, 6, 16, 6),
          decoration: BoxDecoration(
            color: palette.surfaceMuted.withValues(alpha: 0.5),
            border: Border(top: BorderSide(color: palette.divider)),
          ),
          child: SingleChildScrollView(
            key: const ValueKey('note-attachments-scroll'),
            scrollDirection: Axis.horizontal,
            child: Row(
              children: [
                for (final attachment in attachments) ...[
                  if (attachment != attachments.first) const SizedBox(width: 8),
                  Material(
                    key: ValueKey('attachment-chip-${attachment.id}'),
                    color: palette.surface,
                    shape: StadiumBorder(
                      side: BorderSide(color: palette.divider),
                    ),
                    clipBehavior: Clip.antiAlias,
                    child: InkWell(
                      onTap: () => onOpen(attachment),
                      child: Padding(
                        padding: const EdgeInsets.fromLTRB(9, 4, 2, 4),
                        child: Row(
                          mainAxisSize: MainAxisSize.min,
                          children: [
                            Icon(
                              _iconFor(attachment.mimeType),
                              size: 13,
                              color: palette.inkMuted,
                            ),
                            const SizedBox(width: 6),
                            ConstrainedBox(
                              constraints: BoxConstraints(
                                maxWidth: compact ? 120 : 180,
                              ),
                              child: Text(
                                attachment.name,
                                overflow: TextOverflow.ellipsis,
                                style: context.texts.bodySmall?.copyWith(
                                  fontSize: 11,
                                ),
                              ),
                            ),
                            const SizedBox(width: 4),
                            Text(
                              formatBytes(attachment.size),
                              style: context.texts.bodySmall?.copyWith(
                                fontSize: 10,
                                color: palette.inkMuted,
                              ),
                            ),
                            const SizedBox(width: 2),
                            PopupMenuButton<String>(
                              tooltip: context.tr('Ações do anexo'),
                              padding: EdgeInsets.zero,
                              iconSize: 14,
                              style: IconButton.styleFrom(
                                minimumSize: const Size(30, 30),
                                padding: EdgeInsets.zero,
                                tapTargetSize: MaterialTapTargetSize.shrinkWrap,
                                visualDensity: VisualDensity.compact,
                              ),
                              icon: Icon(
                                Icons.more_horiz,
                                color: palette.inkMuted,
                              ),
                              onSelected: (value) {
                                if (value == 'open') {
                                  onOpen(attachment);
                                } else if (value == 'insert') {
                                  onInsert(attachment);
                                } else if (value == 'save') {
                                  onSave(attachment);
                                } else if (value == 'delete') {
                                  onDelete(attachment);
                                }
                              },
                              itemBuilder: (context) => [
                                PopupMenuItem(
                                  value: 'open',
                                  child: Text(context.tr('Abrir')),
                                ),
                                PopupMenuItem(
                                  value: 'insert',
                                  child: Text(
                                    context.tr('Inserir no corpo da nota'),
                                  ),
                                ),
                                PopupMenuItem(
                                  value: 'save',
                                  child: Text(context.tr('Salvar como…')),
                                ),
                                PopupMenuItem(
                                  value: 'delete',
                                  child: Text(context.tr('Remover')),
                                ),
                              ],
                            ),
                          ],
                        ),
                      ),
                    ),
                  ),
                ],
              ],
            ),
          ),
        );
      },
    );
  }
}
