import 'package:flutter/material.dart';

import '../../core/app_theme.dart';
import '../../data/app_database.dart';
import '../../l10n/app_strings.dart';
import '../backup/sync_status_widgets.dart';

class EditorHeader extends StatelessWidget {
  const EditorHeader({
    super.key,
    required this.note,
    required this.notebook,
    required this.notebooks,
    required this.tags,
    required this.saving,
    required this.saveError,
    required this.savedAt,
    required this.onRetrySave,
    required this.compact,
    required this.syncing,
    required this.onSync,
    required this.onTogglePin,
    required this.onSearch,
    required this.onMove,
    required this.onDuplicate,
    required this.onTags,
    required this.onRemoveTag,
    required this.onExport,
    required this.onExportHtml,
    required this.onExportPdf,
    required this.onExportWord,
    required this.onSaveTemplate,
    required this.onHistory,
    required this.onReminder,
    required this.onShare,
    required this.onShareHtml,
    required this.onSharePdf,
    required this.onTrash,
    required this.onDelete,
    required this.onRestore,
  });

  final Note note;
  final Notebook? notebook;
  final List<Notebook> notebooks;
  final List<Tag> tags;
  final bool saving;
  final String? saveError;
  final DateTime? savedAt;
  final VoidCallback onRetrySave;
  final bool compact;
  final bool syncing;
  final VoidCallback onSync;
  final VoidCallback onTogglePin;
  final VoidCallback onSearch;
  final ValueChanged<int?> onMove;
  final VoidCallback onDuplicate;
  final VoidCallback onTags;
  final ValueChanged<Tag> onRemoveTag;
  final VoidCallback onExport;
  final VoidCallback onExportHtml;
  final VoidCallback onExportPdf;
  final VoidCallback onExportWord;
  final VoidCallback onSaveTemplate;
  final VoidCallback onHistory;
  final VoidCallback onReminder;
  final VoidCallback onShare;
  final VoidCallback onShareHtml;
  final VoidCallback onSharePdf;
  final VoidCallback onTrash;
  final VoidCallback onDelete;
  final VoidCallback onRestore;

