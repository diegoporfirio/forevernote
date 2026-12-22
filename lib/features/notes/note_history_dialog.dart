import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../core/app_theme.dart';
import '../../core/formatting.dart';
import '../../core/text_diff.dart';
import '../../l10n/app_strings.dart';
import '../../data/app_database.dart';
import '../../providers.dart';
import '../../widgets/dialogs.dart';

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
    final versions =
        ref.watch(noteVersionSummariesProvider(noteId)).value ?? const [];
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
                    final label = version.label?.trim() ?? '';
                    final title = label.isEmpty
                        ? (version.title.trim().isEmpty
                              ? context.tr('Sem título')
                              : version.title)
                        : context.tr(
                            'Checkpoint: {label}',
                            args: {'label': label},
                          );
                    return ListTile(
                      contentPadding: EdgeInsets.zero,
                      leading: version.isCheckpoint
                          ? Icon(
                              Icons.bookmark_outline,
                              size: 18,
                              color: Theme.of(context).colorScheme.primary,
                            )
                          : null,
                      title: Text(
                        title,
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
                      trailing: Row(
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          if (version.isCheckpoint)
                            IconButton(
                              tooltip: context.tr('Excluir checkpoint'),
                              onPressed: () =>
                                  _deleteCheckpoint(context, ref, version),
                              icon: const Icon(Icons.close, size: 16),
                            ),
                          TextButton(
                            onPressed: () => _restore(context, ref, version),
                            child: Text(context.tr('Restaurar')),
                          ),
                        ],
                      ),
                    );
                  },
                ),
              ),
      ),
      actions: [
        TextButton(
          onPressed: () => _saveCheckpoint(context, ref),
          child: Text(context.tr('Salvar checkpoint')),
        ),
        TextButton(
          onPressed: () => Navigator.of(context).pop(false),
          child: Text(context.tr('Fechar')),
        ),
      ],
    );
  }

  Future<void> _saveCheckpoint(BuildContext context, WidgetRef ref) async {
    final label = await showTextPromptDialog(
      context,
      title: context.tr('Salvar checkpoint'),
      label: context.tr('Nome do checkpoint'),
      confirmLabel: context.tr('Salvar'),
      maxLength: 80,
    );
    if (label == null || label.trim().isEmpty) {
      return;
    }
    await ref
        .read(databaseProvider)
        .createNoteCheckpoint(noteId: noteId, label: label.trim());
    if (context.mounted) {
      showAppSnack(context, context.tr('Checkpoint salvo.'));
    }
  }

  Future<void> _deleteCheckpoint(
    BuildContext context,
    WidgetRef ref,
    NoteVersionSummary version,
  ) async {
    try {
      await ref.read(databaseProvider).deleteNoteVersions([version.id]);
    } catch (error) {
      if (context.mounted) {
        showAppSnack(
          context,
          AppStrings.tr(
            'Não foi possível concluir a ação: {error}',
            args: {'error': error},
          ),
          error: true,
        );
      }
      return;
    }
    if (context.mounted) {
      showAppSnack(context, context.tr('Checkpoint excluído.'));
    }
  }

  Future<void> _restore(
    BuildContext context,
    WidgetRef ref,
    NoteVersionSummary version,
  ) async {
    final database = ref.read(databaseProvider);
    final current = await database.getNote(version.noteId);
    if (!context.mounted) {
      return;
    }
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (context) => _VersionDiffDialog(
        currentTitle: current?.title ?? '',
        currentPlainText: current?.plainText ?? '',
        version: version,
      ),
    );
    if (confirmed != true) {
      return;
    }
    // Load the full snapshot only after the user confirms the restore.
    try {
      final stored = await database.getNoteVersion(version.id);
      if (stored == null) {
        if (context.mounted) {
          showAppSnack(
            context,
            context.tr('Esta versão não está mais disponível.'),
            error: true,
          );
        }
        return;
      }
      await database.restoreNoteVersion(stored);
    } catch (error) {
      if (context.mounted) {
        showAppSnack(
          context,
          AppStrings.tr(
            'Não foi possível concluir a ação: {error}',
            args: {'error': error},
          ),
          error: true,
        );
      }
      return;
    }
    if (context.mounted) {
      Navigator.of(context).pop(true);
    }
  }
}

class _VersionDiffDialog extends StatelessWidget {
  const _VersionDiffDialog({
    required this.currentTitle,
    required this.currentPlainText,
    required this.version,
  });

