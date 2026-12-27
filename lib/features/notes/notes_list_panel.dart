import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../core/app_theme.dart';
import '../../core/formatting.dart';
import '../../l10n/app_strings.dart';
import '../../data/app_database.dart';
import '../../providers.dart';
import '../../widgets/dialogs.dart';
import '../../widgets/empty_state.dart';
import '../../services/search/search_text.dart';
import 'attachment_viewer.dart';
import 'notes_actions.dart';
import 'web_clip_dialog.dart';
import 'template_picker_dialog.dart';
import 'tag_picker_dialog.dart';
import '../backup/selective_export_dialog.dart';
import '../habits/habit_notebook_header.dart';
import 'notes_filter_dialog.dart';

class NotesListPanel extends ConsumerStatefulWidget {
  const NotesListPanel({
    super.key,
    required this.onOpenNote,
    this.showSidebarButton = false,
    this.onOpenSidebar,
    this.embedded = false,
  });

  final ValueChanged<Note> onOpenNote;
  final bool showSidebarButton;
  final VoidCallback? onOpenSidebar;
  final bool embedded;

  @override
  ConsumerState<NotesListPanel> createState() => _NotesListPanelState();
}

class _NotesListPanelState extends ConsumerState<NotesListPanel> {
  final _searchController = TextEditingController();
  final Set<int> _selectedIds = {};
  bool _selecting = false;
  Timer? _searchDebounce;

  void _startSelection(int noteId) {
    setState(() {
      _selecting = true;
      _selectedIds.add(noteId);
    });
  }

  void _toggleSelection(int noteId) {
    setState(() {
      if (_selectedIds.contains(noteId)) {
        _selectedIds.remove(noteId);
      } else {
        _selectedIds.add(noteId);
      }
      if (_selectedIds.isEmpty) {
        _selecting = false;
      }
    });
  }

  void _exitSelection() {
    setState(() {
      _selecting = false;
      _selectedIds.clear();
    });
  }

