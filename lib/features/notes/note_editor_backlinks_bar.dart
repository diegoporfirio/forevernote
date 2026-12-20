import 'package:flutter/material.dart';

import '../../core/app_theme.dart';
import '../../data/app_database.dart';
import '../../l10n/app_strings.dart';

class BacklinksBar extends StatelessWidget {
  const BacklinksBar({super.key, required this.notes, required this.onOpen});

  final List<Note> notes;
  final ValueChanged<Note> onOpen;

  @override
  Widget build(BuildContext context) {
    final palette = context.palette;
    return Container(
      padding: const EdgeInsets.fromLTRB(16, 8, 16, 8),
      decoration: BoxDecoration(
        color: palette.surfaceMuted.withValues(alpha: 0.55),
        border: Border(top: BorderSide(color: palette.divider)),
      ),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Padding(
            padding: const EdgeInsets.only(top: 6),
            child: Icon(Icons.link, size: 16, color: palette.inkMuted),
          ),
          const SizedBox(width: 8),
          Expanded(
            child: Wrap(
              spacing: 6,
              runSpacing: 4,
              crossAxisAlignment: WrapCrossAlignment.center,
              children: [
                Text(
                  context.tr('Mencionada em:'),
                  style: context.texts.labelSmall?.copyWith(
                    color: palette.inkMuted,
                  ),
                ),
                for (final note in notes)
                  ActionChip(
                    visualDensity: VisualDensity.compact,
                    label: Text(
                      note.title.trim().isEmpty
                          ? context.tr('Sem título')
                          : note.title,
                    ),
                    onPressed: () => onOpen(note),
                  ),
              ],
            ),
          ),
        ],
      ),
    );
  }
}
