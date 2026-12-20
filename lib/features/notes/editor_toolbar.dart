import 'dart:ui' show PointerDeviceKind;

import 'package:flutter/material.dart';
import 'package:flutter_quill/flutter_quill.dart';

import '../../core/app_theme.dart';
import '../../l10n/app_strings.dart';
import 'table_embed.dart';

/// Responsive formatting toolbar for the note editor.
///
/// Compact layouts use a single horizontally scrollable row so the toolbar
/// does not turn into a tall stack of wrapped buttons on phones. Wider layouts
/// wrap whole button groups instead of breaking groups apart.
class EditorToolbar extends StatefulWidget {
  const EditorToolbar({
    super.key,
    required this.controller,
    required this.onInsertImage,
    required this.onAttach,
    required this.onEncryptSelection,
    required this.onInsertYoutube,
    this.dense = false,
  });

  final QuillController controller;
  final VoidCallback onInsertImage;
  final VoidCallback onAttach;
  final VoidCallback onEncryptSelection;
  final VoidCallback onInsertYoutube;
  final bool dense;

  @override
  State<EditorToolbar> createState() => _EditorToolbarState();
}

class _EditorToolbarState extends State<EditorToolbar> {
  // Signature of the selection attributes the toolbar renders; identical
  // signatures skip the rebuild (typing fires the controller listener on
  // every keystroke even when no button state changes).
  String? _lastAttributeSignature;

  @override
  void initState() {
    super.initState();
    _attachController(widget.controller);
  }

