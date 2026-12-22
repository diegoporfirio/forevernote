import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../core/app_theme.dart';
import '../../data/app_database.dart';
import '../../l10n/app_strings.dart';
import '../../widgets/dialogs.dart';
import 'notes_providers.dart';

Future<void> showNotesFilterDialog(BuildContext context, WidgetRef ref) {
  return showDialog<void>(
    context: context,
    builder: (context) => const _NotesFilterDialog(),
  );
}

String noteSortLabel(BuildContext context, NoteSortOrder sort) {
  return switch (sort) {
    NoteSortOrder.updatedDesc => context.tr('Mais recentes'),
    NoteSortOrder.updatedAsc => context.tr('Mais antigas'),
    NoteSortOrder.createdDesc => context.tr('Data de criação'),
    NoteSortOrder.titleAsc => context.tr('Título (A-Z)'),
  };
}

class _NotesFilterDialog extends ConsumerStatefulWidget {
  const _NotesFilterDialog();

  @override
  ConsumerState<_NotesFilterDialog> createState() => _NotesFilterDialogState();
}

class _NotesFilterDialogState extends ConsumerState<_NotesFilterDialog> {
  late NotesFilterState _filter;

  @override
  void initState() {
    super.initState();
    _filter = ref.read(notesFilterProvider);
  }

