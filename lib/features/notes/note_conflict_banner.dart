import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';

import '../../core/app_theme.dart';
import '../../core/delta_utils.dart';
import '../../data/app_database.dart';
import '../../l10n/app_strings.dart';
import '../../providers.dart';
import '../../widgets/dialogs.dart';

class NoteConflictBanner extends ConsumerWidget {
  const NoteConflictBanner({
    super.key,
    required this.noteId,
    required this.onReload,
    this.onBeforeAction,
  });

  final int noteId;
  final Future<void> Function() onReload;
  final Future<bool> Function()? onBeforeAction;

  Future<bool> _ensureSaved(BuildContext context) async {
    final before = onBeforeAction;
    if (before == null) {
      return true;
    }
    final ok = await before();
    if (!ok && context.mounted) {
      showAppSnack(
        context,
        context.tr(
          'Não foi possível salvar. Resolva o erro antes de continuar.',
        ),
        error: true,
      );
    }
    return ok;
  }

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final conflicts =
        ref.watch(noteConflictsProvider(noteId)).value ?? const [];
    if (conflicts.isEmpty) {
      return const SizedBox.shrink();
    }
    final palette = context.palette;
    final header = Row(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Icon(Icons.warning_amber_rounded, size: 18, color: palette.accent),
        const SizedBox(width: 8),
        Expanded(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(
                context.tr('Conflito de sincronização'),
                style: context.texts.labelLarge?.copyWith(
                  color: palette.accent,
                  fontWeight: FontWeight.w700,
                ),
              ),
              Text(
                context.tr(
                  'Duas versões desta nota foram preservadas. Compare e escolha qual manter.',
                ),
                style: context.texts.bodySmall?.copyWith(
                  color: palette.inkMuted,
                  fontSize: 11.5,
                ),
              ),
            ],
          ),
        ),
      ],
    );
    final actions = Wrap(
      alignment: WrapAlignment.end,
      crossAxisAlignment: WrapCrossAlignment.center,
      spacing: 4,
      children: [
        TextButton(
          onPressed: () => _open(context, ref, conflicts.first),
          child: Text(context.tr('Comparar versões')),
        ),
        TextButton(
          onPressed: () async {
            try {
              for (final conflict in conflicts) {
                if (!context.mounted) {
                  return;
                }
                if (!await _ensureSaved(context)) {
                  return;
                }
                await ref
                    .read(databaseProvider)
                    .resolveNoteConflict(conflict.id);
              }
              await onReload();
              if (context.mounted) {
                showAppSnack(context, context.tr('Conflito resolvido.'));
              }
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
            }
          },
          child: Text(context.tr('Manter atual')),
        ),
      ],
    );
    return Container(
      width: double.infinity,
      padding: const EdgeInsets.fromLTRB(20, 8, 16, 8),
      color: palette.accent.withValues(alpha: 0.10),
      child: LayoutBuilder(
        builder: (context, constraints) {
          if (constraints.maxWidth < 560) {
            return Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                header,
                Align(alignment: Alignment.centerRight, child: actions),
              ],
            );
          }
          return Row(
            children: [
              Expanded(child: header),
              const SizedBox(width: 8),
              actions,
            ],
          );
        },
      ),
    );
  }

  Future<void> _open(
    BuildContext context,
    WidgetRef ref,
    NoteConflict conflict,
  ) async {
    final action = await showDialog<_ConflictAction>(
      context: context,
      builder: (context) => _ConflictDialog(conflict: conflict),
    );
    if (action == null || !context.mounted) {
      return;
    }
    if (action != _ConflictAction.openCopy && !await _ensureSaved(context)) {
      return;
    }
    if (!context.mounted) {
      return;
    }
    final database = ref.read(databaseProvider);
    try {
      switch (action) {
        case _ConflictAction.keepCurrent:
          await database.resolveNoteConflict(conflict.id);
          if (context.mounted) {
            showAppSnack(context, context.tr('Conflito resolvido.'));
          }
        case _ConflictAction.restoreLocal:
          await database.restoreNoteConflict(
            conflictId: conflict.id,
            local: true,
          );
          if (context.mounted) {
            showAppSnack(context, context.tr('Versão restaurada.'));
          }
        case _ConflictAction.restoreRemote:
          await database.restoreNoteConflict(
            conflictId: conflict.id,
            local: false,
          );
          if (context.mounted) {
            showAppSnack(context, context.tr('Versão restaurada.'));
          }
        case _ConflictAction.openCopy:
          final copyId = conflict.otherNoteId;
          if (copyId != null && context.mounted) {
            unawaited(context.push('/note/$copyId'));
          }
          return;
      }
      await onReload();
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
    }
  }
}

enum _ConflictAction { keepCurrent, restoreLocal, restoreRemote, openCopy }

class _ConflictDialog extends StatelessWidget {
  const _ConflictDialog({required this.conflict});

  final NoteConflict conflict;