  @override
  void didUpdateWidget(covariant EditorToolbar oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.controller != widget.controller) {
      _detachController(oldWidget.controller);
      _attachController(widget.controller);
    }
  }

  void _attachController(QuillController controller) {
    // A single listener suffices: QuillController notifies on both document
    // and selection changes, so the separate `changes` stream subscription
    // only double-fired setState per keystroke.
    controller.addListener(_handleControllerChange);
    _lastAttributeSignature = _signatureOf(controller);
  }

  void _detachController(QuillController controller) {
    controller.removeListener(_handleControllerChange);
  }

  String _signatureOf(QuillController controller) {
    final attributes = controller.getSelectionStyle().attributes;
    final entries =
        attributes.entries.map((e) => '${e.key}=${e.value.value}').toList()
          ..sort();
    // Undo/redo availability is rendered too and changes independently of
    // the selection attributes.
    return '${controller.hasUndo}|${controller.hasRedo}|${entries.join('|')}';
  }

  void _handleControllerChange() {
    if (!mounted) {
      return;
    }
    final signature = _signatureOf(widget.controller);
    if (signature == _lastAttributeSignature) {
      return;
    }
    _lastAttributeSignature = signature;
    setState(() {});
  }

  @override
  void dispose() {
    _detachController(widget.controller);
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final palette = context.palette;
    final isDark = Theme.of(context).brightness == Brightness.dark;
    final controller = widget.controller;
    final attributes = controller.getSelectionStyle().attributes;
    final headerLevel = _headerLevel(attributes);
    final listAttribute = attributes[Attribute.list.key]?.value;
    final isChecklist =
        listAttribute == 'checked' || listAttribute == 'unchecked';

    return LayoutBuilder(
      builder: (context, constraints) {
        final compact = constraints.maxWidth < 600;
        final dense = compact && widget.dense;
        const double buttonSize = 44.0;
        final iconSize = compact ? (dense ? 17.0 : 18.0) : 18.0;

        Widget toggleButton({
          required Key key,
          required Attribute attribute,
          required IconData icon,
          required String tooltip,
          required bool isSelected,
        }) {
          return _ToolbarButton(
            key: key,
            icon: icon,
            tooltip: tooltip,
            size: buttonSize,
            iconSize: iconSize,
            isSelected: isSelected,
            onPressed: () {
              controller
                ..skipRequestKeyboard = !attribute.isInline
                ..formatSelection(
                  isSelected ? Attribute.clone(attribute, null) : attribute,
                );
            },
          );
        }

        final historyGroup = [
          _ToolbarButton(
            key: const ValueKey('editor-toolbar-undo'),
            icon: Icons.undo_rounded,
            tooltip: context.tr('Desfazer'),
            size: buttonSize,
            iconSize: iconSize,
            onPressed: controller.hasUndo ? controller.undo : null,
          ),
          _ToolbarButton(
            key: const ValueKey('editor-toolbar-redo'),
            icon: Icons.redo_rounded,
            tooltip: context.tr('Refazer'),
            size: buttonSize,
            iconSize: iconSize,
            onPressed: controller.hasRedo ? controller.redo : null,
          ),
        ];
        final styleGroup = [
          _HeaderStyleButton(
            key: const ValueKey('editor-toolbar-style'),
            controller: controller,
            level: headerLevel,
            height: buttonSize,
            compact: compact,
          ),
        ];
        final formatGroup = [
          toggleButton(
            key: const ValueKey('editor-toolbar-bold'),
            attribute: Attribute.bold,
            icon: Icons.format_bold_rounded,
            tooltip: context.tr('Negrito'),
            isSelected: attributes.containsKey(Attribute.bold.key),
          ),
          toggleButton(
            key: const ValueKey('editor-toolbar-italic'),
            attribute: Attribute.italic,
            icon: Icons.format_italic_rounded,
            tooltip: context.tr('Itálico'),
            isSelected: attributes.containsKey(Attribute.italic.key),
          ),
          toggleButton(
            key: const ValueKey('editor-toolbar-underline'),
            attribute: Attribute.underline,
            icon: Icons.format_underlined_rounded,
            tooltip: context.tr('Sublinhado'),
            isSelected: attributes.containsKey(Attribute.underline.key),
          ),
          toggleButton(
            key: const ValueKey('editor-toolbar-strike'),
            attribute: Attribute.strikeThrough,
            icon: Icons.format_strikethrough_rounded,
            tooltip: context.tr('Tachado'),
            isSelected: attributes.containsKey(Attribute.strikeThrough.key),
          ),
          toggleButton(
            key: const ValueKey('editor-toolbar-inline-code'),
            attribute: Attribute.inlineCode,
            icon: Icons.code_rounded,
            tooltip: context.tr('Código inline'),
            isSelected: attributes.containsKey(Attribute.inlineCode.key),
          ),
        ];
        final checklistButton = _ToolbarButton(
          key: const ValueKey('editor-toolbar-checklist'),
          icon: Icons.checklist_rounded,
          tooltip: context.tr('Lista de verificação'),
          size: buttonSize,
          iconSize: iconSize,
          isSelected: isChecklist,
          onPressed: () {
            controller
              ..skipRequestKeyboard = true
              ..formatSelection(
                isChecklist
                    ? Attribute.clone(Attribute.unchecked, null)
                    : Attribute.unchecked,
              );
          },
        );
        final listButtons = [
          toggleButton(
            key: const ValueKey('editor-toolbar-numbered-list'),
            attribute: Attribute.ol,
            icon: Icons.format_list_numbered_rounded,
            tooltip: context.tr('Numeração'),
            isSelected: listAttribute == Attribute.ol.value,
          ),
          toggleButton(
            key: const ValueKey('editor-toolbar-bullet-list'),
            attribute: Attribute.ul,
            icon: Icons.format_list_bulleted_rounded,
            tooltip: context.tr('Marcadores'),
            isSelected: listAttribute == Attribute.ul.value,
          ),
        ];
        final listGroup = [...listButtons, checklistButton];
        final blockGroup = [
          toggleButton(
            key: const ValueKey('editor-toolbar-quote'),
            attribute: Attribute.blockQuote,
            icon: Icons.format_quote_rounded,
            tooltip: context.tr('Citação'),
            isSelected: attributes.containsKey(Attribute.blockQuote.key),
          ),
          toggleButton(
            key: const ValueKey('editor-toolbar-code-block'),
            attribute: Attribute.codeBlock,
            icon: Icons.terminal_rounded,
            tooltip: context.tr('Bloco de código'),
            isSelected: attributes.containsKey(Attribute.codeBlock.key),
          ),
          _LinkButton(
            controller: controller,
            size: buttonSize,
            iconSize: iconSize,
          ),
          _TableButton(
            controller: controller,
            size: buttonSize,
            iconSize: iconSize,
          ),
        ];
        final imageButton = _ToolbarButton(
          key: const ValueKey('editor-toolbar-image'),
          icon: Icons.image_outlined,
          tooltip: context.tr('Inserir imagem'),
          size: buttonSize,
          iconSize: iconSize,
          onPressed: widget.onInsertImage,
        );
        final attachButton = _ToolbarButton(
          key: const ValueKey('editor-toolbar-attach'),
          icon: Icons.attach_file_rounded,
          tooltip: context.tr('Anexar arquivo'),
          size: buttonSize,
          iconSize: iconSize,
          onPressed: widget.onAttach,
        );
        final youtubeButton = _ToolbarButton(
          key: const ValueKey('editor-toolbar-youtube'),
          icon: Icons.smart_display_outlined,
          tooltip: context.tr('Inserir vídeo do YouTube'),
          size: buttonSize,
          iconSize: iconSize,
          onPressed: widget.onInsertYoutube,
        );
        final encryptButton = _ToolbarButton(
          key: const ValueKey('editor-toolbar-encrypt'),
          icon: Icons.lock_outline_rounded,
          tooltip: context.tr('Criptografar trecho'),
          size: buttonSize,
          iconSize: iconSize,
          onPressed: widget.onEncryptSelection,
        );

        Widget groupRow(List<Widget> group, {double gap = 2}) {
          return Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              for (var index = 0; index < group.length; index++) ...[
                if (index > 0) SizedBox(width: gap),
                group[index],
              ],
            ],
          );
        }

        Widget compactDivider() {
          return Container(
            width: 1,
            height: 22,
            margin: const EdgeInsets.symmetric(horizontal: 3),
            color: palette.divider,
          );
        }

        final Widget toolbarContent;
        if (compact) {
          final compactGroups = <List<Widget>>[
            styleGroup,
            formatGroup,
            listButtons,
            blockGroup,
            [imageButton, youtubeButton, encryptButton],
          ];
          toolbarContent = Row(
            children: [
              Padding(
                padding: const EdgeInsets.only(left: 6, right: 2),
                child: groupRow(historyGroup),
              ),
              compactDivider(),
              Expanded(
                child: Stack(
                  alignment: Alignment.centerRight,
                  children: [
                    ScrollConfiguration(
                      behavior: ScrollConfiguration.of(context).copyWith(
                        dragDevices: {
                          PointerDeviceKind.touch,
                          PointerDeviceKind.mouse,
                          PointerDeviceKind.trackpad,
                          PointerDeviceKind.stylus,
                          PointerDeviceKind.invertedStylus,
                        },
                      ),
                      child: SingleChildScrollView(
                        scrollDirection: Axis.horizontal,
                        padding: const EdgeInsets.only(left: 4, right: 18),
                        child: Row(
                          mainAxisSize: MainAxisSize.min,
                          children: [
                            for (
                              var index = 0;
                              index < compactGroups.length;
                              index++
                            ) ...[
                              if (index > 0) const SizedBox(width: 10),
                              groupRow(compactGroups[index]),
                            ],
                          ],
                        ),
                      ),
                    ),
                    Positioned(
                      top: 0,
                      bottom: 0,
                      right: 0,
                      width: 18,
                      child: IgnorePointer(
                        child: DecoratedBox(
                          decoration: BoxDecoration(
                            gradient: LinearGradient(
                              begin: Alignment.centerLeft,
                              end: Alignment.centerRight,
                              colors: [
                                palette.surface.withValues(alpha: 0),
                                palette.surface,
                              ],
                            ),
                          ),
                        ),
                      ),
                    ),
                  ],
                ),
              ),
              compactDivider(),
              Padding(
                padding: const EdgeInsets.only(right: 2),
                child: checklistButton,
              ),
              Padding(
                padding: const EdgeInsets.only(right: 6),
                child: attachButton,
              ),
            ],
          );
        } else {
          final groups = <List<Widget>>[
            historyGroup,
            styleGroup,
            formatGroup,
            listGroup,
            blockGroup,
            [imageButton, attachButton, youtubeButton, encryptButton],
          ];
          toolbarContent = Padding(
            padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 6),
            child: Wrap(
              alignment: WrapAlignment.center,
              crossAxisAlignment: WrapCrossAlignment.center,
              spacing: 10,
              runSpacing: 6,
              children: [for (final group in groups) groupRow(group, gap: 1)],
            ),
          );
        }

        return Center(
          child: ConstrainedBox(
            constraints: const BoxConstraints(maxWidth: 824),
            child: Padding(
              padding: EdgeInsets.fromLTRB(
                12,
                compact ? 0 : 4,
                12,
                compact ? 0 : 6,
              ),
              child: DecoratedBox(
                decoration: BoxDecoration(
                  borderRadius: BorderRadius.circular(16),
                  boxShadow: [
                    BoxShadow(
                      color: Colors.black.withValues(
                        alpha: isDark ? 0.22 : 0.05,
                      ),
                      blurRadius: 16,
                      offset: const Offset(0, 4),
                    ),
                  ],
                ),
                child: Material(
                  color: palette.surface,
                  shape: RoundedRectangleBorder(
                    borderRadius: BorderRadius.circular(16),
                    side: BorderSide(color: palette.divider),
                  ),
                  clipBehavior: Clip.antiAlias,
                  child: toolbarContent,
                ),
              ),
            ),
          ),
        );
      },
    );
  }

  int _headerLevel(Map<String, Attribute> attributes) {
    final value = attributes[Attribute.header.key]?.value;
    return value is int ? value : 0;
  }
}