  Future<void> _saveSearch() async {
    final name = await showTextPromptDialog(
      context,
      title: context.tr('Salvar busca atual'),
      label: context.tr('Nome da busca'),
      confirmLabel: context.tr('Salvar'),
      maxLength: 60,
    );
    if (name == null || name.trim().isEmpty) {
      return;
    }
    try {
      await ref
          .read(savedSearchesProvider.notifier)
          .save(name: name.trim(), filter: _filter);
      if (mounted) {
        showAppSnack(context, context.tr('Busca salva.'));
      }
    } catch (error) {
      if (mounted) {
        showAppSnack(
          context,
          AppStrings.tr(
            'Não foi possível salvar a busca: {error}',
            args: {'error': error},
          ),
          error: true,
        );
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    final palette = context.palette;
    final savedSearches =
        ref.watch(savedSearchesProvider).value ?? const <SavedSearch>[];
    return AlertDialog(
      title: Text(context.tr('Filtros e buscas salvas')),
      content: SizedBox(
        width: 520,
        child: ConstrainedBox(
          constraints: const BoxConstraints(maxHeight: 560),
          child: SingleChildScrollView(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              mainAxisSize: MainAxisSize.min,
              children: [
                Text(
                  context.tr('Filtros estruturais'),
                  style: context.texts.labelLarge?.copyWith(
                    color: palette.inkMuted,
                  ),
                ),
                const SizedBox(height: 8),
                Wrap(
                  spacing: 6,
                  runSpacing: 6,
                  children: [
                    FilterChip(
                      label: Text(context.tr('Sem caderno')),
                      selected: _filter.noNotebook,
                      onSelected: (value) => setState(() {
                        _filter = _filter.copyWith(noNotebook: value);
                      }),
                    ),
                    FilterChip(
                      label: Text(context.tr('Sem tag')),
                      selected: _filter.noTag,
                      onSelected: (value) => setState(() {
                        _filter = _filter.copyWith(noTag: value);
                      }),
                    ),
                    FilterChip(
                      label: Text(context.tr('Com anexos')),
                      selected: _filter.hasAttachments,
                      onSelected: (value) => setState(() {
                        _filter = _filter.copyWith(hasAttachments: value);
                      }),
                    ),
                    FilterChip(
                      label: Text(context.tr('Lembrete vencido')),
                      selected: _filter.overdueReminder,
                      onSelected: (value) => setState(() {
                        _filter = _filter.copyWith(overdueReminder: value);
                      }),
                    ),
                    FilterChip(
                      label: Text(context.tr('Atualizadas em 7 dias')),
                      selected: _filter.updatedWithinDays == 7,
                      onSelected: (value) => setState(() {
                        _filter = value
                            ? _filter.copyWith(updatedWithinDays: 7)
                            : _filter.copyWith(clearUpdatedWithinDays: true);
                      }),
                    ),
                    FilterChip(
                      label: Text(context.tr('Atualizadas em 30 dias')),
                      selected: _filter.updatedWithinDays == 30,
                      onSelected: (value) => setState(() {
                        _filter = value
                            ? _filter.copyWith(updatedWithinDays: 30)
                            : _filter.copyWith(clearUpdatedWithinDays: true);
                      }),
                    ),
                  ],
                ),
                const SizedBox(height: 16),
                Text(
                  context.tr('Ordenação'),
                  style: context.texts.labelLarge?.copyWith(
                    color: palette.inkMuted,
                  ),
                ),
                const SizedBox(height: 8),
                Wrap(
                  spacing: 6,
                  runSpacing: 6,
                  children: [
                    for (final sort in NoteSortOrder.values)
                      ChoiceChip(
                        label: Text(noteSortLabel(context, sort)),
                        selected: _filter.sort == sort,
                        onSelected: (_) => setState(() {
                          _filter = _filter.copyWith(sort: sort);
                        }),
                      ),
                  ],
                ),
                const SizedBox(height: 18),
                Row(
                  children: [
                    Expanded(
                      child: Text(
                        context.tr('Buscas salvas'),
                        style: context.texts.labelLarge?.copyWith(
                          color: palette.inkMuted,
                        ),
                      ),
                    ),
                    TextButton.icon(
                      onPressed: _saveSearch,
                      icon: const Icon(Icons.bookmark_add_outlined, size: 17),
                      label: Text(context.tr('Salvar busca atual')),
                    ),
                  ],
                ),
                if (savedSearches.isEmpty)
                  Padding(
                    padding: const EdgeInsets.symmetric(vertical: 8),
                    child: Text(
                      context.tr('Nenhuma busca salva ainda.'),
                      style: context.texts.bodySmall?.copyWith(
                        color: palette.inkMuted,
                      ),
                    ),
                  )
                else
                  for (final search in savedSearches)
                    ListTile(
                      dense: true,
                      contentPadding: EdgeInsets.zero,
                      leading: const Icon(Icons.bookmark_outline, size: 18),
                      title: Text(search.name),
                      subtitle: Text(
                        search.filter.query.isNotEmpty
                            ? search.filter.query
                            : context.tr('Filtros salvos'),
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: context.texts.bodySmall?.copyWith(
                          color: palette.inkMuted,
                        ),
                      ),
                      trailing: IconButton(
                        tooltip: context.tr('Excluir busca'),
                        icon: const Icon(Icons.close, size: 16),
                        onPressed: () async {
                          try {
                            await ref
                                .read(savedSearchesProvider.notifier)
                                .remove(search.id);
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
                            showAppSnack(
                              context,
                              context.tr('Busca removida.'),
                            );
                          }
                        },
                      ),
                      onTap: () {
                        ref
                            .read(notesFilterProvider.notifier)
                            .setFilter(search.filter);
                        Navigator.of(context).pop();
                      },
                    ),
              ],
            ),
          ),
        ),
      ),
      actions: [
        TextButton(
          onPressed: () {
            setState(() {
              _filter = NotesFilterState(view: _filter.view);
            });
          },
          child: Text(context.tr('Limpar filtros')),
        ),
        TextButton(
          onPressed: () => Navigator.of(context).pop(),
          child: Text(context.tr('Cancelar')),
        ),
        FilledButton(
          onPressed: () {
            ref.read(notesFilterProvider.notifier).setFilter(_filter);
            Navigator.of(context).pop();
          },
          child: Text(context.tr('Aplicar')),
        ),
      ],
    );
  }
}