  Future<int?> _pickNotebook() async {
    final notebooks = await ref.read(databaseProvider).allNotebooks();
    if (!mounted) {
      return null;
    }
    return showDialog<int>(
      context: context,
      builder: (context) {
        var value = -1;
        return StatefulBuilder(
          builder: (context, setDialogState) {
            return AlertDialog(
              title: Text(context.tr('Mover para caderno')),
              content: SizedBox(
                width: 360,
                // Cap + scroll (see notes_actions): AlertDialog content
                // does not scroll, so many notebooks overflowed small
                // screens.
                child: ConstrainedBox(
                  constraints: const BoxConstraints(maxHeight: 320),
                  child: SingleChildScrollView(
                    child: RadioGroup<int>(
                      groupValue: value,
                      onChanged: (next) =>
                          setDialogState(() => value = next ?? -1),
                      child: Column(
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          RadioListTile<int>(
                            value: -1,
                            title: Text(context.tr('Sem caderno')),
                            dense: true,
                          ),
                          for (final notebook in notebooks)
                            RadioListTile<int>(
                              value: notebook.id,
                              title: Text(notebook.name),
                              dense: true,
                            ),
                        ],
                      ),
                    ),
                  ),
                ),
              ),
              actions: [
                TextButton(
                  onPressed: () => Navigator.of(context).pop(),
                  child: Text(context.tr('Cancelar')),
                ),
                FilledButton(
                  onPressed: () => Navigator.of(context).pop(value),
                  child: Text(context.tr('Mover')),
                ),
              ],
            );
          },
        );
      },
    );
  }

  Future<void> _bulkAction(String action, List<Note> visibleNotes) async {
    final selected = visibleNotes
        .where((note) => _selectedIds.contains(note.id))
        .toList();
    if (selected.isEmpty) {
      _exitSelection();
      return;
    }
    final ids = selected.map((note) => note.id).toSet();
    if (action == 'export') {
      await showSelectiveExportDialog(context, ref, selectedNoteIds: ids);
      return;
    }
    if (action == 'duplicate') {
      final originals = selected.where((note) => !note.isTrashed).toList();
      if (originals.isEmpty) {
        _exitSelection();
        return;
      }
      final database = ref.read(databaseProvider);
      try {
        for (final note in originals) {
          await database.duplicateNote(
            note.id,
            title: duplicatedNoteTitle(context, note.title),
          );
        }
      } catch (_) {
        if (mounted) {
          showAppSnack(
            context,
            context.tr('Não foi possível duplicar a nota.'),
            error: true,
          );
        }
        return;
      }
      if (!mounted) {
        return;
      }
      _exitSelection();
      showAppSnack(
        context,
        originals.length == 1
            ? context.tr('Nota duplicada.')
            : context.tr('Notas duplicadas.'),
      );
      return;
    }
    final service = ref.read(notesBulkActionsProvider);
    final snapshots = await service.snapshot(ids);
    if (!mounted) {
      return;
    }
    String message;
    try {
      switch (action) {
        case 'pin':
          final pin = !selected.every((note) => note.isPinned);
          message = pin
              ? AppStrings.tr('Notas fixadas.')
              : AppStrings.tr('Notas desafixadas.');
          await service.setPinned(ids, pin);
        case 'move':
          final notebookId = await _pickNotebook();
          if (notebookId == null || !mounted) {
            return;
          }
          await service.moveToNotebook(
            ids,
            notebookId == -1 ? null : notebookId,
          );
          if (!mounted) {
            return;
          }
          message = AppStrings.tr('Notas movidas.');
        case 'tags':
          final tags = await showBulkTagPickerDialog(context, ref);
          if (tags == null || tags.isEmpty || !mounted) {
            return;
          }
          await service.addTags(ids, tags);
          if (!mounted) {
            return;
          }
          message = AppStrings.tr('Tags adicionadas.');
        case 'trash':
          final trash = !selected.every((note) => note.isTrashed);
          message = trash
              ? AppStrings.tr('Notas movidas para a lixeira.')
              : AppStrings.tr('Notas restauradas.');
          await service.setTrashed(ids, trash);
          if (trash && ids.contains(ref.read(selectedNoteIdProvider))) {
            ref.read(selectedNoteIdProvider.notifier).clear();
          }
        default:
          return;
      }
    } catch (error) {
      if (mounted) {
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
    if (!mounted) {
      return;
    }
    _exitSelection();
    showAppSnack(
      context,
      message,
      actionLabel: AppStrings.tr('Desfazer'),
      onAction: () async {
        try {
          await service.restore(snapshots);
        } catch (error) {
          if (mounted) {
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
    );
  }

  @override
  void dispose() {
    _searchDebounce?.cancel();
    _searchController.dispose();
    super.dispose();
  }

  void _onSearchChanged(String value) {
    _searchDebounce?.cancel();
    _searchDebounce = Timer(const Duration(milliseconds: 250), () {
      if (mounted) {
        ref.read(notesFilterProvider.notifier).setQuery(value);
      }
    });
  }

  String _title(
    BuildContext context,
    NotesFilterState filter,
    List<Notebook> notebooks,
    List<Tag> tags,
  ) {
    if (filter.query.trim().isNotEmpty) {
      return context.tr('Resultados');
    }
    switch (filter.view) {
      case NotesView.trash:
        return context.tr('Lixeira');
      case NotesView.pinned:
        return context.tr('Fixadas');
      case NotesView.all:
        if (filter.notebookId != null) {
          for (final notebook in notebooks) {
            if (notebook.id == filter.notebookId) {
              return notebook.name;
            }
          }
          return context.tr('Caderno');
        }
        if (filter.tagId != null) {
          for (final tag in tags) {
            if (tag.id == filter.tagId) {
              return '# ${tag.name}';
            }
          }
          return context.tr('Tag');
        }
        return context.tr('Todas as notas');
    }
  }

  Future<void> _newFromTemplate() async {
    final template = await showTemplatePickerDialog(context, ref);
    if (template == null || !mounted) {
      return;
    }
    await createNoteFromTemplate(ref, context, template);
  }

  Future<void> _emptyTrash() async {
    final confirmed = await showConfirmDialog(
      context,
      title: context.tr('Esvaziar lixeira?'),
      message: context.tr(
        'Todas as notas da lixeira serão excluídas para sempre.',
      ),
      confirmLabel: context.tr('Esvaziar'),
      destructive: true,
    );
    if (!confirmed || !mounted) {
      return;
    }
    try {
      await ref.read(databaseProvider).emptyTrash();
    } catch (_) {
      if (mounted) {
        showAppSnack(
          context,
          context.tr('Não foi possível esvaziar a lixeira.'),
          error: true,
        );
      }
      return;
    }
    if (!mounted) {
      return;
    }
    ref.read(selectedNoteIdProvider.notifier).clear();
  }

  @override
  Widget build(BuildContext context) {
    final palette = context.palette;
    final filter = ref.watch(notesFilterProvider);
    final notesAsync = ref.watch(notesListProvider);
    final notes = notesAsync.value ?? const <Note>[];
    final notebooks = ref.watch(notebooksProvider).value ?? const [];
    final tags = ref.watch(tagsProvider).value ?? const [];
    final selectedId = ref.watch(selectedNoteIdProvider);

    ref.listen(notesFilterProvider, (previous, next) {
      if (previous != next && _selecting) {
        _exitSelection();
      }
    });
    ref.listen(notesFilterProvider.select((state) => state.query), (_, next) {
      _searchDebounce?.cancel();
      if (_searchController.text != next) {
        _searchController.value = TextEditingValue(
          text: next,
          selection: TextSelection.collapsed(offset: next.length),
        );
      }
    });

    final notebooksById = {
      for (final notebook in notebooks) notebook.id: notebook,
    };
    final title = _title(context, filter, notebooks, tags);

    return Container(
      color: palette.paper,
      child: SafeArea(
        right: false,
        child: Column(
          children: [
            if (_selecting)
              Padding(
                padding: const EdgeInsets.fromLTRB(8, 10, 8, 6),
                child: Row(
                  children: [
                    IconButton(
                      tooltip: context.tr('Fechar seleção'),
                      onPressed: _exitSelection,
                      icon: const Icon(Icons.close, size: 20),
                    ),
                    Expanded(
                      child: Text(
                        context.tr(
                          '{count} selecionada(s)',
                          args: {'count': _selectedIds.length},
                        ),
                        style: context.texts.titleSmall,
                      ),
                    ),
                    IconButton(
                      tooltip:
                          notes.isNotEmpty &&
                              notes.every(
                                (note) => _selectedIds.contains(note.id),
                              )
                          ? context.tr('Limpar seleção')
                          : context.tr('Selecionar todas'),
                      onPressed: () {
                        setState(() {
                          final allSelected =
                              notes.isNotEmpty &&
                              notes.every(
                                (note) => _selectedIds.contains(note.id),
                              );
                          _selectedIds.clear();
                          if (!allSelected) {
                            _selectedIds.addAll(notes.map((note) => note.id));
                          }
                          _selecting = _selectedIds.isNotEmpty;
                        });
                      },
                      icon: Icon(
                        notes.isNotEmpty &&
                                notes.every(
                                  (note) => _selectedIds.contains(note.id),
                                )
                            ? Icons.check_box
                            : Icons.check_box_outline_blank,
                        size: 20,
                      ),
                    ),
                    PopupMenuButton<String>(
                      tooltip: context.tr('Ações em lote'),
                      onSelected: (value) => _bulkAction(value, notes),
                      itemBuilder: (context) {
                        final selectedNotes = notes
                            .where((note) => _selectedIds.contains(note.id))
                            .toList();
                        final allPinned =
                            selectedNotes.isNotEmpty &&
                            selectedNotes.every((note) => note.isPinned);
                        final allTrashed =
                            selectedNotes.isNotEmpty &&
                            selectedNotes.every((note) => note.isTrashed);
                        return [
                          PopupMenuItem(
                            value: 'pin',
                            child: Text(
                              allPinned
                                  ? context.tr('Desafixar selecionadas')
                                  : context.tr('Fixar selecionadas'),
                            ),
                          ),
                          PopupMenuItem(
                            value: 'move',
                            child: Text(context.tr('Mover selecionadas')),
                          ),
                          if (selectedNotes.any((note) => !note.isTrashed))
                            PopupMenuItem(
                              value: 'duplicate',
                              child: Text(context.tr('Duplicar selecionadas')),
                            ),
                          PopupMenuItem(
                            value: 'tags',
                            child: Text(context.tr('Adicionar tags')),
                          ),
                          PopupMenuItem(
                            value: 'export',
                            child: Text(context.tr('Exportar selecionadas')),
                          ),
                          PopupMenuItem(
                            value: 'trash',
                            child: Text(
                              allTrashed
                                  ? context.tr('Restaurar selecionadas')
                                  : context.tr('Mover para lixeira'),
                            ),
                          ),
                        ];
                      },
                      icon: const Icon(Icons.more_vert, size: 20),
                    ),
                  ],
                ),
              )
            else
              Padding(
                padding: const EdgeInsets.fromLTRB(16, 16, 12, 8),
                child: Row(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    if (widget.showSidebarButton)
                      Padding(
                        padding: const EdgeInsets.only(right: 4, top: 2),
                        child: IconButton(
                          tooltip: context.tr('Menu'),
                          onPressed: widget.onOpenSidebar,
                          icon: const Icon(Icons.menu, size: 21),
                        ),
                      ),
                    Expanded(
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Text(
                            title,
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: context.texts.headlineSmall?.copyWith(
                              fontFamily: 'Lora',
                              fontWeight: FontWeight.w600,
                              fontSize: 24,
                              letterSpacing: -0.4,
                            ),
                          ),
                          const SizedBox(height: 2),
                          Wrap(
                            spacing: 8,
                            runSpacing: 2,
                            crossAxisAlignment: WrapCrossAlignment.center,
                            children: [
                              Text(
                                notes.length == 1
                                    ? context.tr('1 nota')
                                    : context.tr(
                                        '{count} notas',
                                        args: {'count': notes.length},
                                      ),
                                style: context.texts.bodySmall?.copyWith(
                                  color: palette.inkMuted,
                                ),
                              ),
                              if (filter.view == NotesView.trash &&
                                  notes.isNotEmpty)
                                TextButton(
                                  onPressed: _emptyTrash,
                                  style: TextButton.styleFrom(
                                    padding: const EdgeInsets.symmetric(
                                      horizontal: 12,
                                      vertical: 10,
                                    ),
                                    minimumSize: const Size(0, 44),
                                    tapTargetSize: MaterialTapTargetSize.padded,
                                  ),
                                  child: Text(
                                    context.tr('Esvaziar'),
                                    style: context.texts.bodySmall?.copyWith(
                                      color: Theme.of(context)
                                          .colorScheme
                                          .error,
                                      fontWeight: FontWeight.w600,
                                    ),
                                  ),
                                ),
                            ],
                          ),
                        ],
                      ),
                    ),
                    IconButton(
                      tooltip: context.tr('Filtros e buscas salvas'),
                      onPressed: () => showNotesFilterDialog(context, ref),
                      icon: Badge(
                        isLabelVisible: filter.hasStructuralFilters,
                        child: const Icon(Icons.tune, size: 20),
                      ),
                    ),
                    IconButton(
                      tooltip: context.tr('Novo a partir de modelo'),
                      onPressed: _newFromTemplate,
                      icon: const Icon(Icons.auto_awesome_outlined, size: 20),
                    ),
                    IconButton(
                      tooltip: context.tr('Recortar página da web'),
                      onPressed: () => showWebClipDialog(context, ref),
                      icon: const Icon(Icons.link, size: 20),
                    ),
                    IconButton(
                      tooltip: context.tr('Nova nota'),
                      onPressed: () => createNewNote(ref, context),
                      icon: const Icon(Icons.add_circle_outline, size: 21),
                    ),
                  ],
                ),
              ),
            if (!_selecting) const HabitsNotebookHeader(),
            Padding(
              padding: const EdgeInsets.fromLTRB(16, 4, 16, 12),
              child: TextField(
                controller: _searchController,
                onChanged: _onSearchChanged,
                decoration: InputDecoration(
                  hintText: context.tr('Buscar em notas, PDFs e imagens…'),
                  prefixIcon: const Icon(Icons.search, size: 18),
                  isDense: true,
                  contentPadding: const EdgeInsets.symmetric(
                    vertical: 11,
                    horizontal: 12,
                  ),
                  suffixIcon: filter.query.isEmpty
                      ? null
                      : IconButton(
                          tooltip: context.tr('Limpar busca'),
                          onPressed: () {
                            _searchDebounce?.cancel();
                            _searchController.clear();
                            ref.read(notesFilterProvider.notifier).setQuery('');
                          },
                          icon: const Icon(Icons.close, size: 16),
                        ),
                ),
                style: context.texts.bodyMedium,
              ),
            ),
            Expanded(
              child: notesAsync.hasError && notes.isEmpty
                  ? Center(
                      child: Padding(
                        padding: const EdgeInsets.all(24),
                        child: Column(
                          mainAxisSize: MainAxisSize.min,
                          children: [
                            const Icon(Icons.error_outline, size: 36),
                            const SizedBox(height: 12),
                            Text(
                              context.tr('Não foi possível carregar as notas.'),
                              textAlign: TextAlign.center,
                            ),
                            const SizedBox(height: 16),
                            FilledButton.icon(
                              onPressed: () =>
                                  ref.invalidate(notesListProvider),
                              icon: const Icon(Icons.refresh, size: 18),
                              label: Text(context.tr('Tentar novamente')),
                            ),
                          ],
                        ),
                      ),
                    )
                  : notes.isEmpty
                  ? EmptyState(
                      icon: filter.query.isNotEmpty
                          ? Icons.search_off
                          : filter.view == NotesView.trash
                          ? Icons.delete_outline
                          : filter.view == NotesView.pinned
                          ? Icons.push_pin_outlined
                          : Icons.edit_note_outlined,
                      title: filter.query.isNotEmpty
                          ? context.tr('Nada encontrado')
                          : filter.view == NotesView.trash
                          ? context.tr('Lixeira vazia')
                          : filter.view == NotesView.pinned
                          ? context.tr('Nenhuma nota fixada')
                          : context.tr('Nenhuma nota ainda'),
                      message: filter.query.isNotEmpty
                          ? context.tr('Tente outra palavra ou limpe a busca.')
                          : filter.view == NotesView.trash
                          ? context.tr(
                              'Notas excluídas aparecem aqui antes de sumir de vez.',
                            )
                          : filter.view == NotesView.pinned
                          ? context.tr(
                              'Fixe as notas importantes para encontrá-las rápido.',
                            )
                          : context.tr(
                              'Crie sua primeira nota e comece a escrever.',
                            ),
                      action:
                          filter.query.isNotEmpty ||
                              filter.view == NotesView.trash
                          ? null
                          : FilledButton.icon(
                              onPressed: () => createNewNote(ref, context),
                              icon: const Icon(Icons.add, size: 18),
                              label: Text(context.tr('Criar nota')),
                            ),
                    )
                  : ListView.builder(
                      padding: const EdgeInsets.fromLTRB(10, 0, 10, 16),
                      itemCount: notes.length,
                      itemBuilder: (context, index) {
                        final note = notes[index];
                        return _NoteListItem(
                          note: note,
                          query: filter.query,
                          selected: note.id == selectedId,
                          selectionMode: _selecting,
                          checked: _selectedIds.contains(note.id),
                          notebook: note.notebookId == null
                              ? null
                              : notebooksById[note.notebookId],
                          showNotebook:
                              filter.notebookId == null && filter.tagId == null,
                          onTap: _selecting
                              ? () => _toggleSelection(note.id)
                              : () => widget.onOpenNote(note),
                          onLongPress: _selecting
                              ? null
                              : () => _startSelection(note.id),
                          onToggleSelect: () => _toggleSelection(note.id),
                          onTogglePin: () =>
                              ref.read(databaseProvider).togglePinned(note),
                          onMove: () => moveNoteToNotebook(ref, context, note),
                          onDuplicate: () => duplicateNote(ref, context, note),
                          onTrash: () => toggleNoteTrash(ref, context, note),
                          onDelete: () =>
                              deleteNotePermanently(ref, context, note),
                        );
                      },
                    ),
            ),
          ],
        ),
      ),
    );
  }
}

class _SearchSnippet extends StatelessWidget {
  const _SearchSnippet({required this.match, this.onOpenSource});

  final SearchMatch match;
  final VoidCallback? onOpenSource;

  @override
  Widget build(BuildContext context) {
    final palette = context.palette;
    final start = match.start.clamp(0, match.snippet.length);
    final end = match.end.clamp(start, match.snippet.length);
    final label = switch (match.source) {
      SearchMatchSource.note => context.tr('Na nota'),
      SearchMatchSource.pdf => context.tr('No PDF'),
      SearchMatchSource.image => context.tr('Na imagem'),
      SearchMatchSource.attachment => context.tr('No anexo'),
    };
    final detail = match.label;
    final page = match.page;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            Icon(
              switch (match.source) {
                SearchMatchSource.note => Icons.notes_outlined,
                SearchMatchSource.pdf => Icons.picture_as_pdf_outlined,
                SearchMatchSource.image => Icons.image_outlined,
                SearchMatchSource.attachment => Icons.attach_file,
              },
              size: 12,
              color: palette.accent,
            ),
            const SizedBox(width: 4),
            Flexible(
              child: Text(
                [
                  if (detail == null) label else '$label · $detail',
                  if (page != null)
                    context.tr('Página {page}', args: {'page': page}),
                ].join(' · '),
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: context.texts.bodySmall?.copyWith(
                  fontSize: 10.5,
                  color: palette.accent,
                  fontWeight: FontWeight.w600,
                ),
              ),
            ),
            if (onOpenSource != null) ...[
              const SizedBox(width: 4),
              TextButton(
                onPressed: onOpenSource,
                style: TextButton.styleFrom(
                  padding: const EdgeInsets.symmetric(
                    horizontal: 12,
                    vertical: 10,
                  ),
                  minimumSize: const Size(0, 44),
                  tapTargetSize: MaterialTapTargetSize.padded,
                  shape: RoundedRectangleBorder(
                    borderRadius: BorderRadius.circular(999),
                  ),
                ),
                child: Text(
                  context.tr('Abrir'),
                  style: context.texts.bodySmall?.copyWith(
                    fontSize: 10.5,
                    color: Theme.of(context).colorScheme.primary,
                    fontWeight: FontWeight.w700,
                  ),
                ),
              ),
            ],
          ],
        ),
        const SizedBox(height: 3),
        Text.rich(
          TextSpan(
            children: [
              if (start > 0) TextSpan(text: match.snippet.substring(0, start)),
              TextSpan(
                text: match.snippet.substring(start, end),
                style: TextStyle(
                  backgroundColor: palette.highlight,
                  color: palette.ink,
                  fontWeight: FontWeight.w700,
                ),
              ),
              if (end < match.snippet.length)
                TextSpan(text: match.snippet.substring(end)),
            ],
          ),
          maxLines: 2,
          overflow: TextOverflow.ellipsis,
          style: context.texts.bodySmall?.copyWith(
            color: palette.inkMuted,
            height: 1.45,
            fontSize: 12,
          ),
        ),
      ],
    );
  }
}