class _ToolbarButton extends StatelessWidget {
  const _ToolbarButton({
    super.key,
    required this.icon,
    required this.tooltip,
    required this.size,
    required this.iconSize,
    required this.onPressed,
    this.isSelected = false,
  });

  final IconData icon;
  final String tooltip;
  final double size;
  final double iconSize;
  final VoidCallback? onPressed;
  final bool isSelected;

  @override
  Widget build(BuildContext context) {
    final palette = context.palette;
    final isDark = Theme.of(context).brightness == Brightness.dark;
    final primary = Theme.of(context).colorScheme.primary;
    final enabled = onPressed != null;
    final foreground = !enabled
        ? palette.inkMuted.withValues(alpha: 0.35)
        : isSelected
        ? primary
        : palette.ink;
    final background = isSelected
        ? primary.withValues(alpha: isDark ? 0.22 : 0.12)
        : Colors.transparent;

    return Tooltip(
      message: tooltip,
      excludeFromSemantics: true,
      waitDuration: const Duration(milliseconds: 450),
      child: Semantics(
        button: true,
        enabled: enabled,
        selected: isSelected,
        label: tooltip,
        child: Material(
          color: background,
          borderRadius: BorderRadius.circular(10),
          clipBehavior: Clip.antiAlias,
          child: InkWell(
            onTap: onPressed,
            borderRadius: BorderRadius.circular(10),
            hoverColor: palette.surfaceMuted.withValues(alpha: 0.9),
            highlightColor: palette.surfaceMuted,
            splashColor: primary.withValues(alpha: 0.08),
            child: SizedBox(
              width: size,
              height: size,
              child: Icon(icon, size: iconSize, color: foreground),
            ),
          ),
        ),
      ),
    );
  }
}

