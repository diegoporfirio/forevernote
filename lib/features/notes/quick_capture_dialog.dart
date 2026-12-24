import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';

import '../../core/app_theme.dart';
import '../../l10n/app_strings.dart';
import '../../services/service_providers.dart';
import '../home/home_providers.dart';
import 'notes_providers.dart';

Future<void> showQuickCaptureDialog(BuildContext context, WidgetRef ref) {
  return showDialog<void>(
    context: context,
    builder: (context) => const _QuickCaptureDialog(),
  );
}

class _QuickCaptureDialog extends ConsumerStatefulWidget {
  const _QuickCaptureDialog();

  @override
  ConsumerState<_QuickCaptureDialog> createState() =>
      _QuickCaptureDialogState();
}

class _QuickCaptureDialogState extends ConsumerState<_QuickCaptureDialog> {
  final _title = TextEditingController();
  final _text = TextEditingController();
  int _notebookId = -1;
  bool _busy = false;
  String? _error;

  @override
  void initState() {
    super.initState();
    final filter = ref.read(notesFilterProvider);
    _notebookId = filter.notebookId ?? -1;
  }

  @override
  void dispose() {
    _title.dispose();
    _text.dispose();
    super.dispose();
  }

  Future<void> _save() async {
    if (_busy) {
      return;
    }
    if (_text.text.trim().isEmpty) {
      setState(() => _error = context.tr('Digite ou cole um texto.'));
      return;
    }
    setState(() {
      _busy = true;
      _error = null;
    });
    try {
      final id = await ref
          .read(quickCaptureServiceProvider)
          .capture(
            text: _text.text,
            title: _title.text,
            notebookId: _notebookId == -1 ? null : _notebookId,
          );
      if (!mounted) {
        return;
      }
      final wide = MediaQuery.sizeOf(context).width >= 760;
      final router = wide ? null : GoRouter.of(context);
      ref.read(homeVisibleProvider.notifier).hideHome();
      ref.read(selectedNoteIdProvider.notifier).select(id);
      Navigator.of(context).pop();
      if (router != null) {
        unawaited(router.push('/note/$id'));
      }
    } catch (error) {
      if (mounted) {
        setState(() {
          _busy = false;
          _error = context.tr(
            'Não foi possível capturar: {error}',
            args: {'error': error},
          );
        });
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    final palette = context.palette;
    final notebooks = ref.watch(notebooksProvider).value ?? const [];
    return PopScope(
      canPop: !_busy,
      child: AlertDialog(
        title: Text(context.tr('Captura rápida')),
        content: SizedBox(
          width: 520,
          child: SingleChildScrollView(
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                Text(
                  context.tr(
                    'Cole texto ou um link. Links do navegador podem vir da extensão ou de compartilhamento.',
                  ),
                  style: context.texts.bodySmall?.copyWith(
                    color: palette.inkMuted,
                    height: 1.45,
                  ),
                ),
                const SizedBox(height: 12),
                TextField(
                  key: const ValueKey('quick-capture-title'),
                  controller: _title,
                  enabled: !_busy,
                  maxLength: 120,
                  decoration: InputDecoration(
                    labelText: context.tr('Título (opcional)'),
                    isDense: true,
                  ),
                ),
                const SizedBox(height: 8),
                TextField(
                  key: const ValueKey('quick-capture-text'),
                  controller: _text,
                  enabled: !_busy,
                  autofocus: true,
                  maxLines: 6,
                  minLines: 3,
                  decoration: InputDecoration(
                    labelText: context.tr('Texto ou URL'),
                    isDense: true,
                  ),
                ),
                const SizedBox(height: 10),
                DropdownButtonFormField<int>(
                  initialValue: _notebookId,
                  decoration: InputDecoration(
                    labelText: context.tr('Caderno de destino'),
                  ),
                  items: [
                    DropdownMenuItem(
                      value: -1,
                      child: Text(context.tr('Sem caderno')),
                    ),
                    for (final notebook in notebooks)
                      DropdownMenuItem(
                        value: notebook.id,
                        child: Text(notebook.name),
                      ),
                  ],
                  onChanged: _busy
                      ? null
                      : (value) => setState(() => _notebookId = value ?? -1),
                ),
                if (_error != null) ...[
                  const SizedBox(height: 10),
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
            onPressed: _busy ? null : _save,
            icon: _busy
                ? const SizedBox(
                    width: 16,
                    height: 16,
                    child: CircularProgressIndicator(strokeWidth: 2),
                  )
                : const Icon(Icons.bolt_outlined, size: 18),
            label: Text(context.tr('Capturar')),
          ),
        ],
      ),
    );
  }
}
