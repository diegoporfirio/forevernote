import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';

import '../../core/app_theme.dart';
import '../../core/formatting.dart';
import '../../data/app_database.dart';
import '../../l10n/app_strings.dart';
import '../home/home_providers.dart';
import 'notes_providers.dart';

Future<void> showQuickSwitcherDialog(BuildContext context, WidgetRef ref) {
  return showDialog<void>(
    context: context,
    builder: (context) => const _QuickSwitcherDialog(),
  );
}

class _QuickSwitcherDialog extends ConsumerStatefulWidget {
  const _QuickSwitcherDialog();

  @override
  ConsumerState<_QuickSwitcherDialog> createState() =>
      _QuickSwitcherDialogState();
}

class _QuickSwitcherDialogState extends ConsumerState<_QuickSwitcherDialog> {
  final _controller = TextEditingController();
  String _query = '';

  // Lowercased search corpus for titles, rebuilt only when the notes list
  // identity changes. Plain text is lowercased lazily up to the first 60
  // matches instead of copying every note body on every open.
  List<Note>? _cachedNotes;
  List<String> _lowerTitles = const [];

  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }

  void _open(Note note) {
    final wide = MediaQuery.sizeOf(context).width >= 760;
    final router = wide ? null : GoRouter.of(context);
    ref.read(homeVisibleProvider.notifier).hideHome();
    ref.read(selectedNoteIdProvider.notifier).select(note.id);
    Navigator.of(context).pop();
    if (router != null) {
      router.push('/note/${note.id}');
    }
  }

  @override
  Widget build(BuildContext context) {
    final palette = context.palette;
    final notes = ref.watch(allActiveNotesProvider).value ?? const <Note>[];
    if (!identical(_cachedNotes, notes)) {
      _cachedNotes = notes;
      _lowerTitles = [for (final note in notes) note.title.toLowerCase()];
    }
    final query = _query.trim().toLowerCase();
    final visible = <Note>[];
    if (query.isEmpty) {
      visible.addAll(notes.take(60));
    } else {
      for (var i = 0; i < notes.length && visible.length < 60; i++) {
        if (_lowerTitles[i].contains(query) ||
            notes[i].plainText.toLowerCase().contains(query)) {
          visible.add(notes[i]);
        }
      }
    }
    return AlertDialog(
      title: Text(context.tr('Ir para a nota')),
      contentPadding: const EdgeInsets.fromLTRB(20, 12, 20, 8),
      content: SizedBox(
        width: 520,
        height: 420,
        child: Column(
          children: [
            TextField(
              key: const ValueKey('quick-switcher-field'),
              controller: _controller,
              autofocus: true,
              onChanged: (value) => setState(() => _query = value),
              onSubmitted: (_) {
                if (visible.isNotEmpty) {
                  _open(visible.first);
                }
              },
              decoration: InputDecoration(
                hintText: context.tr('Buscar por título ou conteúdo…'),
                prefixIcon: const Icon(Icons.search, size: 18),
                isDense: true,
              ),
            ),
            const SizedBox(height: 10),
            Expanded(
              child: visible.isEmpty
                  ? Center(
                      child: Text(
                        context.tr('Nenhuma nota encontrada.'),
                        style: context.texts.bodySmall?.copyWith(
                          color: palette.inkMuted,
                        ),
                      ),
                    )
                  : ListView.builder(
                      itemCount: visible.length,
                      itemBuilder: (context, index) {
                        final note = visible[index];
                        final title = note.title.trim().isEmpty
                            ? context.tr('Sem título')
                            : note.title.trim();
                        return ListTile(
                          dense: true,
                          contentPadding: const EdgeInsets.symmetric(
                            horizontal: 4,
                          ),
                          leading: const Icon(Icons.notes_outlined, size: 18),
                          title: Text(
                            title,
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                          ),
                          subtitle: Text(
                            [
                              formatNoteTimestamp(note.updatedAt),
                              if (note.plainText.trim().isNotEmpty)
                                notePreview(note.plainText, maxLength: 60),
                            ].join(' • '),
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: context.texts.bodySmall?.copyWith(
                              color: palette.inkMuted,
                            ),
                          ),
                          onTap: () => _open(note),
                        );
                      },
                    ),
            ),
          ],
        ),
      ),
      actions: [
        TextButton(
          onPressed: () => Navigator.of(context).pop(),
          child: Text(context.tr('Fechar')),
        ),
      ],
    );
  }
}
