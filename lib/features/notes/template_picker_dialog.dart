import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../core/app_theme.dart';
import '../../l10n/app_strings.dart';
import '../../data/app_database.dart';
import '../../providers.dart';
import '../../widgets/dialogs.dart';
import 'notes_providers.dart';
import 'template_editor_dialog.dart';

Future<NoteTemplate?> showTemplatePickerDialog(
  BuildContext context,
  WidgetRef ref,
) {
  return showDialog<NoteTemplate>(
    context: context,
    builder: (context) => const _TemplatePickerDialog(),
  );
}

class _TemplatePickerDialog extends ConsumerWidget {
  const _TemplatePickerDialog();

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final palette = context.palette;
    final templates = ref.watch(templatesProvider).value ?? const [];
    return AlertDialog(
      title: Text(context.tr('Novo a partir de modelo')),
      content: SizedBox(
        width: 480,
        child: templates.isEmpty
            ? Text(
                context.tr(
                  'Nenhum modelo disponível. Salve uma nota como modelo pelo menu da nota.',
                ),
                style: context.texts.bodyMedium?.copyWith(
                  color: palette.inkMuted,
                ),
              )
            : ConstrainedBox(
                constraints: const BoxConstraints(maxHeight: 420),
                child: ListView.separated(
                  shrinkWrap: true,
                  itemCount: templates.length,
                  separatorBuilder: (context, index) =>
                      Divider(height: 1, color: palette.divider),
                  itemBuilder: (context, index) {
                    final template = templates[index];
                    return ListTile(
                      contentPadding: EdgeInsets.zero,
                      leading: Container(
                        width: 34,
                        height: 34,
                        decoration: BoxDecoration(
                          color: palette.surfaceMuted,
                          borderRadius: BorderRadius.circular(10),
                          border: Border.all(color: palette.divider),
                        ),
                        child: Icon(
                          Icons.auto_awesome_outlined,
                          size: 17,
                          color: palette.inkMuted,
                        ),
                      ),
                      title: Text(template.name),
                      subtitle: Text(
                        template.title.isEmpty
                            ? template.plainText
                            : template.title,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: context.texts.bodySmall?.copyWith(
                          color: palette.inkMuted,
                        ),
                      ),
                      trailing: Row(
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          IconButton(
                            tooltip: context.tr('Editar modelo'),
                            icon: const Icon(Icons.edit_outlined, size: 18),
                            onPressed: () => _edit(context, ref, template),
                          ),
                          IconButton(
                            tooltip: context.tr('Excluir modelo'),
                            icon: const Icon(Icons.delete_outline, size: 18),
                            onPressed: () => _delete(context, ref, template),
                          ),
                        ],
                      ),
                      onTap: () => Navigator.of(context).pop(template),
                    );
                  },
                ),
              ),
      ),
      actions: [
        TextButton(
          onPressed: () => Navigator.of(context).pop(),
          child: Text(context.tr('Cancelar')),
        ),
      ],
    );
  }

  Future<void> _edit(
    BuildContext context,
    WidgetRef ref,
    NoteTemplate template,
  ) async {
    final saved = await showTemplateEditorDialog(context, template);
    if (saved == true && context.mounted) {
      showAppSnack(context, context.tr('Modelo atualizado.'));
    }
  }

  Future<void> _delete(
    BuildContext context,
    WidgetRef ref,
    NoteTemplate template,
  ) async {
    final confirmed = await showConfirmDialog(
      context,
      title: context.tr('Excluir modelo?'),
      message: context.tr(
        '"{name}" será removido.',
        args: {'name': template.name},
      ),
      confirmLabel: context.tr('Excluir'),
      destructive: true,
    );
    if (confirmed) {
      await ref.read(databaseProvider).deleteTemplate(template.id);
    }
  }
}
