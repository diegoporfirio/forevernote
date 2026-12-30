import 'package:file_selector/file_selector.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';

import '../../core/app_theme.dart';
import '../../core/formatting.dart';
import '../../l10n/app_strings.dart';
import '../../providers.dart';
import '../../services/docx_service.dart';
import '../../services/enex_importer.dart';
import '../../widgets/dialogs.dart';

class ImportScreen extends ConsumerStatefulWidget {
  const ImportScreen({super.key});

  @override
  ConsumerState<ImportScreen> createState() => _ImportScreenState();
}

class _ImportScreenState extends ConsumerState<ImportScreen> {
  /// Markdown/HTML files are parsed fully in memory, so cap them well
  /// below the ENEX limit (which holds a whole XML tree plus blobs).
  static const int _maxTextImportBytes = 50 * 1024 * 1024;

  late final TextEditingController _notebookController;
  bool _importingEnex = false;
  bool _importingMarkdown = false;
  bool _importingHtml = false;
  bool _importingWord = false;
  int _progress = 0;
  int _total = 0;
  String? _error;
  EnexImportResult? _result;
  int _markdownNotebookId = -1;
  int _htmlNotebookId = -1;
  int _wordNotebookId = -1;

  @override
  void initState() {
    super.initState();
    _notebookController = TextEditingController(
      text: AppStrings.tr('Importadas'),
    );
  }

  @override
  void dispose() {
    _notebookController.dispose();
    super.dispose();
  }

  Future<void> _importEnex() async {
    final group = XTypeGroup(
      label: AppStrings.tr('Evernote'),
      extensions: ['enex'],
      mimeTypes: ['application/xml', 'text/xml'],
    );
    final file = await openFile(acceptedTypeGroups: [group]);
    if (file == null || !mounted) {
      return;
    }
    final notebookName = _notebookController.text.trim();
    if (notebookName.isEmpty) {
      setState(
        () => _error = AppStrings.tr('Informe o nome do caderno de destino.'),
      );
      return;
    }
    setState(() {
      _importingEnex = true;
      _error = null;
      _result = null;
      _progress = 0;
      _total = 0;
    });
    final operation = ref.read(operationInProgressProvider.notifier);
    operation.set(true);
    try {
      final length = await file.length();
      if (length > EnexImporter.defaultMaxFileBytes) {
        throw FormatException(
          AppStrings.tr(
            'Arquivo .enex muito grande (limite de {size} bytes).',
            args: {'size': EnexImporter.defaultMaxFileBytes},
          ),
        );
      }
      final content = await file.readAsString();
      final result = await ref
          .read(enexImporterProvider)
          .import(
            xmlContent: content,
            notebookName: notebookName,
            onProgress: (current, total) {
              if (mounted) {
                setState(() {
                  _progress = current;
                  _total = total;
                });
              }
            },
          );
      if (!mounted) {
        return;
      }
      setState(() => _result = result);
      final database = ref.read(databaseProvider);
      final notebooks = await database.allNotebooks();
      final notebook = notebooks
          .where((item) => item.name == result.notebookName)
          .toList();
      if (notebook.isNotEmpty) {
        ref
            .read(notesFilterProvider.notifier)
            .selectNotebook(notebook.first.id);
      }
      if (mounted) {
        showAppSnack(
          context,
          context.tr(
            '{count} nota(s) importada(s) de "{notebook}".',
            args: {
              'count': result.notesImported,
              'notebook': result.notebookName,
            },
          ),
        );
      }
    } on FormatException catch (error) {
      if (mounted) {
        setState(() => _error = error.message);
      }
    } catch (error) {
      if (mounted) {
        setState(
          () => _error = AppStrings.tr(
            'Não foi possível importar: {error}',
            args: {'error': error},
          ),
        );
      }
    } finally {
      operation.set(false);
      if (mounted) {
        setState(() => _importingEnex = false);
      }
    }
  }