  Widget _notebookMenu(BuildContext context) {
    final palette = context.palette;
    return PopupMenuButton<int>(
      tooltip: context.tr('Mover para caderno'),
      padding: compact ? EdgeInsets.zero : const EdgeInsets.all(8),
      onSelected: (value) => onMove(value == -1 ? null : value),
      itemBuilder: (context) => [
        PopupMenuItem(value: -1, child: Text(context.tr('Sem caderno'))),
        for (final item in notebooks)
          PopupMenuItem(value: item.id, child: Text(item.name)),
      ],
      child: Container(
        padding: EdgeInsets.symmetric(
          horizontal: compact ? 8 : 10,
          vertical: compact ? 4 : 5,
        ),
        decoration: BoxDecoration(
          color: palette.surfaceMuted,
          borderRadius: BorderRadius.circular(999),
          border: Border.all(color: palette.divider),
        ),
        child: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            Container(
              width: 6,
              height: 6,
              decoration: BoxDecoration(
                color: Theme.of(context).colorScheme.primary,
                shape: BoxShape.circle,
              ),
            ),
            const SizedBox(width: 6),
            Text(
              notebook?.name ?? context.tr('Sem caderno'),
              style: context.texts.bodySmall?.copyWith(
                fontSize: compact ? 11 : 11.5,
              ),
            ),
            const SizedBox(width: 2),
            Icon(
              Icons.arrow_drop_down,
              size: compact ? 14 : 15,
              color: palette.inkMuted,
            ),
          ],
        ),
      ),
    );
  }

  Widget _tagChip(BuildContext context, Tag tag) {
    final palette = context.palette;
    final closeSize = compact ? 18.0 : 20.0;
    return Container(
      key: ValueKey('editor-tag-chip-${tag.id}'),
      padding: EdgeInsets.fromLTRB(
        compact ? 8 : 9,
        compact ? 3 : 3.5,
        compact ? 3 : 4,
        compact ? 3 : 3.5,
      ),
      decoration: BoxDecoration(
        color: palette.surfaceMuted,
        borderRadius: BorderRadius.circular(999),
        border: Border.all(color: palette.divider),
      ),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          Text(
            '# ${tag.name}',
            style: context.texts.bodySmall?.copyWith(
              fontSize: compact ? 10.5 : 11.5,
            ),
          ),
          const SizedBox(width: 2),
          Tooltip(
            message: context.tr('Remover tag'),
            child: SizedBox(
              width: closeSize,
              height: closeSize,
              child: InkWell(
                onTap: () => onRemoveTag(tag),
                customBorder: const CircleBorder(),
                child: Center(
                  child: Icon(Icons.close, size: 12, color: palette.inkMuted),
                ),
              ),
            ),
          ),
        ],
      ),
    );
  }

  Widget _addTagButton(BuildContext context) {
    final palette = context.palette;
    final size = compact ? 24.0 : 26.0;
    return Tooltip(
      message: context.tr('Adicionar tag'),
      child: InkWell(
        key: const ValueKey('editor-add-tag-button'),
        borderRadius: BorderRadius.circular(99),
        onTap: onTags,
        child: Container(
          width: size,
          height: size,
          alignment: Alignment.center,
          decoration: BoxDecoration(
            color: palette.surfaceMuted,
            shape: BoxShape.circle,
            border: Border.all(color: palette.divider),
          ),
          child: Icon(
            Icons.add,
            size: compact ? 13 : 14,
            color: palette.inkMuted,
          ),
        ),
      ),
    );
  }

  Widget _syncButton(BuildContext context) {
    final palette = context.palette;
    if (syncing) {
      const size = 44.0;
      return SizedBox(
        key: const ValueKey('note-sync-progress'),
        width: size,
        height: size,
        child: Tooltip(
          message: context.tr('Sincronizando…'),
          child: const Center(
            child: SizedBox(
              width: 16,
              height: 16,
              child: CircularProgressIndicator(strokeWidth: 2),
            ),
          ),
        ),
      );
    }
    final tooltip = context.tr('Sincronizar agora');
    if (compact) {
      return IconButton(
        key: const ValueKey('note-sync-button'),
        tooltip: tooltip,
        onPressed: onSync,
        padding: EdgeInsets.zero,
        constraints: const BoxConstraints.tightFor(width: 44, height: 44),
        style: IconButton.styleFrom(
          tapTargetSize: MaterialTapTargetSize.shrinkWrap,
          minimumSize: const Size(44, 44),
          maximumSize: const Size(44, 44),
          padding: EdgeInsets.zero,
        ),
        icon: Icon(
          Icons.cloud_sync_outlined,
          size: 20,
          color: palette.inkMuted,
        ),
      );
    }
    return IconButton(
      key: const ValueKey('note-sync-button'),
      tooltip: tooltip,
      onPressed: onSync,
      icon: Icon(Icons.cloud_sync_outlined, size: 18, color: palette.inkMuted),
    );
  }

  Widget _searchButton(BuildContext context) {
    final palette = context.palette;
    if (compact) {
      return _compactIconButton(
        context,
        tooltip: context.tr('Pesquisar na nota'),
        icon: Icons.search_rounded,
        color: palette.inkMuted,
        onPressed: onSearch,
      );
    }
    return IconButton(
      tooltip: context.tr('Pesquisar na nota'),
      onPressed: onSearch,
      icon: Icon(Icons.search_rounded, size: 18, color: palette.inkMuted),
    );
  }

  Widget _pinButton(BuildContext context) {
    final palette = context.palette;
    final tooltip = note.isPinned
        ? context.tr('Desafixar')
        : context.tr('Fixar');
    final color = note.isPinned
        ? Theme.of(context).colorScheme.primary
        : palette.inkMuted;
    if (compact) {
      return _compactIconButton(
        context,
        tooltip: tooltip,
        icon: note.isPinned ? Icons.push_pin : Icons.push_pin_outlined,
        color: color,
        onPressed: onTogglePin,
      );
    }
    return IconButton(
      tooltip: tooltip,
      onPressed: onTogglePin,
      icon: Icon(
        note.isPinned ? Icons.push_pin : Icons.push_pin_outlined,
        size: 18,
        color: color,
      ),
    );
  }

  Widget _compactIconButton(
    BuildContext context, {
    required String tooltip,
    required IconData icon,
    required Color color,
    required VoidCallback onPressed,
  }) {
    return IconButton(
      tooltip: tooltip,
      onPressed: onPressed,
      padding: EdgeInsets.zero,
      constraints: const BoxConstraints.tightFor(width: 44, height: 44),
      style: IconButton.styleFrom(
        tapTargetSize: MaterialTapTargetSize.shrinkWrap,
        minimumSize: const Size(44, 44),
        maximumSize: const Size(44, 44),
        padding: EdgeInsets.zero,
      ),
      icon: Icon(icon, size: 20, color: color),
    );
  }

  void _handleMoreSelected(String value) {
    switch (value) {
      case 'duplicate':
        onDuplicate();
      case 'export':
        onExport();
      case 'export-html':
        onExportHtml();
      case 'export-pdf':
        onExportPdf();
      case 'export-word':
        onExportWord();
      case 'save-template':
        onSaveTemplate();
      case 'history':
        onHistory();
      case 'reminder':
        onReminder();
      case 'share':
        onShare();
      case 'share-html':
        onShareHtml();
      case 'share-pdf':
        onSharePdf();
      case 'trash':
        onTrash();
      case 'restore':
        onRestore();
      case 'delete':
        onDelete();
    }
  }

  List<PopupMenuEntry<String>> _moreItems(BuildContext context) {
    return [
      if (!note.isTrashed)
        PopupMenuItem(
          value: 'duplicate',
          child: Text(context.tr('Duplicar nota')),
        ),
      PopupMenuItem(
        value: 'share',
        child: Text(context.tr('Compartilhar nota')),
      ),
      PopupMenuItem(
        value: 'share-html',
        child: Text(context.tr('Compartilhar como HTML')),
      ),
      PopupMenuItem(
        value: 'share-pdf',
        child: Text(context.tr('Compartilhar como PDF')),
      ),
      PopupMenuItem(
        value: 'export',
        child: Text(context.tr('Exportar como Markdown')),
      ),
      PopupMenuItem(
        value: 'export-html',
        child: Text(context.tr('Exportar como HTML')),
      ),
      PopupMenuItem(
        value: 'export-pdf',
        child: Text(context.tr('Exportar como PDF')),
      ),
      PopupMenuItem(
        value: 'export-word',
        child: Text(context.tr('Exportar como Word (.docx)')),
      ),
      if (!note.isTrashed)
        PopupMenuItem(
          value: 'save-template',
          child: Text(context.tr('Salvar como modelo')),
        ),
      if (!note.isTrashed)
        PopupMenuItem(
          value: 'history',
          child: Text(context.tr('Histórico de versões')),
        ),
      if (!note.isTrashed)
        PopupMenuItem(
          value: 'reminder',
          child: Text(context.tr('Adicionar lembrete')),
        ),
      if (note.isTrashed) ...[
        PopupMenuItem(
          value: 'restore',
          child: Text(context.tr('Restaurar da lixeira')),
        ),
        PopupMenuItem(
          value: 'delete',
          child: Text(context.tr('Excluir para sempre')),
        ),
      ] else
        PopupMenuItem(
          value: 'trash',
          child: Text(context.tr('Mover para lixeira')),
        ),
    ];
  }

  Widget _moreButton(BuildContext context) {
    if (compact) {
      return PopupMenuButton<String>(
        tooltip: context.tr('Mais ações'),
        padding: EdgeInsets.zero,
        style: IconButton.styleFrom(
          tapTargetSize: MaterialTapTargetSize.shrinkWrap,
          minimumSize: const Size(44, 44),
          maximumSize: const Size(44, 44),
          padding: EdgeInsets.zero,
        ),
        icon: Icon(Icons.more_vert, size: 20, color: context.palette.inkMuted),
        onSelected: _handleMoreSelected,
        itemBuilder: _moreItems,
      );
    }
    return PopupMenuButton<String>(
      tooltip: context.tr('Mais ações'),
      iconSize: 18,
      onSelected: _handleMoreSelected,
      itemBuilder: _moreItems,
    );
  }

  @override
  Widget build(BuildContext context) {
    if (compact) {
      return Container(
        key: const ValueKey('note-editor-header'),
        padding: const EdgeInsets.fromLTRB(12, 0, 4, 0),
        child: Row(
          children: [
            Expanded(
              child: SingleChildScrollView(
                scrollDirection: Axis.horizontal,
                child: Row(
                  children: [
                    _notebookMenu(context),
                    for (final tag in tags) ...[
                      const SizedBox(width: 4),
                      _tagChip(context, tag),
                    ],
                    const SizedBox(width: 4),
                    _addTagButton(context),
                    const SizedBox(width: 4),
                    SaveIndicator(
                      saving: saving,
                      error: saveError,
                      savedAt: savedAt,
                      onRetry: onRetrySave,
                      compact: true,
                    ),
                    const SizedBox(width: 6),
                    NoteSyncBadge(note: note),
                  ],
                ),
              ),
            ),
            const SizedBox(width: 2),
            _syncButton(context),
            _searchButton(context),
            _pinButton(context),
            _moreButton(context),
          ],
        ),
      );
    }

    return Container(
      key: const ValueKey('note-editor-header'),
      padding: const EdgeInsets.fromLTRB(28, 14, 16, 6),
      child: Wrap(
        crossAxisAlignment: WrapCrossAlignment.center,
        spacing: 8,
        runSpacing: 6,
        children: [
          _notebookMenu(context),
          for (final tag in tags) _tagChip(context, tag),
          _addTagButton(context),
          const SizedBox(width: 4),
          SaveIndicator(
            saving: saving,
            error: saveError,
            savedAt: savedAt,
            onRetry: onRetrySave,
          ),
          const SizedBox(width: 6),
          NoteSyncBadge(note: note),
          const SizedBox(width: 4),
          _syncButton(context),
          _searchButton(context),
          _pinButton(context),
          _moreButton(context),
        ],
      ),
    );
  }
}