class _LinkButton extends StatelessWidget {
  const _LinkButton({
    required this.controller,
    required this.size,
    required this.iconSize,
  });

  final QuillController controller;
  final double size;
  final double iconSize;

  Future<void> _openLinkDialog(BuildContext context) async {
    final initial = QuillTextLink.prepare(controller);
    final result = await showDialog<QuillTextLink>(
      context: context,
      builder: (context) => _EditorLinkDialog(
        initialText: initial.text,
        initialLink: initial.link ?? '',
      ),
    );
    if (result != null) {
      result.submit(controller);
    }
  }

  @override
  Widget build(BuildContext context) {
    return _ToolbarButton(
      key: const ValueKey('editor-toolbar-link'),
      icon: Icons.link_rounded,
      tooltip: context.tr('Inserir URL'),
      size: size,
      iconSize: iconSize,
      isSelected: QuillTextLink.isSelected(controller),
      onPressed: () => _openLinkDialog(context),
    );
  }
}

class _TableButton extends StatelessWidget {
  const _TableButton({
    required this.controller,
    required this.size,
    required this.iconSize,
  });

  final QuillController controller;
  final double size;
  final double iconSize;

  @override
  Widget build(BuildContext context) {
    return _ToolbarButton(
      key: const ValueKey('editor-toolbar-table'),
      icon: Icons.table_chart_outlined,
      tooltip: context.tr('Inserir tabela'),
      size: size,
      iconSize: iconSize,
      onPressed: () => showInsertTableDialog(context, controller),
    );
  }
}