  Future<void> _importMarkdown() async {
    final group = XTypeGroup(
      label: AppStrings.tr('Markdown'),
      extensions: ['md', 'markdown', 'txt'],
      mimeTypes: ['text/markdown', 'text/plain'],
    );
    final file = await openFile(acceptedTypeGroups: [group]);
    if (file == null || !mounted) {
      return;
    }
    setState(() {
      _importingMarkdown = true;
      _error = null;
    });
    try {
      final length = await file.length();
      if (length > _maxTextImportBytes) {
        throw FormatException(
          AppStrings.tr(
            'Arquivo muito grande (limite de {size} bytes).',
            args: {'size': _maxTextImportBytes},
          ),
        );
      }
      final content = await file.readAsString();
      final delta = ref.read(markdownServiceProvider).importMarkdown(content);
      final database = ref.read(databaseProvider);
      final title = fileStem(file.name).trim();
      final id = await database.createNote(
        notebookId: _markdownNotebookId == -1 ? null : _markdownNotebookId,
        title: title.isEmpty ? AppStrings.tr('Nota importada') : title,
        content: delta,
      );
      if (mounted) {
        ref.read(selectedNoteIdProvider.notifier).select(id);
        showAppSnack(context, context.tr('Markdown importado.'));
      }
    } catch (error) {
      if (mounted) {
        setState(
          () => _error = AppStrings.tr(
            'Não foi possível importar o Markdown: {error}',
            args: {'error': error},
          ),
        );
      }
    } finally {
      if (mounted) {
        setState(() => _importingMarkdown = false);
      }
    }
  }

  Future<void> _importHtml() async {
    final group = XTypeGroup(
      label: AppStrings.tr('HTML'),
      extensions: ['html', 'htm'],
      mimeTypes: ['text/html'],
    );
    final file = await openFile(acceptedTypeGroups: [group]);
    if (file == null || !mounted) {
      return;
    }
    setState(() {
      _importingHtml = true;
      _error = null;
    });
    try {
      final length = await file.length();
      if (length > _maxTextImportBytes) {
        throw FormatException(
          AppStrings.tr(
            'Arquivo muito grande (limite de {size} bytes).',
            args: {'size': _maxTextImportBytes},
          ),
        );
      }
      final content = await file.readAsString();
      final delta = ref.read(htmlServiceProvider).importHtml(content);
      final database = ref.read(databaseProvider);
      final title = fileStem(file.name).trim();
      final id = await database.createNote(
        notebookId: _htmlNotebookId == -1 ? null : _htmlNotebookId,
        title: title.isEmpty ? AppStrings.tr('Nota importada') : title,
        content: delta,
      );
      if (mounted) {
        ref.read(selectedNoteIdProvider.notifier).select(id);
        showAppSnack(context, context.tr('HTML importado.'));
      }
    } catch (error) {
      if (mounted) {
        setState(
          () => _error = AppStrings.tr(
            'Não foi possível importar o HTML: {error}',
            args: {'error': error},
          ),
        );
      }
    } finally {
      if (mounted) {
        setState(() => _importingHtml = false);
      }
    }
  }

