import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../data/app_database.dart';
import '../../l10n/app_strings.dart';
import '../../providers.dart';
import '../../widgets/dialogs.dart';

Future<void> showTagPickerDialog(
  BuildContext context,
  WidgetRef ref,
  int noteId,
  List<Tag> currentTags,
) async {
  await showDialog<void>(
    context: context,
    builder: (context) => _TagPickerDialog(
      noteId: noteId,
      initialTagIds: currentTags.map((tag) => tag.id).toSet(),
    ),
  );
}

/// Lets the user choose tags to add to several notes at once.
Future<Set<int>?> showBulkTagPickerDialog(
  BuildContext context,
  WidgetRef ref,
) async {
  return showDialog<Set<int>>(
    context: context,
    builder: (context) => const _BulkTagPickerDialog(),
  );
}

class _BulkTagPickerDialog extends ConsumerStatefulWidget {
  const _BulkTagPickerDialog();

  @override
  ConsumerState<_BulkTagPickerDialog> createState() =>
      _BulkTagPickerDialogState();
}

class _BulkTagPickerDialogState extends ConsumerState<_BulkTagPickerDialog> {
  final Set<int> _selected = {};
  final _newTagController = TextEditingController();
  bool _adding = false;

  @override
  void dispose() {
    _newTagController.dispose();
    super.dispose();
  }

  Future<void> _addTag() async {
    if (_adding) {
      return;
    }
    final name = _newTagController.text.trim();
    if (name.isEmpty) {
      return;
    }
    if (name.length > 60) {
      if (mounted) {
        showAppSnack(
          context,
          context.tr('Use no máximo 60 caracteres.'),
          error: true,
        );
      }
      return;
    }
    setState(() => _adding = true);
    final Tag tag;
    try {
      tag = await ref.read(databaseProvider).ensureTag(name);
    } catch (_) {
      if (mounted) {
        setState(() => _adding = false);
        showAppSnack(
          context,
          context.tr('Não foi possível criar a tag.'),
          error: true,
        );
      }
      return;
    }
    if (!mounted) {
      return;
    }
    setState(() {
      _adding = false;
      _selected.add(tag.id);
      _newTagController.clear();
    });
  }

  @override
  Widget build(BuildContext context) {
    final tags = ref.watch(tagsProvider).value ?? const <Tag>[];
    return AlertDialog(
      title: Text(context.tr('Adicionar tags às notas')),
      content: SizedBox(
        width: 420,
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            if (tags.isEmpty)
              Text(context.tr('Nenhuma tag ainda. Crie a primeira abaixo.'))
            else
              ConstrainedBox(
                constraints: const BoxConstraints(maxHeight: 260),
                child: SingleChildScrollView(
                  child: Wrap(
                    spacing: 8,
                    runSpacing: 8,
                    children: [
                      for (final tag in tags)
                        FilterChip(
                          label: Text('# ${tag.name}'),
                          selected: _selected.contains(tag.id),
                          onSelected: (selected) {
                            setState(() {
                              if (selected) {
                                _selected.add(tag.id);
                              } else {
                                _selected.remove(tag.id);
                              }
                            });
                          },
                        ),
                    ],
                  ),
                ),
              ),
            const SizedBox(height: 16),
            Row(
              children: [
                Expanded(
                  child: TextField(
                    controller: _newTagController,
                    enabled: !_adding,
                    maxLength: 60,
                    decoration: InputDecoration(
                      labelText: context.tr('Criar tag'),
                      isDense: true,
                    ),
                    onSubmitted: _adding ? null : (_) => _addTag(),
                  ),
                ),
                const SizedBox(width: 8),
                IconButton(
                  onPressed: _adding ? null : _addTag,
                  tooltip: context.tr('Adicionar tag'),
                  icon: const Icon(Icons.add),
                ),
              ],
            ),
          ],
        ),
      ),
      actions: [
        TextButton(
          onPressed: () => Navigator.of(context).pop(),
          child: Text(context.tr('Cancelar')),
        ),
        FilledButton(
          onPressed: _selected.isEmpty
              ? null
              : () => Navigator.of(context).pop({..._selected}),
          child: Text(context.tr('Adicionar')),
        ),
      ],
    );
  }
}

