import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter_quill/flutter_quill.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../core/app_theme.dart';
import '../../data/app_database.dart';
import '../../l10n/app_strings.dart';
import '../../providers.dart';
import 'attachment_embed.dart';
import 'encrypted_text_embed.dart';
import 'pdf_embed.dart';
import 'safe_image_embed.dart';
import 'table_embed.dart';
import 'youtube_embed.dart';

Future<bool?> showTemplateEditorDialog(
  BuildContext context,
  NoteTemplate template,
) {
  return showDialog<bool>(
    context: context,
    builder: (context) => _TemplateEditorDialog(template: template),
  );
}

class _TemplateEditorDialog extends ConsumerStatefulWidget {
  const _TemplateEditorDialog({required this.template});

  final NoteTemplate template;

  @override
  ConsumerState<_TemplateEditorDialog> createState() =>
      _TemplateEditorDialogState();
}

class _TemplateEditorDialogState extends ConsumerState<_TemplateEditorDialog> {
  late final TextEditingController _name;
  late final TextEditingController _title;
  late final QuillController _quill;
  final _focusNode = FocusNode();
  bool _saving = false;
  String? _error;

  @override
  void initState() {
    super.initState();
    _name = TextEditingController(text: widget.template.name);
    _title = TextEditingController(text: widget.template.title);
    _quill = QuillController(
      document: _documentFromContent(widget.template.content),
      selection: const TextSelection.collapsed(offset: 0),
    );
  }

  Document _documentFromContent(String content) {
    try {
      final decoded = jsonDecode(content);
      if (decoded is List) {
        return Document.fromJson(decoded.cast<dynamic>());
      }
    } catch (_) {
      // Invalid content: start empty.
    }
    return Document();
  }

  @override
  void dispose() {
    _name.dispose();
    _title.dispose();
    _quill.dispose();
    _focusNode.dispose();
    super.dispose();
  }

  Future<void> _save() async {
    final name = _name.text.trim();
    if (name.isEmpty) {
      setState(() => _error = context.tr('Informe um nome.'));
      return;
    }
    if (name.length > 80) {
      setState(() => _error = context.tr('Use no máximo 80 caracteres.'));
      return;
    }
    setState(() {
      _saving = true;
      _error = null;
    });
    try {
      final content = jsonEncode(_quill.document.toDelta().toJson());
      await ref
          .read(databaseProvider)
          .updateTemplate(
            widget.template.id,
            name: name,
            title: _title.text.trim(),
            content: content,
          );
      if (mounted) {
        Navigator.of(context).pop(true);
      }
    } catch (error) {
      if (mounted) {
        setState(() {
          _saving = false;
          _error = AppStrings.tr(
            'Não foi possível salvar o modelo: {error}',
            args: {'error': error},
          );
        });
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    final palette = context.palette;
    return AlertDialog(
      insetPadding: const EdgeInsets.all(16),
      title: Text(context.tr('Editar modelo')),
      content: ConstrainedBox(
        constraints: const BoxConstraints(maxWidth: 640, maxHeight: 420),
        // Scrollable so an inline error (or a short screen) can never
        // overflow the dialog; the editor itself has a fixed height.
        child: SingleChildScrollView(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              TextField(
                key: const ValueKey('template-editor-name'),
                controller: _name,
                maxLength: 80,
                enabled: !_saving,
                decoration: InputDecoration(
                  labelText: context.tr('Nome do modelo'),
                ),
              ),
              const SizedBox(height: 10),
              TextField(
                key: const ValueKey('template-editor-title'),
                controller: _title,
                enabled: !_saving,
                decoration: InputDecoration(labelText: context.tr('Título')),
              ),
              const SizedBox(height: 12),
              SizedBox(
                height: 220,
                child: Container(
                  decoration: BoxDecoration(
                    color: palette.surface,
                    borderRadius: BorderRadius.circular(12),
                    border: Border.all(color: palette.divider),
                  ),
                  clipBehavior: Clip.antiAlias,
                  child: Column(
                    children: [
                      QuillSimpleToolbar(
                        controller: _quill,
                        config: const QuillSimpleToolbarConfig(
                          showFontFamily: false,
                          showFontSize: false,
                          showSmallButton: false,
                          showColorButton: false,
                          showBackgroundColorButton: false,
                          showAlignmentButtons: false,
                          showDirection: false,
                          showSearchButton: false,
                          showSubscript: false,
                          showSuperscript: false,
                          showIndent: false,
                          showLink: false,
                          showDividers: false,
                        ),
                      ),
                      Divider(height: 1, color: palette.divider),
                      Expanded(
                        child: QuillEditor.basic(
                          controller: _quill,
                          focusNode: _focusNode,
                          config: QuillEditorConfig(
                            placeholder: context.tr('Conteúdo do modelo…'),
                            padding: const EdgeInsets.all(12),
                            expands: true,
                            embedBuilders: [
                              const SafeImageEmbedBuilder(),
                              PdfAttachmentEmbedBuilder(
                                loadAttachment: (id) => ref
                                    .read(databaseProvider)
                                    .getAttachment(id),
                              ),
                              AttachmentEmbedBuilder(
                                loadAttachment: (id) => ref
                                    .read(databaseProvider)
                                    .getAttachment(id),
                              ),
                              const EncryptedTextEmbedBuilder(),
                              const YoutubeEmbedBuilder(),
                              const TableEmbedBuilder(),
                            ],
                          ),
                        ),
                      ),
                    ],
                  ),
                ),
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
          onPressed: _saving ? null : () => Navigator.of(context).pop(false),
          child: Text(context.tr('Cancelar')),
        ),
        FilledButton(
          key: const ValueKey('template-editor-save'),
          onPressed: _saving ? null : _save,
          child: Text(context.tr('Salvar')),
        ),
      ],
    );
  }
}
