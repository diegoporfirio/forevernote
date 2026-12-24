import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';

import '../../data/app_database.dart';
import '../../l10n/app_strings.dart';
import '../../providers.dart';
import '../../widgets/dialogs.dart';

Future<int?> createNewNote(WidgetRef ref, BuildContext context) async {
  final database = ref.read(databaseProvider);
  final filter = ref.read(notesFilterProvider);
  var notebookId = filter.noNotebook ? null : filter.notebookId;
  if (notebookId == null && !filter.noNotebook) {
    final notebooks = await database.allNotebooks();
    if (notebooks.isNotEmpty) {
      notebookId = notebooks.first.id;
    }
  }
  final hiddenByStructuralFilter =
      filter.noNotebook ||
      filter.noTag ||
      filter.hasAttachments ||
      filter.overdueReminder ||
      filter.updatedWithinDays != null;
  if (filter.view != NotesView.all ||
      filter.tagId != null ||
      hiddenByStructuralFilter) {
    ref.read(notesFilterProvider.notifier).showAll();
  }
  final int id;
  try {
    id = await database.createNote(notebookId: notebookId);
  } catch (_) {
    if (context.mounted) {
      showAppSnack(
        context,
        context.tr('Não foi possível criar a nota.'),
        error: true,
      );
    }
    return null;
  }
  ref.read(homeVisibleProvider.notifier).hideHome();
  ref.read(selectedNoteIdProvider.notifier).select(id);
  if (context.mounted && MediaQuery.sizeOf(context).width < 760) {
    unawaited(context.push('/note/$id'));
  }
  return id;
}

Future<int?> createNoteFromTemplate(
  WidgetRef ref,
  BuildContext context,
  NoteTemplate template,
) async {
  final database = ref.read(databaseProvider);
  final filter = ref.read(notesFilterProvider);
  var notebookId = filter.noNotebook ? null : filter.notebookId;
  if (notebookId == null && !filter.noNotebook) {
    final notebooks = await database.allNotebooks();
    if (notebooks.isNotEmpty) {
      notebookId = notebooks.first.id;
    }
  }
  final hiddenByStructuralFilter =
      filter.noNotebook ||
      filter.noTag ||
      filter.hasAttachments ||
      filter.overdueReminder ||
      filter.updatedWithinDays != null;
  if (filter.view != NotesView.all ||
      filter.tagId != null ||
      hiddenByStructuralFilter) {
    ref.read(notesFilterProvider.notifier).showAll();
  }
  final int id;
  try {
    id = await database.createNote(
      notebookId: notebookId,
      title: template.title.isEmpty ? template.name : template.title,
      content: template.content,
    );
  } catch (_) {
    if (context.mounted) {
      showAppSnack(
        context,
        context.tr('Não foi possível criar a nota.'),
        error: true,
      );
    }
    return null;
  }
  ref.read(homeVisibleProvider.notifier).hideHome();
  ref.read(selectedNoteIdProvider.notifier).select(id);
  if (context.mounted && MediaQuery.sizeOf(context).width < 760) {
    unawaited(context.push('/note/$id'));
  }
  return id;
}