  final String currentTitle;
  final String currentPlainText;
  final NoteVersionSummary version;

  @override
  Widget build(BuildContext context) {
    final palette = context.palette;
    final diff = diffLines(currentPlainText, version.plainText);
    final hasChanges =
        currentTitle != version.title ||
        diff.any((line) => line.kind != DiffLineKind.unchanged);
    return AlertDialog(
      title: Text(context.tr('Restaurar esta versão?')),
      content: SizedBox(
        width: 600,
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Text(
              context.tr(
                'A versão atual será guardada no histórico antes de ser substituída.',
              ),
              style: context.texts.bodySmall?.copyWith(
                color: palette.inkMuted,
                height: 1.4,
              ),
            ),
            if (currentTitle != version.title) ...[
              const SizedBox(height: 10),
              Text(
                context.tr('Título'),
                style: context.texts.labelSmall?.copyWith(
                  color: palette.inkMuted,
                ),
              ),
              _DiffRow(
                kind: DiffLineKind.removed,
                text: currentTitle.trim().isEmpty
                    ? context.tr('Sem título')
                    : currentTitle,
              ),
              _DiffRow(
                kind: DiffLineKind.added,
                text: version.title.trim().isEmpty
                    ? context.tr('Sem título')
                    : version.title,
              ),
            ],
            const SizedBox(height: 10),
            Row(
              children: [
                Text(
                  context.tr('Versão atual'),
                  style: context.texts.labelSmall?.copyWith(
                    color: palette.inkMuted,
                  ),
                ),
                const SizedBox(width: 12),
                Text(
                  context.tr('Versão selecionada'),
                  style: context.texts.labelSmall?.copyWith(
                    color: palette.inkMuted,
                  ),
                ),
              ],
            ),
            const SizedBox(height: 4),
            Flexible(
              child: Container(
                constraints: const BoxConstraints(maxHeight: 320),
                decoration: BoxDecoration(
                  color: palette.surfaceMuted,
                  borderRadius: BorderRadius.circular(10),
                  border: Border.all(color: palette.divider),
                ),
                child: !hasChanges
                    ? Padding(
                        padding: const EdgeInsets.all(14),
                        child: Text(
                          context.tr('Sem diferenças no conteúdo.'),
                          style: context.texts.bodySmall?.copyWith(
                            color: palette.inkMuted,
                          ),
                        ),
                      )
                    : ListView.builder(
                        shrinkWrap: true,
                        padding: const EdgeInsets.all(8),
                        itemCount: diff.length,
                        itemBuilder: (context, index) {
                          final line = diff[index];
                          if (line.kind == DiffLineKind.unchanged) {
                            return Padding(
                              padding: const EdgeInsets.symmetric(
                                horizontal: 6,
                                vertical: 2,
                              ),
                              child: Text(
                                line.text.isEmpty ? ' ' : line.text,
                                style: context.texts.bodySmall?.copyWith(
                                  color: palette.inkMuted,
                                  fontFamily: 'monospace',
                                ),
                              ),
                            );
                          }
                          return _DiffRow(kind: line.kind, text: line.text);
                        },
                      ),
              ),
            ),
          ],
        ),
      ),
      actions: [
        TextButton(
          onPressed: () => Navigator.of(context).pop(false),
          child: Text(context.tr('Cancelar')),
        ),
        FilledButton(
          onPressed: () => Navigator.of(context).pop(true),
          child: Text(context.tr('Restaurar')),
        ),
      ],
    );
  }
}

class _DiffRow extends StatelessWidget {
  const _DiffRow({required this.kind, required this.text});

  final DiffLineKind kind;
  final String text;

  @override
  Widget build(BuildContext context) {
    final palette = context.palette;
    final scheme = Theme.of(context).colorScheme;
    final removed = kind == DiffLineKind.removed;
    return Container(
      margin: const EdgeInsets.symmetric(vertical: 1),
      padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 3),
      decoration: BoxDecoration(
        color: removed
            ? scheme.errorContainer.withValues(alpha: 0.45)
            : palette.highlight,
        borderRadius: BorderRadius.circular(4),
      ),
      child: Text(
        '${removed ? '- ' : '+ '}$text',
        style: context.texts.bodySmall?.copyWith(
          color: removed ? scheme.onErrorContainer : palette.ink,
          fontFamily: 'monospace',
        ),
      ),
    );
  }
}
