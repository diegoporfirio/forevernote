import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../core/app_theme.dart';
import '../../l10n/app_strings.dart';
import '../../providers.dart';
import '../../services/web_clipper_service.dart';
import '../../widgets/dialogs.dart';

Future<void> showWebClipDialog(BuildContext context, WidgetRef ref) async {
  await showDialog<void>(
    context: context,
    builder: (context) => const _WebClipDialog(),
  );
}

class _WebClipDialog extends ConsumerStatefulWidget {
  const _WebClipDialog();

  @override
  ConsumerState<_WebClipDialog> createState() => _WebClipDialogState();
}

class _WebClipDialogState extends ConsumerState<_WebClipDialog> {
  final _url = TextEditingController();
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
    _url.dispose();
    super.dispose();
  }

  Future<void> _clip() async {
    if (_busy || !ref.read(webClipperServiceProvider).canClipExternalPages) {
      return;
    }
    final url = _url.text;
    final notebookId = _notebookId == -1 ? null : _notebookId;
    final clipper = ref.read(webClipperServiceProvider);
    final database = ref.read(databaseProvider);
    setState(() {
      _busy = true;
      _error = null;
    });
    try {
      final page = await clipper.clip(url);
      if (!mounted) {
        return;
      }
      final id = await database.createNote(
        notebookId: notebookId,
        title: page.title,
        content: page.deltaJson,
      );
      if (!mounted) {
        return;
      }
      ref.read(selectedNoteIdProvider.notifier).select(id);
      Navigator.of(context).pop();
      showAppSnack(
        context,
        AppStrings.tr('Página recortada: {title}', args: {'title': page.title}),
      );
    } on WebClipException catch (error) {
      if (mounted) {
        setState(() {
          _busy = false;
          _error = error.message;
        });
      }
    } catch (error) {
      if (mounted) {
        setState(() {
          _busy = false;
          _error = AppStrings.tr(
            'Não foi possível recortar a página: {error}',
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
    final canClip = ref.watch(webClipperServiceProvider).canClipExternalPages;
    return PopScope(
      canPop: !_busy,
      child: AlertDialog(
        title: Text(context.tr('Recortar página da web')),
        content: SizedBox(
          width: 520,
          child: SingleChildScrollView(
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                Text(
                  canClip
                      ? context.tr(
                          'A página é baixada agora e convertida em uma nota neste aparelho. O conteúdo original continua no site.',
                        )
                      : context.tr(
                          'No navegador, o recorte de páginas externas não é suportado por CORS/CSP. Use o app nativo ou uma extensão de navegador.',
                        ),
                  style: context.texts.bodySmall?.copyWith(
                    color: palette.inkMuted,
                    height: 1.45,
                  ),
                ),
                const SizedBox(height: 14),
                TextField(
                  controller: _url,
                  autofocus: true,
                  enabled: !_busy && canClip,
                  keyboardType: TextInputType.url,
                  decoration: InputDecoration(
                    labelText: context.tr('URL da página'),
                    hintText: 'https://exemplo.com/artigo',
                    prefixIcon: const Icon(Icons.link, size: 18),
                  ),
                  onSubmitted: (_) => canClip ? _clip() : null,
                ),
                const SizedBox(height: 12),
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
            onPressed: _busy || !canClip ? null : _clip,
            icon: _busy
                ? const SizedBox(
                    width: 16,
                    height: 16,
                    child: CircularProgressIndicator(strokeWidth: 2),
                  )
                : const Icon(Icons.download_outlined, size: 18),
            label: Text(
              _busy ? context.tr('Recortando…') : context.tr('Recortar'),
            ),
          ),
        ],
      ),
    );
  }
}