class _TagPickerDialog extends ConsumerStatefulWidget {
  const _TagPickerDialog({required this.noteId, required this.initialTagIds});

  final int noteId;
  final Set<int> initialTagIds;

  @override
  ConsumerState<_TagPickerDialog> createState() => _TagPickerDialogState();
}

class _TagPickerDialogState extends ConsumerState<_TagPickerDialog> {
  late Set<int> _selected;
  final _newTagController = TextEditingController();
  bool _saving = false;
  bool _adding = false;

  @override
  void initState() {
    super.initState();
    _selected = {...widget.initialTagIds};
  }

  @override
  void dispose() {
    _newTagController.dispose();
    super.dispose();
  }

  Future<void> _addTag() async {
    if (_adding || _saving) {
      return;
    }
    final name = _newTagController.text.trim();
    if (name.isEmpty) {
      return;
    }
    if (name.length > 60) {
      if (mounted) {
        showAppSnack(
          context,
          context.tr('Use no máximo 60 caracteres.'),
          error: true,
        );
      }
      return;
    }
    setState(() => _adding = true);
    final Tag tag;
    try {
      tag = await ref.read(databaseProvider).ensureTag(name);
    } catch (_) {
      if (mounted) {
        setState(() => _adding = false);
        showAppSnack(
          context,
          context.tr('Não foi possível criar a tag.'),
          error: true,
        );
      }
      return;
    }
    if (!mounted) {
      return;
    }
    setState(() {
      _adding = false;
      _selected.add(tag.id);
      _newTagController.clear();
    });
  }

  Future<void> _apply() async {
    if (_saving || _adding) {
      return;
    }
    setState(() => _saving = true);
    try {
      await ref
          .read(databaseProvider)
          .setNoteTags(widget.noteId, _selected.toList());
    } catch (_) {
      // Reset _saving so the dialog is not permanently disabled.
      if (mounted) {
        setState(() => _saving = false);
        showAppSnack(
          context,
          context.tr('Não foi possível salvar as tags.'),
          error: true,
        );
      }
      return;
    }
    if (mounted) {
      Navigator.of(context).pop();
    }
  }

  @override
  Widget build(BuildContext context) {
    final tags = ref.watch(tagsProvider).value ?? const <Tag>[];
    return AlertDialog(
      title: Text(context.tr('Tags da nota')),
      content: SizedBox(
        width: 420,
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            if (tags.isEmpty)
              Text(context.tr('Nenhuma tag ainda. Crie a primeira abaixo.'))
            else
              ConstrainedBox(
                constraints: const BoxConstraints(maxHeight: 260),
                child: SingleChildScrollView(
                  child: Wrap(
                    spacing: 8,
                    runSpacing: 8,
                    children: [
                      for (final tag in tags)
                        FilterChip(
                          label: Text('# ${tag.name}'),
                          selected: _selected.contains(tag.id),
                          onSelected: (selected) {
                            setState(() {
                              if (selected) {
                                _selected.add(tag.id);
                              } else {
                                _selected.remove(tag.id);
                              }
                            });
                          },
                        ),
                    ],
                  ),
                ),
              ),
            const SizedBox(height: 16),
            Row(
              children: [
                Expanded(
                  child: TextField(
                    controller: _newTagController,
                    enabled: !_saving && !_adding,
                    maxLength: 60,
                    decoration: InputDecoration(
                      labelText: context.tr('Criar tag'),
                      isDense: true,
                    ),
                    onSubmitted: _saving || _adding ? null : (_) => _addTag(),
                  ),
                ),
                const SizedBox(width: 8),
                IconButton(
                  onPressed: _saving || _adding ? null : _addTag,
                  tooltip: context.tr('Adicionar tag'),
                  icon: const Icon(Icons.add),
                ),
              ],
            ),
          ],
        ),
      ),
      actions: [
        TextButton(
          onPressed: _saving ? null : () => Navigator.of(context).pop(),
          child: Text(context.tr('Cancelar')),
        ),
        FilledButton(
          onPressed: _saving || _adding ? null : _apply,
          child: _saving
              ? const SizedBox(
                  width: 18,
                  height: 18,
                  child: CircularProgressIndicator(strokeWidth: 2),
                )
              : Text(context.tr('Aplicar')),
        ),
      ],
    );
  }
}