class _EditorLinkDialog extends StatefulWidget {
  const _EditorLinkDialog({
    required this.initialText,
    required this.initialLink,
  });

  final String initialText;
  final String initialLink;

  @override
  State<_EditorLinkDialog> createState() => _EditorLinkDialogState();
}

class _EditorLinkDialogState extends State<_EditorLinkDialog> {
  late final TextEditingController _textController = TextEditingController(
    text: widget.initialText,
  );
  late final TextEditingController _linkController = TextEditingController(
    text: widget.initialLink,
  );

  @override
  void dispose() {
    _textController.dispose();
    _linkController.dispose();
    super.dispose();
  }

  String get _link => _linkController.text.trim();

  bool get _isValid =>
      _textController.text.trim().isNotEmpty && _isValidLink(_link);

  bool _isValidLink(String value) {
    if (value.isEmpty) {
      return false;
    }
    const prefixes = [
      'mailto:',
      'tel:',
      'sms:',
      'callto:',
      'wtai:',
      'market:',
      'geopoint:',
      'ymsgr:',
      'msnim:',
      'gtalk:',
      'skype:',
      'sip:',
      'whatsapp:',
      'http://',
      'https://',
    ];
    return prefixes.any(value.startsWith);
  }

  void _submit() {
    if (!_isValid) {
      return;
    }
    Navigator.of(context)
        .pop(QuillTextLink(_textController.text.trim(), _link));
  }

  @override
  Widget build(BuildContext context) {
    final hasInvalidLink = _link.isNotEmpty && !_isValidLink(_link);

    return AlertDialog(
      title: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(context.tr('Inserir URL')),
          const SizedBox(height: 8),
          Container(
            width: 36,
            height: 3,
            decoration: BoxDecoration(
              color: Theme.of(context).colorScheme.secondary,
              borderRadius: BorderRadius.circular(99),
            ),
          ),
        ],
      ),
      content: SizedBox(
        width: 420,
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            TextField(
              controller: _textController,
              autofocus: true,
              onChanged: (_) => setState(() {}),
              textInputAction: TextInputAction.next,
              decoration: InputDecoration(
                labelText: context.tr('Texto do link'),
              ),
            ),
            const SizedBox(height: 14),
            TextField(
              controller: _linkController,
              keyboardType: TextInputType.url,
              autocorrect: false,
              onChanged: (_) => setState(() {}),
              onSubmitted: (_) => _submit(),
              textInputAction: TextInputAction.done,
              decoration: InputDecoration(
                labelText: context.tr('Endereço do link'),
                hintText: 'https://',
                errorText: hasInvalidLink
                    ? context.tr('Informe um link válido (ex.: https://...).')
                    : null,
              ),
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
          onPressed: _isValid ? _submit : null,
          child: Text(context.tr('Inserir')),
        ),
      ],
    );
  }
}

class _HeaderStyleButton extends StatelessWidget {
  const _HeaderStyleButton({
    super.key,
    required this.controller,
    required this.level,
    required this.height,
    required this.compact,
  });

  final QuillController controller;
  final int level;
  final double height;
  final bool compact;

