import 'package:file_saver/file_saver.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../core/app_theme.dart';
import '../../core/app_config.dart';
import '../../core/formatting.dart';
import '../../data/app_database.dart';
import '../../l10n/app_strings.dart';
import '../../providers.dart';
import '../../security/vault_controller.dart';
import '../../services/service_providers.dart';
import '../../widgets/dialogs.dart';
import '../notes/notes_providers.dart';

Future<void> showSelectiveExportDialog(
  BuildContext context,
  WidgetRef ref, {
  Set<int> selectedNoteIds = const <int>{},
  int? initialNotebookId,
}) {
  return showDialog<void>(
    context: context,
    builder: (context) => _SelectiveExportDialog(
      selectedNoteIds: selectedNoteIds,
      initialNotebookId: initialNotebookId,
    ),
  );
}

class _SelectiveExportDialog extends ConsumerStatefulWidget {
  const _SelectiveExportDialog({
    required this.selectedNoteIds,
    required this.initialNotebookId,
  });

  final Set<int> selectedNoteIds;
  final int? initialNotebookId;

  @override
  ConsumerState<_SelectiveExportDialog> createState() =>
      _SelectiveExportDialogState();
}

class _SelectiveExportDialogState
    extends ConsumerState<_SelectiveExportDialog> {
  late int _scope;
  bool _fnec = true;
  bool _zip = false;
  bool _markdown = true;
  bool _html = true;
  bool _attachments = true;
  bool _busy = false;
  String? _error;

  @override
  void initState() {
    super.initState();
    if (widget.selectedNoteIds.isNotEmpty) {
      _scope = -1;
    } else if (widget.initialNotebookId != null) {
      _scope = widget.initialNotebookId!;
    } else {
      _scope = 0;
    }
  }

  Future<List<int>> _selectedIds() async {
    if (_scope == -1) {
      return widget.selectedNoteIds.toList();
    }
    final database = ref.read(databaseProvider);
    if (_scope == 0) {
      final notes = await database.watchNotes(trashed: false).first;
      return notes.map((note) => note.id).toList();
    }
    final notes = await database
        .watchNotes(notebookId: _scope, trashed: false)
        .first;
    return notes.map((note) => note.id).toList();
  }

  Future<void> _export() async {
    // Guard at entry: the first await happens before _busy was set, so a
    // double-tap (or dismissing during the await) could double-submit or
    // call setState on a disposed dialog.
    if (_busy) {
      return;
    }
    setState(() {
      _busy = true;
      _error = null;
    });
    try {
      final ids = await _selectedIds();
      if (!mounted) {
        return;
      }
      if (ids.isEmpty) {
        setState(() => _error = context.tr('Nenhuma nota para exportar.'));
        return;
      }
      final session = ref.read(vaultControllerProvider).session;
      if (_fnec && session == null) {
        setState(() => _error = context.tr('Desbloqueie o cofre primeiro.'));
        return;
      }
      final service = ref.read(selectiveExportServiceProvider);
      final stamp = timestampForFile(DateTime.now());
      if (_fnec) {
        final bytes = await service.exportFnec(session: session!, noteIds: ids);
        final saved = await FileSaver.instance.saveAs(
          name: '${AppConfig.backupFilePrefix}-selecao-$stamp',
          bytes: bytes,
          fileExtension: 'fnec',
          mimeType: MimeType.custom,
          customMimeType: 'application/octet-stream',
        );
        if (mounted && saved != null && saved.isNotEmpty) {
          showAppSnack(context, context.tr('Exportação .fnec concluída.'));
        }
      } else if (_zip) {
        final bytes = await service.exportZip(
          noteIds: ids,
          includeMarkdown: _markdown,
          includeHtml: _html,
          includeAttachments: _attachments,
        );
        final saved = await FileSaver.instance.saveAs(
          name: '${AppConfig.backupFilePrefix}-seletivo-$stamp',
          bytes: bytes,
          fileExtension: 'zip',
          mimeType: MimeType.custom,
          customMimeType: 'application/zip',
        );
        if (mounted && saved != null && saved.isNotEmpty) {
          showAppSnack(context, context.tr('Exportação ZIP concluída.'));
        }
      }
      if (mounted) {
        Navigator.of(context).pop();
      }
    } catch (error) {
      if (mounted) {
        setState(() {
          _error = context.tr(
            'Não foi possível exportar: {error}',
            args: {'error': error},
          );
        });
      }
    } finally {
      if (mounted) {
        setState(() => _busy = false);
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    final palette = context.palette;
    final notebooks = ref.watch(notebooksProvider).value ?? const <Notebook>[];
    return AlertDialog(
      title: Text(context.tr('Exportar notas')),
      content: SizedBox(
        width: 460,
        child: SingleChildScrollView(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Text(
                context.tr(
                  'Exporte apenas as notas escolhidas sem incluir o cofre inteiro.',
                ),
                style: context.texts.bodySmall?.copyWith(
                  color: palette.inkMuted,
                  height: 1.45,
                ),
              ),
              const SizedBox(height: 14),
              DropdownButtonFormField<int>(
                initialValue: _scope,
                decoration: InputDecoration(
                  labelText: context.tr('Notas a exportar'),
                ),
                items: [
                  if (widget.selectedNoteIds.isNotEmpty)
                    DropdownMenuItem(
                      value: -1,
                      child: Text(
                        context.tr(
                          'Notas selecionadas ({count})',
                          args: {'count': widget.selectedNoteIds.length},
                        ),
                      ),
                    ),
                  DropdownMenuItem(
                    value: 0,
                    child: Text(context.tr('Todas as notas ativas')),
                  ),
                  for (final notebook in notebooks)
                    DropdownMenuItem(
                      value: notebook.id,
                      child: Text(notebook.name),
                    ),
                ],
                onChanged: (value) {
                  if (_busy) {
                    return;
                  }
                  setState(() => _scope = value ?? 0);
                },
              ),
              const SizedBox(height: 14),
              RadioGroup<int>(
                groupValue: _fnec ? 0 : 1,
                onChanged: (value) {
                  if (_busy) {
                    return;
                  }
                  setState(() {
                    _fnec = value == 0;
                    _zip = value == 1;
                  });
                },
                child: Column(
                  children: [
                    RadioListTile<int>(
                      value: 0,
                      contentPadding: EdgeInsets.zero,
                      title: Text(context.tr('Backup seletivo (.fnec)')),
                      subtitle: Text(
                        context.tr(
                          'Criptografado, contém só as notas escolhidas.',
                        ),
                      ),
                    ),
                    RadioListTile<int>(
                      value: 1,
                      contentPadding: EdgeInsets.zero,
                      title: Text(context.tr('ZIP portátil')),
                      subtitle: Text(
                        context.tr('Markdown/HTML e anexos, sem criptografia.'),
                      ),
                    ),
                  ],
                ),
              ),
              if (_zip) ...[
                const SizedBox(height: 4),
                Wrap(
                  spacing: 6,
                  runSpacing: 6,
                  children: [
                    FilterChip(
                      label: Text(context.tr('Markdown')),
                      selected: _markdown,
                      onSelected: _busy
                          ? null
                          : (value) => setState(() => _markdown = value),
                    ),
                    FilterChip(
                      label: Text(context.tr('HTML')),
                      selected: _html,
                      onSelected: _busy
                          ? null
                          : (value) => setState(() => _html = value),
                    ),
                    FilterChip(
                      label: Text(context.tr('Anexos')),
                      selected: _attachments,
                      onSelected: _busy
                          ? null
                          : (value) => setState(() => _attachments = value),
                    ),
                  ],
                ),
              ],
              if (_error != null) ...[
                const SizedBox(height: 12),
                Text(
                  _error!,
                  style: TextStyle(
                    color: Theme.of(context).colorScheme.error,
                    height: 1.4,
                  ),
                ),
              ],
            ],
          ),
        ),
      ),
      actions: [
        TextButton(
          onPressed: _busy ? null : () => Navigator.of(context).pop(),
          child: Text(context.tr('Cancelar')),
        ),
        FilledButton.icon(
          onPressed: _busy ? null : _export,
          icon: _busy
              ? const SizedBox(
                  width: 16,
                  height: 16,
                  child: CircularProgressIndicator(strokeWidth: 2),
                )
              : const Icon(Icons.download_outlined, size: 18),
          label: Text(context.tr('Exportar')),
        ),
      ],
    );
  }
}
