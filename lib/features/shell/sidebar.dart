import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';

import '../../core/app_theme.dart';
import '../../core/formatting.dart';
import '../../data/app_database.dart';
import '../../providers.dart';
import '../../widgets/app_logo.dart';
import '../../l10n/app_strings.dart';
import '../../widgets/dialogs.dart';
import '../backup/selective_export_dialog.dart';
import '../backup/sync_status_widgets.dart';
import '../notes/notes_actions.dart';
import '../notes/quick_switcher_dialog.dart';
import '../notes/quick_capture_dialog.dart';

class Sidebar extends ConsumerWidget {
  const Sidebar({super.key, this.onNavigated});

  final VoidCallback? onNavigated;

  void _afterNavigate(BuildContext context) {
    onNavigated?.call();
  }

  Future<void> _createNotebook(BuildContext context, WidgetRef ref) async {
    final name = await showTextPromptDialog(
      context,
      title: context.tr('Novo caderno'),
      label: context.tr('Nome do caderno'),
      hint: context.tr('Ex.: Projetos, Pessoal, Ideias'),
    );
    if (name == null || !context.mounted) {
      return;
    }
    final int id;
    try {
      id = await ref.read(databaseProvider).createNotebook(name);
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
    ref.read(notesFilterProvider.notifier).selectNotebook(id);
    ref.read(homeVisibleProvider.notifier).hideHome();
    if (!context.mounted) {
      return;
    }
    _afterNavigate(context);
  }

  Future<void> _renameNotebook(
    BuildContext context,
    WidgetRef ref,
    Notebook notebook,
  ) async {
    final name = await showTextPromptDialog(
      context,
      title: context.tr('Renomear caderno'),
      label: context.tr('Nome'),
      initialValue: notebook.name,
      confirmLabel: context.tr('Renomear'),
    );
    if (name == null || !context.mounted) {
      return;
    }
    try {
      await ref.read(databaseProvider).renameNotebook(notebook.id, name);
    } catch (_) {
      if (context.mounted) {
        showAppSnack(
          context,
          context.tr('Não foi possível renomear o caderno.'),
          error: true,
        );
      }
    }
  }

  Future<void> _deleteNotebook(
    BuildContext context,
    WidgetRef ref,
    Notebook notebook,
  ) async {
    final confirmed = await showConfirmDialog(
      context,
      title: context.tr('Excluir caderno?'),
      message: context.tr(
        'As notas de "{name}" não serão apagadas; elas ficarão sem caderno.',
        args: {'name': notebook.name},
      ),
      confirmLabel: context.tr('Excluir caderno'),
      destructive: true,
    );
    if (!confirmed || !context.mounted) {
      return;
    }
    try {
      await ref.read(databaseProvider).deleteNotebook(notebook.id);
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
    if (ref.read(notesFilterProvider).notebookId == notebook.id) {
      ref.read(notesFilterProvider.notifier).showAll();
    }
  }

  Future<void> _createTag(BuildContext context, WidgetRef ref) async {
    final name = await showTextPromptDialog(
      context,
      title: context.tr('Nova tag'),
      label: context.tr('Nome da tag'),
      hint: context.tr('Ex.: trabalho, viagem, receitas'),
    );
    if (name == null || !context.mounted) {
      return;
    }
    final Tag tag;
    try {
      tag = await ref.read(databaseProvider).ensureTag(name);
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
    ref.read(notesFilterProvider.notifier).selectTag(tag.id);
    ref.read(homeVisibleProvider.notifier).hideHome();
    if (!context.mounted) {
      return;
    }
    _afterNavigate(context);
  }

  Future<void> _deleteTag(BuildContext context, WidgetRef ref, Tag tag) async {
    final confirmed = await showConfirmDialog(
      context,
      title: context.tr('Excluir tag?'),
      message: context.tr(
        'A tag "{name}" será removida das notas.',
        args: {'name': tag.name},
      ),
      confirmLabel: context.tr('Excluir'),
      destructive: true,
    );
    if (!confirmed || !context.mounted) {
      return;
    }
    try {
      await ref.read(databaseProvider).deleteTag(tag.id);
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
    if (ref.read(notesFilterProvider).tagId == tag.id) {
      ref.read(notesFilterProvider.notifier).showAll();
    }
  }

  Future<void> _newNote(BuildContext context, WidgetRef ref) async {
    await createNewNote(ref, context);
    if (!context.mounted) {
      return;
    }
    _afterNavigate(context);
  }

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final palette = context.palette;
    final filter = ref.watch(notesFilterProvider);
    final notebooksAsync = ref.watch(notebooksProvider);
    final notebooks = notebooksAsync.value ?? const [];
    final tags = ref.watch(tagsProvider).value ?? const [];
    final backup = ref.watch(backupControllerProvider);
    final homeVisible = ref.watch(homeVisibleProvider);

    return Container(
      color: palette.sidebar,
      child: SafeArea(
        right: false,
        child: Column(
          children: [
            Padding(
              padding: const EdgeInsets.fromLTRB(20, 22, 16, 14),
              child: Row(
                children: [
                  Tooltip(
                    message: context.tr('Início'),
                    child: InkWell(
                      borderRadius: BorderRadius.circular(10),
                      onTap: () {
                        ref.read(homeVisibleProvider.notifier).showHome();
                        _afterNavigate(context);
                      },
                      child: const AppLogo(markSize: 34, fontSize: 20),
                    ),
                  ),
                  const Spacer(),
                  IconButton(
                    tooltip: context.tr('Ir para a nota'),
                    onPressed: () => showQuickSwitcherDialog(context, ref),
                    icon: const Icon(Icons.search, size: 19),
                  ),
                  if (onNavigated != null)
                    IconButton(
                      tooltip: context.tr('Fechar menu'),
                      onPressed: onNavigated,
                      icon: const Icon(Icons.close, size: 18),
                    ),
                ],
              ),
            ),
            Padding(
              padding: const EdgeInsets.symmetric(horizontal: 16),
              child: SizedBox(
                width: double.infinity,
                child: FilledButton.icon(
                  onPressed: () => _newNote(context, ref),
                  icon: const Icon(Icons.add, size: 19),
                  label: Text(context.tr('Nova nota')),
                ),
              ),
            ),
            const SizedBox(height: 18),
            Expanded(
              child: ListView(
                padding: const EdgeInsets.symmetric(horizontal: 10),
                children: [
                  _NavItem(
                    icon: Icons.home_outlined,
                    label: context.tr('Início'),
                    selected: homeVisible,
                    onTap: () {
                      ref.read(homeVisibleProvider.notifier).showHome();
                      _afterNavigate(context);
                    },
                  ),
                  _NavItem(
                    icon: Icons.notes_outlined,
                    label: context.tr('Todas as notas'),
                    selected:
                        !homeVisible &&
                        filter.view == NotesView.all &&
                        filter.notebookId == null &&
                        filter.tagId == null,
                    onTap: () {
                      ref.read(notesFilterProvider.notifier).showAll();
                      ref.read(homeVisibleProvider.notifier).hideHome();
                      _afterNavigate(context);
                    },
                  ),
                  _NavItem(
                    icon: Icons.push_pin_outlined,
                    label: context.tr('Fixadas'),
                    selected: !homeVisible && filter.view == NotesView.pinned,
                    onTap: () {
                      ref.read(notesFilterProvider.notifier).showPinned();
                      ref.read(homeVisibleProvider.notifier).hideHome();
                      _afterNavigate(context);
                    },
                  ),
                  _NavItem(
                    icon: Icons.delete_outline,
                    label: context.tr('Lixeira'),
                    selected: !homeVisible && filter.view == NotesView.trash,
                    onTap: () {
                      ref.read(notesFilterProvider.notifier).showTrash();
                      ref.read(homeVisibleProvider.notifier).hideHome();
                      _afterNavigate(context);
                    },
                  ),
                  _NavItem(
                    icon: Icons.bolt_outlined,
                    label: context.tr('Captura rápida'),
                    selected: false,
                    onTap: () => showQuickCaptureDialog(context, ref),
                  ),
                  _NavItem(
                    icon: Icons.notifications_outlined,
                    label: context.tr('Lembretes'),
                    selected: false,
                    onTap: () {
                      _afterNavigate(context);
                      context.push('/reminders');
                    },
                  ),
                  _NavItem(
                    icon: Icons.file_download_outlined,
                    label: context.tr('Exportar notas'),
                    selected: false,
                    onTap: () {
                      showSelectiveExportDialog(
                        context,
                        ref,
                        initialNotebookId: filter.notebookId,
                      );
                    },
                  ),
                  const SizedBox(height: 18),
                  _SectionHeader(
                    label: context.tr('Cadernos'),
                    onAdd: () => _createNotebook(context, ref),
                  ),
                  for (final notebook in notebooks)
                    _NotebookItem(
                      notebook: notebook,
                      selected:
                          !homeVisible && filter.notebookId == notebook.id,
                      onTap: () {
                        ref
                            .read(notesFilterProvider.notifier)
                            .selectNotebook(notebook.id);
                        ref.read(homeVisibleProvider.notifier).hideHome();
                        _afterNavigate(context);
                      },
                      onRename: () => _renameNotebook(context, ref, notebook),
                      onDelete: () => _deleteNotebook(context, ref, notebook),
                    ),
                  if (notebooks.isEmpty && notebooksAsync.hasError)
                    Padding(
                      padding: const EdgeInsets.fromLTRB(12, 4, 12, 8),
                      child: Row(
                        children: [
                          Expanded(
                            child: Text(
                              context.tr(
                                'Não foi possível carregar os cadernos.',
                              ),
                              style: context.texts.bodySmall?.copyWith(
                                color: palette.inkMuted,
                              ),
                            ),
                          ),
                          IconButton(
                            tooltip: context.tr('Tentar novamente'),
                            icon: const Icon(Icons.refresh, size: 16),
                            onPressed: () => ref.invalidate(notebooksProvider),
                          ),
                        ],
                      ),
                    )
                  else if (notebooks.isEmpty)
                    Padding(
                      padding: const EdgeInsets.fromLTRB(12, 4, 12, 8),
                      child: Text(
                        context.tr('Nenhum caderno ainda.'),
                        style: context.texts.bodySmall?.copyWith(
                          color: palette.inkMuted,
                        ),
                      ),
                    ),
                  const SizedBox(height: 18),
                  _SectionHeader(
                    label: context.tr('Tags'),
                    onAdd: () => _createTag(context, ref),
                  ),
                  if (tags.isEmpty)
                    Padding(
                      padding: const EdgeInsets.fromLTRB(12, 4, 12, 8),
                      child: Text(
                        context.tr('Use tags para cruzar cadernos.'),
                        style: context.texts.bodySmall?.copyWith(
                          color: palette.inkMuted,
                        ),
                      ),
                    )
                  else
                    Padding(
                      padding: const EdgeInsets.fromLTRB(8, 2, 8, 8),
                      child: Wrap(
                        spacing: 6,
                        runSpacing: 6,
                        children: [
                          for (final tag in tags)
                            _TagChip(
                              tag: tag,
                              selected: !homeVisible && filter.tagId == tag.id,
                              onTap: () {
                                ref
                                    .read(notesFilterProvider.notifier)
                                    .selectTag(tag.id);
                                ref
                                    .read(homeVisibleProvider.notifier)
                                    .hideHome();
                                _afterNavigate(context);
                              },
                              onDelete: () => _deleteTag(context, ref, tag),
                            ),
                        ],
                      ),
                    ),
                ],
              ),
            ),
            const Divider(height: 1),
            Padding(
              padding: const EdgeInsets.fromLTRB(14, 12, 14, 14),
              child: Column(
                children: [
                  InkWell(
                    borderRadius: BorderRadius.circular(14),
                    onTap: () {
                      _afterNavigate(context);
                      context.push('/backup');
                    },
                    child: Container(
                      padding: const EdgeInsets.all(12),
                      decoration: BoxDecoration(
                        color: palette.surface,
                        borderRadius: BorderRadius.circular(14),
                        border: Border.all(color: palette.divider),
                      ),
                      child: Row(
                        children: [
                          Icon(
                            backup.connected
                                ? Icons.cloud_done_outlined
                                : Icons.cloud_off_outlined,
                            size: 19,
                            color: backup.connected
                                ? Theme.of(context).colorScheme.primary
                                : palette.inkMuted,
                          ),
                          const SizedBox(width: 10),
                          Expanded(
                            child: Column(
                              crossAxisAlignment: CrossAxisAlignment.start,
                              children: [
                                Text(
                                  backup.connected
                                      ? context.tr('Backup no Drive')
                                      : context.tr('Backup criptografado'),
                                  style: context.texts.labelLarge?.copyWith(
                                    fontSize: 12,
                                  ),
                                ),
                                const SizedBox(height: 5),
                                const SyncStatusChip(compact: true),
                                const SizedBox(height: 3),
                                Text(
                                  backup.lastBackupAt != null
                                      ? context.tr(
                                          'Último: {time}',
                                          args: {
                                            'time': formatNoteTimestamp(
                                              backup.lastBackupAt!,
                                            ),
                                          },
                                        )
                                      : context.tr('Ainda não configurado'),
                                  style: context.texts.bodySmall?.copyWith(
                                    fontSize: 11,
                                    color: palette.inkMuted,
                                  ),
                                ),
                              ],
                            ),
                          ),
                          if (backup.busy)
                            const SizedBox(
                              width: 14,
                              height: 14,
                              child: CircularProgressIndicator(
                                strokeWidth: 1.6,
                              ),
                            )
                          else
                            Icon(
                              Icons.chevron_right,
                              size: 18,
                              color: palette.inkMuted,
                            ),
                        ],
                      ),
                    ),
                  ),
                  const SizedBox(height: 8),
                  Row(
                    children: [
                      IconButton(
                        tooltip: context.tr('Configurações'),
                        onPressed: () {
                          _afterNavigate(context);
                          context.push('/settings');
                        },
                        icon: const Icon(Icons.settings_outlined, size: 19),
                      ),
                      const Spacer(),
                      TextButton.icon(
                        onPressed: () {
                          _afterNavigate(context);
                          ref.read(vaultControllerProvider.notifier).lock();
                        },
                        icon: const Icon(Icons.lock_outline, size: 16),
                        label: Text(context.tr('Trancar')),
                      ),
                    ],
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

class _NavItem extends StatelessWidget {
  const _NavItem({
    required this.icon,
    required this.label,
    required this.selected,
    required this.onTap,
  });

  final IconData icon;
  final String label;
  final bool selected;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final palette = context.palette;
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 1),
      child: Material(
        color: selected ? palette.highlight : Colors.transparent,
        borderRadius: BorderRadius.circular(10),
        child: InkWell(
          borderRadius: BorderRadius.circular(10),
          onTap: onTap,
          child: Padding(
            padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
            child: Row(
              children: [
                Icon(
                  icon,
                  size: 18,
                  color: selected
                      ? Theme.of(context).colorScheme.primary
                      : palette.inkMuted,
                ),
                const SizedBox(width: 10),
                Expanded(
                  child: Text(
                    label,
                    style: context.texts.bodyMedium?.copyWith(
                      fontWeight: selected ? FontWeight.w600 : FontWeight.w400,
                      color: selected
                          ? Theme.of(context).colorScheme.primary
                          : palette.ink,
                    ),
                  ),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}

class _SectionHeader extends StatelessWidget {
  const _SectionHeader({required this.label, required this.onAdd});

  final String label;
  final VoidCallback onAdd;

  @override
  Widget build(BuildContext context) {
    final palette = context.palette;
    return Padding(
      padding: const EdgeInsets.fromLTRB(12, 8, 4, 4),
      child: Row(
        children: [
          Expanded(
            child: Text(
              label.toUpperCase(),
              style: context.texts.labelSmall?.copyWith(
                fontSize: 10,
                letterSpacing: 1.1,
                color: palette.inkMuted,
              ),
            ),
          ),
          IconButton(
            tooltip: context.tr('Adicionar'),
            onPressed: onAdd,
            padding: EdgeInsets.zero,
            constraints: const BoxConstraints(minWidth: 44, minHeight: 44),
            icon: Icon(Icons.add, size: 15, color: palette.inkMuted),
          ),
        ],
      ),
    );
  }
}

class _NotebookItem extends StatelessWidget {
  const _NotebookItem({
    required this.notebook,
    required this.selected,
    required this.onTap,
    required this.onRename,
    required this.onDelete,
  });

  final Notebook notebook;
  final bool selected;
  final VoidCallback onTap;
  final VoidCallback onRename;
  final VoidCallback onDelete;

  Color _color(BuildContext context) {
    final raw = notebook.color;
    if (raw != null && raw.startsWith('#') && raw.length == 7) {
      final value = int.tryParse(raw.substring(1), radix: 16);
      if (value != null) {
        return Color(0xFF000000 | value);
      }
    }
    return Theme.of(context).colorScheme.primary;
  }

  @override
  Widget build(BuildContext context) {
    final palette = context.palette;
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 1),
      child: Material(
        color: selected ? palette.highlight : Colors.transparent,
        borderRadius: BorderRadius.circular(10),
        child: InkWell(
          borderRadius: BorderRadius.circular(10),
          onTap: onTap,
          child: Padding(
            padding: const EdgeInsets.fromLTRB(12, 8, 4, 8),
            child: Row(
              children: [
                Container(
                  width: 7,
                  height: 7,
                  decoration: BoxDecoration(
                    color: _color(context),
                    shape: BoxShape.circle,
                  ),
                ),
                const SizedBox(width: 9),
                Expanded(
                  child: Text(
                    notebook.name,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: context.texts.bodyMedium?.copyWith(
                      fontWeight: selected ? FontWeight.w600 : FontWeight.w400,
                    ),
                  ),
                ),
                PopupMenuButton<String>(
                  tooltip: context.tr('Opções do caderno'),
                  padding: EdgeInsets.zero,
                  iconSize: 16,
                  icon: Icon(Icons.more_horiz, color: palette.inkMuted),
                  onSelected: (value) {
                    if (value == 'rename') {
                      onRename();
                    } else if (value == 'delete') {
                      onDelete();
                    }
                  },
                  itemBuilder: (context) => [
                    PopupMenuItem(
                      value: 'rename',
                      child: Text(context.tr('Renomear')),
                    ),
                    PopupMenuItem(
                      value: 'delete',
                      child: Text(context.tr('Excluir')),
                    ),
                  ],
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}

class _TagChip extends StatelessWidget {
  const _TagChip({
    required this.tag,
    required this.selected,
    required this.onTap,
    required this.onDelete,
  });

  final Tag tag;
  final bool selected;
  final VoidCallback onTap;
  final VoidCallback onDelete;

  @override
  Widget build(BuildContext context) {
    final palette = context.palette;
    return InkWell(
      key: ValueKey('sidebar-tag-chip-${tag.id}'),
      borderRadius: BorderRadius.circular(99),
      onTap: onTap,
      onLongPress: onDelete,
      child: Container(
        padding: const EdgeInsets.fromLTRB(10, 3.5, 4, 3.5),
        decoration: BoxDecoration(
          color: selected ? palette.highlight : palette.surface,
          borderRadius: BorderRadius.circular(99),
          border: Border.all(
            color: selected
                ? Theme.of(context).colorScheme.primary.withValues(alpha: 0.4)
                : palette.divider,
          ),
        ),
        child: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            Text(
              '# ${tag.name}',
              style: context.texts.bodySmall?.copyWith(
                fontSize: 11.5,
                fontWeight: selected ? FontWeight.w600 : FontWeight.w400,
                color: selected
                    ? Theme.of(context).colorScheme.primary
                    : palette.ink,
              ),
            ),
            const SizedBox(width: 2),
            Tooltip(
              message: context.tr('Excluir tag'),
              child: SizedBox(
                width: 20,
                height: 20,
                child: InkWell(
                  onTap: onDelete,
                  customBorder: const CircleBorder(),
                  child: Center(
                    child: Icon(Icons.close, size: 12, color: palette.inkMuted),
                  ),
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }
}