  Future<void> _importWord() async {
    final group = XTypeGroup(
      label: AppStrings.tr('Word'),
      extensions: ['docx'],
      mimeTypes: [DocxService.docxMimeType],
    );
    final file = await openFile(acceptedTypeGroups: [group]);
    if (file == null || !mounted) {
      return;
    }
    setState(() {
      _importingWord = true;
      _error = null;
    });
    try {
      final length = await file.length();
      if (length > DocxService.defaultMaxFileBytes) {
        throw FormatException(
          AppStrings.tr(
            'Arquivo muito grande (limite de {size} bytes).',
            args: {'size': DocxService.defaultMaxFileBytes},
          ),
        );
      }
      final bytes = await file.readAsBytes();
      final delta = ref.read(docxServiceProvider).importDocx(bytes);
      final database = ref.read(databaseProvider);
      final title = fileStem(file.name).trim();
      final id = await database.createNote(
        notebookId: _wordNotebookId == -1 ? null : _wordNotebookId,
        title: title.isEmpty ? AppStrings.tr('Nota importada') : title,
        content: delta,
      );
      if (mounted) {
        ref.read(selectedNoteIdProvider.notifier).select(id);
        showAppSnack(context, context.tr('Word importado.'));
      }
    } catch (error) {
      if (mounted) {
        setState(
          () => _error = AppStrings.tr(
            'Não foi possível importar o Word: {error}',
            args: {'error': error},
          ),
        );
      }
    } finally {
      if (mounted) {
        setState(() => _importingWord = false);
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    final palette = context.palette;
    final notebooks = ref.watch(notebooksProvider).value ?? const [];
    final busy =
        _importingEnex ||
        _importingMarkdown ||
        _importingHtml ||
        _importingWord;

    return Scaffold(
      appBar: AppBar(
        leading: IconButton(
          icon: const Icon(Icons.arrow_back),
          onPressed: () {
            if (context.canPop()) {
              context.pop();
            } else {
              context.go('/');
            }
          },
          tooltip: context.tr('Voltar'),
        ),
        title: Text(
          context.tr('Importar notas'),
          style: context.texts.titleLarge?.copyWith(fontSize: 20),
        ),
      ),
      body: SafeArea(
        child: Center(
          child: ConstrainedBox(
            constraints: const BoxConstraints(maxWidth: 760),
            child: ListView(
              padding: const EdgeInsets.fromLTRB(24, 8, 24, 40),
              children: [
                Text(
                  context.tr('Traga suas notas para o ForeverNote'),
                  style: context.texts.displaySmall?.copyWith(
                    fontFamily: 'Lora',
                    fontSize: 31,
                    letterSpacing: -0.6,
                  ),
                ),
                const SizedBox(height: 6),
                Text(
                  context.tr(
                    'Nada é enviado para a internet: a conversão acontece neste aparelho.',
                  ),
                  style: context.texts.bodyMedium?.copyWith(
                    color: palette.inkMuted,
                  ),
                ),
                if (_error != null) ...[
                  const SizedBox(height: 16),
                  _ImportError(message: _error!),
                ],
                const SizedBox(height: 22),
                _ImportCard(
                  title: context.tr('Evernote (.enex)'),
                  icon: Icons.import_contacts_outlined,
                  description: context.tr(
                    'Cada arquivo .enex vira um caderno. Títulos, tags, datas, imagens e anexos são preservados. Blocos criptografados do Evernote não podem ser lidos.',
                  ),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    children: [
                      TextField(
                        controller: _notebookController,
                        enabled: !busy,
                        decoration: InputDecoration(
                          labelText: context.tr('Nome do caderno de destino'),
                        ),
                      ),
                      const SizedBox(height: 14),
                      if (_importingEnex) ...[
                        LinearProgressIndicator(
                          minHeight: 4,
                          value: _total == 0 ? null : _progress / _total,
                        ),
                        const SizedBox(height: 8),
                        Text(
                          _total == 0
                              ? context.tr('Lendo arquivo…')
                              : context.tr(
                                  'Importando {current} de {total} notas…',
                                  args: {'current': _progress, 'total': _total},
                                ),
                          style: context.texts.bodySmall?.copyWith(
                            color: palette.inkMuted,
                          ),
                        ),
                        const SizedBox(height: 10),
                      ],
                      Align(
                        alignment: Alignment.centerLeft,
                        child: FilledButton.icon(
                          onPressed: busy ? null : _importEnex,
                          icon: const Icon(Icons.file_open_outlined, size: 18),
                          label: Text(
                            _importingEnex
                                ? context.tr('Importando…')
                                : context.tr('Escolher .enex'),
                          ),
                        ),
                      ),
                      if (_result != null) ...[
                        const SizedBox(height: 14),
                        Container(
                          padding: const EdgeInsets.all(12),
                          decoration: BoxDecoration(
                            color: palette.highlight,
                            borderRadius: BorderRadius.circular(12),
                          ),
                          child: Column(
                            mainAxisSize: MainAxisSize.min,
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: [
                              Text(
                                context.tr(
                                  '{notes} nota(s) e {attachments} anexo(s) importados para "{notebook}".',
                                  args: {
                                    'notes': _result!.notesImported,
                                    'attachments': _result!.attachmentsImported,
                                    'notebook': _result!.notebookName,
                                  },
                                ),
                                style: context.texts.bodySmall?.copyWith(
                                  height: 1.45,
                                ),
                              ),
                              if (_result!.errors.isNotEmpty ||
                                  _result!.duplicatesSkipped > 0 ||
                                  _result!.skippedResources > 0 ||
                                  _result!.truncatedNames > 0) ...[
                                const SizedBox(height: 8),
                                Text(
                                  context.tr(
                                    '{errors} nota(s) não importada(s); {dups} duplicada(s) ignorada(s); {skipped} recurso(s) inválido(s); {truncated} nome(s) truncado(s).',
                                    args: {
                                      'errors': _result!.errors.length,
                                      'dups': _result!.duplicatesSkipped,
                                      'skipped': _result!.skippedResources,
                                      'truncated': _result!.truncatedNames,
                                    },
                                  ),
                                  style: context.texts.bodySmall?.copyWith(
                                    color: palette.inkMuted,
                                    height: 1.45,
                                  ),
                                ),
                              ],
                            ],
                          ),
                        ),
                      ],
                    ],
                  ),
                ),
                const SizedBox(height: 20),
                _ImportCard(
                  title: context.tr('Markdown (.md)'),
                  icon: Icons.description_outlined,
                  description: context.tr(
                    'Importa um arquivo Markdown como uma nota rica. Cabeçalhos, listas, links, citações e blocos de código são convertidos.',
                  ),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    children: [
                      DropdownButtonFormField<int>(
                        initialValue: _markdownNotebookId,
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
                        onChanged: busy
                            ? null
                            : (value) => setState(
                                () => _markdownNotebookId = value ?? -1,
                              ),
                      ),
                      const SizedBox(height: 14),
                      Align(
                        alignment: Alignment.centerLeft,
                        child: OutlinedButton.icon(
                          onPressed: busy ? null : _importMarkdown,
                          icon: const Icon(Icons.file_open_outlined, size: 18),
                          label: Text(
                            _importingMarkdown
                                ? context.tr('Importando…')
                                : context.tr('Escolher .md'),
                          ),
                        ),
                      ),
                    ],
                  ),
                ),
                const SizedBox(height: 20),
                _ImportCard(
                  title: context.tr('HTML (.html)'),
                  icon: Icons.code_outlined,
                  description: context.tr(
                    'Importa uma página ou documento HTML como nota rica. Títulos, negrito, listas, links e imagens são convertidos.',
                  ),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    children: [
                      DropdownButtonFormField<int>(
                        initialValue: _htmlNotebookId,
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
                        onChanged: busy
                            ? null
                            : (value) =>
                                  setState(() => _htmlNotebookId = value ?? -1),
                      ),
                      const SizedBox(height: 14),
                      Align(
                        alignment: Alignment.centerLeft,
                        child: OutlinedButton.icon(
                          onPressed: busy ? null : _importHtml,
                          icon: const Icon(Icons.file_open_outlined, size: 18),
                          label: Text(
                            _importingHtml
                                ? context.tr('Importando…')
                                : context.tr('Escolher .html'),
                          ),
                        ),
                      ),
                    ],
                  ),
                ),
                const SizedBox(height: 20),
                _ImportCard(
                  title: context.tr('Word (.docx)'),
                  icon: Icons.article_outlined,
                  description: context.tr(
                    'Importa um documento do Word como nota rica. Títulos, negrito, itálico, listas, tabelas, links e imagens são convertidos.',
                  ),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    children: [
                      DropdownButtonFormField<int>(
                        initialValue: _wordNotebookId,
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
                        onChanged: busy
                            ? null
                            : (value) =>
                                  setState(() => _wordNotebookId = value ?? -1),
                      ),
                      const SizedBox(height: 14),
                      Align(
                        alignment: Alignment.centerLeft,
                        child: OutlinedButton.icon(
                          onPressed: busy ? null : _importWord,
                          icon: const Icon(Icons.file_open_outlined, size: 18),
                          label: Text(
                            _importingWord
                                ? context.tr('Importando…')
                                : context.tr('Escolher .docx'),
                          ),
                        ),
                      ),
                    ],
                  ),
                ),
                const SizedBox(height: 18),
                Text(
                  context.tr(
                    'Depois de importar, os itens aparecem no caderno escolhido. Você pode mover, editar e excluir como qualquer outra nota.',
                  ),
                  style: context.texts.bodySmall?.copyWith(
                    color: palette.inkMuted,
                    height: 1.5,
                  ),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}

class _ImportCard extends StatelessWidget {
  const _ImportCard({
    required this.title,
    required this.icon,
    required this.description,
    required this.child,
  });

  final String title;
  final IconData icon;
  final String description;
  final Widget child;

  @override
  Widget build(BuildContext context) {
    final palette = context.palette;
    return Container(
      padding: const EdgeInsets.all(20),
      decoration: BoxDecoration(
        color: palette.surface,
        borderRadius: BorderRadius.circular(20),
        border: Border.all(color: palette.divider),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Container(
                width: 38,
                height: 38,
                decoration: BoxDecoration(
                  color: palette.surfaceMuted,
                  borderRadius: BorderRadius.circular(11),
                  border: Border.all(color: palette.divider),
                ),
                child: Icon(icon, size: 19, color: palette.inkMuted),
              ),
              const SizedBox(width: 12),
              Text(title, style: context.texts.titleMedium),
            ],
          ),
          const SizedBox(height: 10),
          Text(
            description,
            style: context.texts.bodySmall?.copyWith(
              color: palette.inkMuted,
              height: 1.5,
            ),
          ),
          const SizedBox(height: 16),
          child,
        ],
      ),
    );
  }
}

class _ImportError extends StatelessWidget {
  const _ImportError({required this.message});

  final String message;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    return Container(
      padding: const EdgeInsets.all(12),
      decoration: BoxDecoration(
        color: scheme.errorContainer.withValues(alpha: 0.45),
        borderRadius: BorderRadius.circular(12),
        border: Border.all(color: scheme.error.withValues(alpha: 0.3)),
      ),
      child: Row(
        children: [
          Icon(Icons.error_outline, size: 17, color: scheme.error),
          const SizedBox(width: 8),
          Expanded(
            child: Text(
              message,
              style: context.texts.bodySmall?.copyWith(
                color: scheme.onErrorContainer,
              ),
            ),
          ),
        ],
      ),
    );
  }
}
