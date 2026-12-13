import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';

import '../../core/app_theme.dart';
import 'note_editor.dart';
import 'notes_list_panel.dart';
import 'notes_providers.dart';

class NotesArea extends ConsumerWidget {
  const NotesArea({
    super.key,
    this.showSidebarButton = false,
    this.onOpenSidebar,
  });

  final bool showSidebarButton;
  final VoidCallback? onOpenSidebar;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final palette = context.palette;
    final wideEditor = MediaQuery.sizeOf(context).width >= 760;

    ref.listen(notesListProvider, (_, next) {
      final list = next.value;
      if (list == null) {
        return;
      }
      final selected = ref.read(selectedNoteIdProvider);
      if (selected != null && !list.any((note) => note.id == selected)) {
        ref.read(selectedNoteIdProvider.notifier).clear();
        return;
      }
      if (selected == null &&
          wideEditor &&
          list.isNotEmpty &&
          ref.read(notesFilterProvider).query.isEmpty) {
        ref.read(selectedNoteIdProvider.notifier).select(list.first.id);
      }
    });

    void openNote(note) {
      ref.read(selectedNoteIdProvider.notifier).select(note.id);
      if (!wideEditor) {
        context.push('/note/${note.id}');
      }
    }

    return LayoutBuilder(
      builder: (context, constraints) {
        final showEditor = constraints.maxWidth >= 760;
        final listPanel = NotesListPanel(
          onOpenNote: openNote,
          showSidebarButton: showSidebarButton,
          onOpenSidebar: onOpenSidebar,
        );
        if (!showEditor) {
          return listPanel;
        }
        return Row(
          children: [
            SizedBox(width: 336, child: listPanel),
            VerticalDivider(width: 1, thickness: 1, color: palette.divider),
            Expanded(child: SafeArea(left: false, child: NoteEditorPanel())),
          ],
        );
      },
    );
  }
}