class SaveIndicator extends StatelessWidget {
  const SaveIndicator({
    super.key,
    required this.saving,
    required this.error,
    required this.savedAt,
    this.onRetry,
    this.compact = false,
  });

  final bool saving;
  final String? error;
  final DateTime? savedAt;
  final VoidCallback? onRetry;
  final bool compact;

  @override
  Widget build(BuildContext context) {
    final palette = context.palette;
    if (compact) {
      if (error != null) {
        return IconButton(
          key: const ValueKey('note-save-retry'),
          tooltip: context.tr('Não foi possível salvar. Tentar novamente'),
          onPressed: onRetry,
          padding: EdgeInsets.zero,
          constraints: const BoxConstraints.tightFor(width: 44, height: 44),
          icon: Icon(
            Icons.error_outline,
            size: 15,
            color: Theme.of(context).colorScheme.error,
          ),
        );
      }
      if (saving) {
        return Tooltip(
          message: context.tr('Salvando'),
          child: const SizedBox(
            width: 13,
            height: 13,
            child: CircularProgressIndicator(strokeWidth: 1.6),
          ),
        );
      }
      if (savedAt == null) {
        return const SizedBox.shrink();
      }
      return Tooltip(
        message: context.tr('Salvo'),
        child: Icon(
          Icons.cloud_done_outlined,
          size: 15,
          color: palette.inkMuted,
        ),
      );
    }
    if (error != null) {
      return Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          Icon(
            Icons.error_outline,
            size: 13,
            color: Theme.of(context).colorScheme.error,
          ),
          const SizedBox(width: 4),
          Text(
            error!,
            style: context.texts.bodySmall?.copyWith(
              fontSize: 10.5,
              color: Theme.of(context).colorScheme.error,
            ),
          ),
          if (onRetry != null)
            TextButton(
              key: const ValueKey('note-save-retry'),
              onPressed: onRetry,
              style: TextButton.styleFrom(
                minimumSize: const Size(0, 28),
                padding: const EdgeInsets.symmetric(horizontal: 8),
                tapTargetSize: MaterialTapTargetSize.shrinkWrap,
              ),
              child: Text(context.tr('Tentar novamente')),
            ),
        ],
      );
    }
    if (saving) {
      return Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          const SizedBox(
            width: 11,
            height: 11,
            child: CircularProgressIndicator(strokeWidth: 1.6),
          ),
          const SizedBox(width: 5),
          Text(
            context.tr('Salvando'),
            style: context.texts.bodySmall?.copyWith(
              fontSize: 10.5,
              color: palette.inkMuted,
            ),
          ),
        ],
      );
    }
    if (savedAt == null) {
      return const SizedBox.shrink();
    }
    return Row(
      mainAxisSize: MainAxisSize.min,
      children: [
        Icon(Icons.cloud_done_outlined, size: 13, color: palette.inkMuted),
        const SizedBox(width: 4),
        Text(
          context.tr('Salvo'),
          style: context.texts.bodySmall?.copyWith(
            fontSize: 10.5,
            color: palette.inkMuted,
          ),
        ),
      ],
    );
  }
}
