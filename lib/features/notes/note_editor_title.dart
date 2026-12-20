import 'package:flutter/material.dart';

import '../../core/app_theme.dart';
import '../../l10n/app_strings.dart';

class EditorTitle extends StatelessWidget {
  const EditorTitle({
    super.key,
    required this.controller,
    required this.focusNode,
    required this.readOnly,
    this.compact = false,
    this.collapsed = false,
  });

  final TextEditingController controller;
  final FocusNode focusNode;
  final bool readOnly;
  final bool compact;
  final bool collapsed;

  @override
  Widget build(BuildContext context) {
    final fontSize = collapsed ? 19.0 : (compact ? 22.0 : 32.0);
    final padding = collapsed
        ? const EdgeInsets.fromLTRB(16, 2, 16, 2)
        : compact
        ? const EdgeInsets.fromLTRB(16, 2, 16, 2)
        : const EdgeInsets.fromLTRB(32, 14, 32, 4);
    return Center(
      child: ConstrainedBox(
        constraints: const BoxConstraints(maxWidth: 824),
        child: Padding(
          padding: padding,
          child: TextField(
            key: const Key('note-title-field'),
            controller: controller,
            focusNode: focusNode,
            readOnly: readOnly,
            textCapitalization: TextCapitalization.sentences,
            style: context.texts.displaySmall?.copyWith(
              fontFamily: 'Lora',
              fontWeight: FontWeight.w600,
              fontSize: fontSize,
              height: collapsed ? 1.15 : 1.25,
              letterSpacing: collapsed ? -0.3 : -0.6,
            ),
            maxLines: collapsed ? 1 : (compact ? 2 : null),
            decoration: InputDecoration(
              hintText: context.tr('Sem título'),
              border: InputBorder.none,
              enabledBorder: InputBorder.none,
              focusedBorder: InputBorder.none,
              filled: false,
              isCollapsed: true,
              contentPadding: EdgeInsets.zero,
              hintStyle: context.texts.displaySmall?.copyWith(
                fontFamily: 'Lora',
                fontWeight: FontWeight.w500,
                fontSize: fontSize,
                color: context.palette.inkMuted.withValues(alpha: 0.45),
              ),
            ),
          ),
        ),
      ),
    );
  }
}