class _NoteListItem extends ConsumerWidget {
  const _NoteListItem({
    required this.note,
    required this.query,
    required this.selected,
    required this.selectionMode,
    required this.checked,
    required this.notebook,
    required this.showNotebook,
    required this.onTap,
    this.onLongPress,
    required this.onToggleSelect,
    required this.onTogglePin,
    required this.onMove,
    required this.onDuplicate,
    required this.onTrash,
    required this.onDelete,
  });

  final Note note;
  final String query;
  final bool selected;
  final bool selectionMode;
  final bool checked;
  final Notebook? notebook;
  final bool showNotebook;
  final VoidCallback onTap;
  final VoidCallback? onLongPress;
  final VoidCallback onToggleSelect;
  final VoidCallback onTogglePin;
  final VoidCallback onMove;
  final VoidCallback onDuplicate;
  final VoidCallback onTrash;
  final VoidCallback onDelete;

  Color _notebookColor(BuildContext context) {
    final raw = notebook?.color;
    if (raw != null && raw.startsWith('#') && raw.length == 7) {
      final value = int.tryParse(raw.substring(1), radix: 16);
      if (value != null) {
        return Color(0xFF000000 | value);
      }
    }
    return Theme.of(context).colorScheme.primary;
  }

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final palette = context.palette;
    final title = note.title.trim().isEmpty
        ? context.tr('Sem título')
        : note.title.trim();
    final preview = notePreview(note.plainText);
    final timestamp = formatNoteTimestamp(note.updatedAt);
    final trimmedQuery = query.trim();
    final match = trimmedQuery.isEmpty
        ? null
        : ref
              .watch(
                searchMatchProvider((noteId: note.id, query: trimmedQuery)),
              )
              .value;

    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 2),
      child: Material(
        color: selected ? palette.surface : Colors.transparent,
        borderRadius: BorderRadius.circular(14),
        child: InkWell(
          borderRadius: BorderRadius.circular(14),
          onTap: onTap,
          onLongPress: onLongPress,
          child: Container(
            padding: const EdgeInsets.fromLTRB(14, 12, 6, 12),
            decoration: BoxDecoration(
              borderRadius: BorderRadius.circular(14),
              border: Border.all(
                color: selected ? palette.divider : Colors.transparent,
              ),
            ),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Row(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    if (selectionMode) ...[
                      SizedBox(
                        width: 24,
                        height: 24,
                        child: Checkbox(
                          value: checked,
                          onChanged: (_) => onToggleSelect(),
                          visualDensity: VisualDensity.compact,
                        ),
                      ),
                      const SizedBox(width: 4),
                    ] else if (note.isPinned) ...[
                      Icon(
                        Icons.push_pin,
                        size: 13,
                        color: Theme.of(context).colorScheme.primary,
                      ),
                      const SizedBox(width: 5),
                    ],
                    Expanded(
                      child: Text(
                        title,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: context.texts.titleSmall?.copyWith(
                          fontSize: 14,
                          fontWeight: FontWeight.w600,
                          letterSpacing: -0.1,
                        ),
                      ),
                    ),
                    const SizedBox(width: 6),
                    Text(
                      timestamp,
                      style: context.texts.bodySmall?.copyWith(
                        fontSize: 10.5,
                        color: palette.inkMuted,
                      ),
                    ),
                    PopupMenuButton<String>(
                      tooltip: context.tr('Ações da nota'),
                      iconSize: 16,
                      padding: EdgeInsets.zero,
                      icon: Icon(Icons.more_vert, color: palette.inkMuted),
                      onSelected: (value) {
                        switch (value) {
                          case 'select':
                            onToggleSelect();
                          case 'pin':
                            onTogglePin();
                          case 'move':
                            onMove();
                          case 'duplicate':
                            onDuplicate();
                          case 'trash':
                          case 'restore':
                            onTrash();
                          case 'delete':
                            onDelete();
                        }
                      },
                      itemBuilder: (context) => [
                        PopupMenuItem(
                          value: 'select',
                          child: Text(context.tr('Selecionar')),
                        ),
                        PopupMenuItem(
                          value: 'pin',
                          child: Text(
                            note.isPinned
                                ? context.tr('Desafixar')
                                : context.tr('Fixar'),
                          ),
                        ),
                        if (!note.isTrashed)
                          PopupMenuItem(
                            value: 'move',
                            child: Text(context.tr('Mover para caderno')),
                          ),
                        if (!note.isTrashed)
                          PopupMenuItem(
                            value: 'duplicate',
                            child: Text(context.tr('Duplicar')),
                          ),
                        if (note.isTrashed)
                          PopupMenuItem(
                            value: 'restore',
                            child: Text(context.tr('Restaurar')),
                          )
                        else
                          PopupMenuItem(
                            value: 'trash',
                            child: Text(context.tr('Mover para lixeira')),
                          ),
                        if (note.isTrashed)
                          PopupMenuItem(
                            value: 'delete',
                            child: Text(context.tr('Excluir para sempre')),
                          ),
                      ],
                    ),
                  ],
                ),
                if (match != null) ...[
                  const SizedBox(height: 5),
                  Padding(
                    padding: const EdgeInsets.only(right: 8),
                    child: _SearchSnippet(
                      match: match,
                      onOpenSource: match.attachmentId == null
                          ? null
                          : () async {
                              final attachment = await ref
                                  .read(databaseProvider)
                                  .getAttachment(match.attachmentId!);
                              if (attachment != null && context.mounted) {
                                await showAttachmentViewer(
                                  context,
                                  attachment,
                                  initialPage: match.page ?? 1,
                                );
                              }
                            },
                    ),
                  ),
                ] else if (preview.isNotEmpty) ...[
                  const SizedBox(height: 4),
                  Padding(
                    padding: const EdgeInsets.only(right: 8),
                    child: Text(
                      preview,
                      maxLines: 2,
                      overflow: TextOverflow.ellipsis,
                      style: context.texts.bodySmall?.copyWith(
                        color: palette.inkMuted,
                        height: 1.45,
                        fontSize: 12,
                      ),
                    ),
                  ),
                ],
                if (showNotebook && notebook != null) ...[
                  const SizedBox(height: 7),
                  Row(
                    children: [
                      Container(
                        width: 5,
                        height: 5,
                        decoration: BoxDecoration(
                          color: _notebookColor(context),
                          shape: BoxShape.circle,
                        ),
                      ),
                      const SizedBox(width: 5),
                      Text(
                        notebook!.name,
                        style: context.texts.bodySmall?.copyWith(
                          fontSize: 10.5,
                          color: palette.inkMuted,
                        ),
                      ),
                      if (note.isTrashed) ...[
                        const SizedBox(width: 8),
                        Icon(
                          Icons.delete_outline,
                          size: 11,
                          color: palette.inkMuted,
                        ),
                        const SizedBox(width: 3),
                        Text(
                          context.tr('na lixeira'),
                          style: context.texts.bodySmall?.copyWith(
                            fontSize: 10.5,
                            color: palette.inkMuted,
                          ),
                        ),
                      ],
                    ],
                  ),
                ],
              ],
            ),
          ),
        ),
      ),
    );
  }
}