  @override
  Widget build(BuildContext context) {
    final palette = context.palette;
    return Dialog(
      insetPadding: const EdgeInsets.all(20),
      clipBehavior: Clip.antiAlias,
      child: ConstrainedBox(
        constraints: const BoxConstraints(maxWidth: 980, maxHeight: 760),
        child: Column(
          children: [
            Container(
              padding: const EdgeInsets.fromLTRB(20, 14, 10, 14),
              color: palette.surface,
              child: Row(
                children: [
                  Icon(
                    Icons.warning_amber_rounded,
                    color: palette.accent,
                    size: 20,
                  ),
                  const SizedBox(width: 10),
                  Expanded(
                    child: Text(
                      context.tr('Conflito de sincronização'),
                      style: context.texts.titleMedium?.copyWith(
                        fontWeight: FontWeight.w700,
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
              child: Padding(
                padding: const EdgeInsets.all(16),
                child: LayoutBuilder(
                  builder: (context, constraints) {
                    final panels = [
                      _VersionPanel(
                        label: context.tr('Versão local'),
                        subtitle: context.tr('Neste aparelho'),
                        title: conflict.localTitle,
                        content: conflict.localContent,
                        color: palette.accent,
                      ),
                      _VersionPanel(
                        label: context.tr('Versão da nuvem'),
                        subtitle: context.tr('Recebida da nuvem'),
                        title: conflict.remoteTitle,
                        content: conflict.remoteContent,
                        color: Theme.of(context).colorScheme.primary,
                      ),
                    ];
                    if (constraints.maxWidth < 760) {
                      return ListView.separated(
                        itemCount: panels.length,
                        separatorBuilder: (_, _) => const SizedBox(height: 12),
                        itemBuilder: (_, index) =>
                            SizedBox(height: 300, child: panels[index]),
                      );
                    }
                    return Row(
                      crossAxisAlignment: CrossAxisAlignment.stretch,
                      children: [
                        Expanded(child: panels[0]),
                        const SizedBox(width: 14),
                        Expanded(child: panels[1]),
                      ],
                    );
                  },
                ),
              ),
            ),
            Container(
              padding: const EdgeInsets.fromLTRB(16, 10, 16, 12),
              color: palette.surface,
              child: Wrap(
                alignment: WrapAlignment.end,
                spacing: 8,
                runSpacing: 8,
                children: [
                  TextButton(
                    onPressed: () => Navigator.of(context).pop(),
                    child: Text(context.tr('Fechar')),
                  ),
                  if (conflict.otherNoteId != null)
                    OutlinedButton(
                      onPressed: () =>
                          Navigator.of(context).pop(_ConflictAction.openCopy),
                      child: Text(context.tr('Abrir cópia')),
                    ),
                  OutlinedButton(
                    onPressed: () =>
                        Navigator.of(context).pop(_ConflictAction.restoreLocal),
                    child: Text(context.tr('Restaurar local')),
                  ),
                  OutlinedButton(
                    onPressed: () =>
                        Navigator.of(context)
                            .pop(_ConflictAction.restoreRemote),
                    child: Text(context.tr('Restaurar nuvem')),
                  ),
                  FilledButton(
                    onPressed: () =>
                        Navigator.of(context).pop(_ConflictAction.keepCurrent),
                    child: Text(context.tr('Manter atual')),
                  ),
                ],
              ),
            ),
          ],
        ),
      ),
    );
  }
}

class _VersionPanel extends StatelessWidget {
  const _VersionPanel({
    required this.label,
    required this.subtitle,
    required this.title,
    required this.content,
    required this.color,
  });

  final String label;
  final String subtitle;
  final String title;
  final String content;
  final Color color;

  @override
  Widget build(BuildContext context) {
    final palette = context.palette;
    final text = plainTextFromDeltaJson(content).trim();
    return Container(
      decoration: BoxDecoration(
        color: color.withValues(alpha: 0.08),
        borderRadius: BorderRadius.circular(12),
        border: Border.all(color: color.withValues(alpha: 0.35)),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Container(
            padding: const EdgeInsets.fromLTRB(12, 10, 12, 10),
            decoration: BoxDecoration(
              color: color.withValues(alpha: 0.12),
              borderRadius: const BorderRadius.vertical(
                top: Radius.circular(12),
              ),
            ),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  label,
                  style: context.texts.labelLarge?.copyWith(
                    color: color,
                    fontWeight: FontWeight.w700,
                  ),
                ),
                Text(
                  subtitle,
                  style: context.texts.bodySmall?.copyWith(
                    fontSize: 10.5,
                    color: palette.inkMuted,
                  ),
                ),
              ],
            ),
          ),
          Padding(
            padding: const EdgeInsets.fromLTRB(12, 10, 12, 0),
            child: Text(
              title.trim().isEmpty ? AppStrings.tr('Sem título') : title,
              maxLines: 2,
              overflow: TextOverflow.ellipsis,
              style: context.texts.titleSmall?.copyWith(
                fontWeight: FontWeight.w600,
              ),
            ),
          ),
          Expanded(
            child: SingleChildScrollView(
              padding: const EdgeInsets.all(12),
              child: SelectableText(
                text.isEmpty ? AppStrings.tr('(nota vazia)') : text,
                style: context.texts.bodySmall?.copyWith(
                  height: 1.5,
                  fontSize: 12.5,
                ),
              ),
            ),
          ),
        ],
      ),
    );
  }
}