  @override
  Widget build(BuildContext context) {
    final palette = context.palette;

    return PopupMenuButton<int>(
      tooltip: context.tr('Estilo de cabeçalho'),
      color: palette.surface,
      surfaceTintColor: Colors.transparent,
      elevation: 8,
      offset: const Offset(0, 6),
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(14),
        side: BorderSide(color: palette.divider),
      ),
      initialValue: level >= 1 && level <= 3 ? level : 0,
      onSelected: (value) {
        controller.formatSelection(switch (value) {
          1 => Attribute.h1,
          2 => Attribute.h2,
          3 => Attribute.h3,
          _ => Attribute.header,
        });
      },
      itemBuilder: (context) => [
        for (final itemLevel in const [0, 1, 2, 3])
          PopupMenuItem<int>(
            value: itemLevel,
            height: 40,
            padding: const EdgeInsets.symmetric(horizontal: 10),
            child: _HeaderStylePreview(
              level: itemLevel,
              label: _headerLabel(context, itemLevel),
              selected: level == itemLevel,
            ),
          ),
      ],
      child: Container(
        height: height,
        padding: EdgeInsets.symmetric(horizontal: compact ? 12 : 10),
        decoration: BoxDecoration(
          color: palette.surfaceMuted.withValues(alpha: 0.7),
          borderRadius: BorderRadius.circular(10),
          border: Border.all(color: palette.divider),
        ),
        child: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            Text(
              _headerLabel(context, level),
              style: _headerLabelStyle(context, level),
            ),
            const SizedBox(width: 2),
            Icon(
              Icons.expand_more_rounded,
              size: compact ? 18 : 16,
              color: palette.inkMuted,
            ),
          ],
        ),
      ),
    );
  }

  String _headerLabel(BuildContext context, int level) {
    return switch (level) {
      1 => context.tr('Título 1'),
      2 => context.tr('Título 2'),
      3 => context.tr('Título 3'),
      0 => context.tr('Normal'),
      _ => context.tr('Título {level}', args: {'level': level}),
    };
  }

  TextStyle _headerLabelStyle(BuildContext context, int level) {
    final color = context.palette.ink;
    if (level <= 0) {
      return TextStyle(
        fontFamily: 'Inter',
        fontSize: compact ? 13.5 : 13,
        fontWeight: FontWeight.w600,
        color: color,
        height: 1.1,
      );
    }
    return TextStyle(
      fontFamily: 'Lora',
      fontSize: compact ? 14 : 13.5,
      fontWeight: FontWeight.w600,
      color: color,
      height: 1.1,
      letterSpacing: -0.2,
    );
  }
}

class _HeaderStylePreview extends StatelessWidget {
  const _HeaderStylePreview({
    required this.level,
    required this.label,
    required this.selected,
  });

  final int level;
  final String label;
  final bool selected;

  @override
  Widget build(BuildContext context) {
    final palette = context.palette;
    final primary = Theme.of(context).colorScheme.primary;
    final style = switch (level) {
      1 => TextStyle(
        fontFamily: 'Lora',
        fontSize: 18,
        fontWeight: FontWeight.w600,
        color: palette.ink,
        height: 1.15,
      ),
      2 => TextStyle(
        fontFamily: 'Lora',
        fontSize: 16,
        fontWeight: FontWeight.w600,
        color: palette.ink,
        height: 1.15,
      ),
      3 => TextStyle(
        fontFamily: 'Lora',
        fontSize: 14.5,
        fontWeight: FontWeight.w600,
        color: palette.ink,
        height: 1.15,
      ),
      _ => TextStyle(
        fontFamily: 'Inter',
        fontSize: 13.5,
        fontWeight: FontWeight.w500,
        color: palette.ink,
      ),
    };

    return SizedBox(
      width: 156,
      child: Row(
        children: [
          SizedBox(
            width: 22,
            child: selected
                ? Icon(Icons.check_rounded, size: 16, color: primary)
                : null,
          ),
          Expanded(
            child: Text(
              label,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: style,
            ),
          ),
        ],
      ),
    );
  }
}