Future<void> moveNoteToNotebook(
  WidgetRef ref,
  BuildContext context,
  Note note,
) async {
  final database = ref.read(databaseProvider);
  final notebooks = await database.allNotebooks();
  if (!context.mounted) {
    return;
  }
  final selected = await showDialog<int>(
    context: context,
    builder: (context) {
      var value = note.notebookId ?? -1;
      return StatefulBuilder(
        builder: (context, setState) {
          return AlertDialog(
            title: Text(context.tr('Mover para caderno')),
            content: SizedBox(
              width: 360,
              // AlertDialog content does not scroll by itself; cap the
              // height and scroll the list so many notebooks cannot
              // overflow small screens.
              child: ConstrainedBox(
                constraints: const BoxConstraints(maxHeight: 320),
                child: SingleChildScrollView(
                  child: RadioGroup<int>(
                    groupValue: value,
                    onChanged: (next) => setState(() => value = next ?? -1),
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
  if (selected != null) {
    try {
      await database.setNoteNotebook(note.id, selected == -1 ? null : selected);
    } catch (_) {
      if (context.mounted) {
        showAppSnack(
          context,
          context.tr('Não foi possível mover a nota.'),
          error: true,
        );
      }
    }
  }
}

Future<bool> toggleNoteTrash(
  WidgetRef ref,
  BuildContext context,
  Note note,
) async {
  final database = ref.read(databaseProvider);
  final trashing = !note.isTrashed;
  try {
    await database.setTrashed(note.id, trashing);
  } catch (_) {
    if (context.mounted) {
      showAppSnack(
        context,
        context.tr('Não foi possível mover a nota.'),
        error: true,
      );
    }
    return false;
  }
  if (!trashing) {
    return true;
  }
  final selection = ref.read(selectedNoteIdProvider.notifier);
  if (ref.read(selectedNoteIdProvider) == note.id) {
    selection.clear();
  }
  if (!context.mounted) {
    return true;
  }
  showAppSnack(
    context,
    context.tr('Nota movida para a lixeira.'),
    actionLabel: context.tr('Desfazer'),
    onAction: () async {
      try {
        await database.setTrashed(note.id, false);
      } catch (_) {
        if (context.mounted) {
          showAppSnack(
            context,
            context.tr('Não foi possível restaurar a nota.'),
            error: true,
          );
        }
        return;
      }
      selection.select(note.id);
    },
  );
  return true;
}

Future<bool> deleteNotePermanently(
  WidgetRef ref,
  BuildContext context,
  Note note,
) async {
  final confirmed = await showDialog<bool>(
    context: context,
    builder: (context) => AlertDialog(
      title: Text(context.tr('Excluir para sempre?')),
      content: Text(
        context.tr(
          'Esta ação não pode ser desfeita. O backup mais recente ainda pode conter a nota até ser substituído.',
        ),
      ),
      actions: [
        TextButton(
          onPressed: () => Navigator.of(context).pop(false),
          child: Text(context.tr('Cancelar')),
        ),
        FilledButton(
          style: FilledButton.styleFrom(
            backgroundColor: Theme.of(context).colorScheme.error,
            foregroundColor: Theme.of(context).colorScheme.onError,
          ),
          onPressed: () => Navigator.of(context).pop(true),
          child: Text(context.tr('Excluir')),
        ),
      ],
    ),
  );
  if (confirmed != true) {
    return false;
  }
  try {
    await ref.read(databaseProvider).deleteNotePermanently(note.id);
  } catch (_) {
    if (context.mounted) {
      showAppSnack(
        context,
        context.tr('Não foi possível excluir a nota.'),
        error: true,
      );
    }
    return false;
  }
  if (ref.read(selectedNoteIdProvider) == note.id) {
    ref.read(selectedNoteIdProvider.notifier).clear();
  }
  return true;
}

/// Default title for a duplicated note, localized for the current UI.
String duplicatedNoteTitle(BuildContext context, String sourceTitle) {
  final trimmed = sourceTitle.trim();
  if (trimmed.isEmpty) {
    return context.tr('Cópia');
  }
  return context.tr('{title} (cópia)', args: {'title': trimmed});
}

/// Duplicates [note] in the database and selects/opens the copy.
Future<int?> duplicateNote(
  WidgetRef ref,
  BuildContext context,
  Note note, {
  String? titleOverride,
}) async {
  final database = ref.read(databaseProvider);
  final title = duplicatedNoteTitle(context, titleOverride ?? note.title);
  final int? id;
  try {
    id = await database.duplicateNote(note.id, title: title);
  } catch (_) {
    if (context.mounted) {
      showAppSnack(
        context,
        context.tr('Não foi possível duplicar a nota.'),
        error: true,
      );
    }
    return null;
  }
  if (id == null) {
    if (context.mounted) {
      showAppSnack(
        context,
        context.tr('Não foi possível duplicar a nota.'),
        error: true,
      );
    }
    return null;
  }
  ref.read(selectedNoteIdProvider.notifier).select(id);
  if (!context.mounted) {
    return id;
  }
  showAppSnack(context, context.tr('Nota duplicada.'));
  if (MediaQuery.sizeOf(context).width < 760) {
    unawaited(context.push('/note/$id'));
  }
  return id;
}
