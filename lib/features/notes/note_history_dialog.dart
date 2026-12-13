import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../core/app_theme.dart';
import '../../core/formatting.dart';
import '../../l10n/app_strings.dart';
import '../../data/app_database.dart';
import '../../providers.dart';
import '../../widgets/dialogs.dart';
import 'notes_providers.dart';

Future<bool> showNoteHistoryDialog(
  BuildContext context,
  WidgetRef ref,
  int noteId,
) async {
  final restored = await showDialog<bool>(
    context: context,
    builder: (context) => _NoteHistoryDialog(noteId: noteId),
  );
  return restored ?? false;
}

class _NoteHistoryDialog extends ConsumerWidget {
  const _NoteHistoryDialog({required this.noteId});

  final int noteId;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final palette = context.palette;
    final versions = ref.watch(noteVersionsProvider(noteId)).value ?? const [];
    return AlertDialog(
      title: Text(context.tr('Histórico de versões')),
      content: SizedBox(
        width: 520,
        child: versions.isEmpty
            ? Text(
                context.tr(
                  'Ainda não há versões anteriores desta nota. Cada alteração guarda a versão anterior automaticamente.',
                ),
                style: context.texts.bodyMedium?.copyWith(
                  color: palette.inkMuted,
                  height: 1.5,
                ),
              )
            : ConstrainedBox(
                constraints: const BoxConstraints(maxHeight: 430),
                child: ListView.separated(
                  shrinkWrap: true,
                  itemCount: versions.length,
                  separatorBuilder: (context, index) =>
                      Divider(height: 1, color: palette.divider),
                  itemBuilder: (context, index) {
                    final version = versions[index];
                    return ListTile(
                      contentPadding: EdgeInsets.zero,
                      title: Text(
                        version.title.trim().isEmpty
                            ? context.tr('Sem título')
                            : version.title,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                      ),
                      subtitle: Text(
                        '${formatFullDate(version.createdAt)} • '
                        '${notePreview(version.plainText, maxLength: 70)}',
                        maxLines: 2,
                        overflow: TextOverflow.ellipsis,
                        style: context.texts.bodySmall?.copyWith(
                          color: palette.inkMuted,
                        ),
                      ),
                      trailing: TextButton(
                        onPressed: () => _restore(context, ref, version),
                        child: Text(context.tr('Restaurar')),
                      ),
                    );
                  },
                ),
              ),
      ),
      actions: [
        TextButton(
          onPressed: () => Navigator.of(context).pop(false),
          child: Text(context.tr('Fechar')),
        ),
      ],
    );
  }

  Future<void> _restore(
    BuildContext context,
    WidgetRef ref,
    NoteVersion version,
  ) async {
    final confirmed = await showConfirmDialog(
      context,
      title: context.tr('Restaurar esta versão?'),
      message: context.tr(
        'A versão atual será guardada no histórico antes de ser substituída.',
      ),
      confirmLabel: context.tr('Restaurar'),
    );
    if (!confirmed) {
      return;
    }
    await ref
        .read(databaseProvider)
        .updateNoteFields(
          version.noteId,
          title: version.title,
          content: version.content,
        );
    if (context.mounted) {
      Navigator.of(context).pop(true);
    }
  }
}
