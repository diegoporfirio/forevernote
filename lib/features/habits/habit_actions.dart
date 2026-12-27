import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';

import '../../l10n/app_strings.dart';
import '../../providers.dart';
import '../../widgets/dialogs.dart';

/// Creates a reflection (or weekly review) note inside the habits notebook,
/// selects it and opens the editor.
Future<void> createHabitReflectionNoteAndOpen(
  WidgetRef ref,
  BuildContext context, {
  bool weekly = false,
}) async {
  final service = ref.read(habitServiceProvider);
  final int noteId;
  try {
    noteId = await service.createReflectionNote(weekly: weekly);
  } catch (_) {
    if (context.mounted) {
      showAppSnack(
        context,
        context.tr('Não foi possível criar a nota.'),
        error: true,
      );
    }
    return;
  }
  final notebookId = await service.resolveNotebookId();
  if (notebookId != null) {
    ref.read(notesFilterProvider.notifier).selectNotebook(notebookId);
  } else {
    ref.read(notesFilterProvider.notifier).showAll();
  }
  ref.read(homeVisibleProvider.notifier).hideHome();
  ref.read(selectedNoteIdProvider.notifier).select(noteId);
  if (context.mounted && MediaQuery.sizeOf(context).width < 760) {
    unawaited(context.push('/note/$noteId'));
  }
}

class HabitReflectionChoice {
  const HabitReflectionChoice._();

  /// Shows the reflection options and creates the chosen note.
  static Future<void> chooseAndCreate(
    WidgetRef ref,
    BuildContext context,
  ) async {
    final choice = await showDialog<bool>(
      context: context,
      builder: (context) => AlertDialog(
        title: Text(context.tr('Nova nota de hábitos')),
        content: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            ListTile(
              contentPadding: EdgeInsets.zero,
              leading: const Icon(Icons.edit_note_outlined),
              title: Text(context.tr('Reflexão de hoje')),
              subtitle: Text(
                context.tr(
                  'O que funcionou, o que dificultou e o ajuste para amanhã.',
                ),
              ),
              onTap: () => Navigator.of(context).pop(false),
            ),
            ListTile(
              contentPadding: EdgeInsets.zero,
              leading: const Icon(Icons.calendar_view_week_outlined),
              title: Text(context.tr('Revisão da semana')),
              subtitle: Text(
                context.tr(
                  'Números dos hábitos e ajustes de ambiente para a próxima semana.',
                ),
              ),
              onTap: () => Navigator.of(context).pop(true),
            ),
          ],
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.of(context).pop(),
            child: Text(context.tr('Cancelar')),
          ),
        ],
      ),
    );
    if (choice == null || !context.mounted) {
      return;
    }
    await createHabitReflectionNoteAndOpen(ref, context, weekly: choice);
  }
}
