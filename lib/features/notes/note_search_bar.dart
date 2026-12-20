import 'dart:async';
import 'dart:math' as math;

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_quill/flutter_quill.dart';

import '../../core/app_theme.dart';
import '../../l10n/app_strings.dart';

/// Inline search bar for finding text inside the current note.
class NoteSearchBar extends StatefulWidget {
  const NoteSearchBar({
    super.key,
    required this.controller,
    required this.onClose,
  });

  final QuillController controller;
  final VoidCallback onClose;

  @override
  State<NoteSearchBar> createState() => NoteSearchBarState();
}

class NoteSearchBarState extends State<NoteSearchBar> {
  final _queryController = TextEditingController();
  final _focusNode = FocusNode();
  StreamSubscription<DocChange>? _docChangesSubscription;

  TextSelection? _selectionBefore;
  List<int> _matches = const [];
  int _index = 0;
  String _query = '';

  @override
  void initState() {
    super.initState();
    _selectionBefore = widget.controller.selection;
    _queryController.addListener(_handleQueryChanged);
    _docChangesSubscription = widget.controller.changes.listen((_) {
      _handleDocumentChanged();
    });
  }

  @override
  void dispose() {
    _queryController.removeListener(_handleQueryChanged);
    _queryController.dispose();
    _focusNode.dispose();
    unawaited(_docChangesSubscription?.cancel());
    super.dispose();
  }

  /// Focuses the search field, selecting any existing query for replacement.
  void focus() {
    _focusNode.requestFocus();
    if (_queryController.text.isNotEmpty) {
      _queryController.selection = TextSelection(
        baseOffset: 0,
        extentOffset: _queryController.text.length,
      );
    }
  }

  void _handleQueryChanged() {
    if (!mounted) {
      return;
    }
    final query = _queryController.text;
    if (query == _query) {
      return;
    }
    _query = query;
    if (query.isEmpty) {
      setState(() {
        _matches = const [];
        _index = 0;
      });
      _restoreInitialSelection();
      return;
    }

    final matches = widget.controller.document.search(query);
    var index = 0;
    if (matches.isNotEmpty) {
      final selectionStart = widget.controller.selection.start;
      final found = matches.indexWhere((offset) => offset >= selectionStart);
      index = found >= 0 ? found : 0;
    }
    setState(() {
      _matches = matches;
      _index = index;
    });
    if (matches.isNotEmpty) {
      _selectMatch(index);
    } else {
      _restoreInitialSelection();
    }
  }

  void _handleDocumentChanged() {
    if (!mounted || _query.isEmpty) {
      return;
    }
    final matches = widget.controller.document.search(_query);
    if (_sameOffsets(matches, _matches)) {
      return;
    }
    var index = 0;
    if (matches.isNotEmpty) {
      final currentOffset = _index < _matches.length
          ? _matches[_index]
          : widget.controller.selection.start;
      final found = matches.indexWhere((offset) => offset >= currentOffset);
      index = found >= 0 ? found : matches.length - 1;
    }
    setState(() {
      _matches = matches;
      _index = index;
    });
  }

  bool _sameOffsets(List<int> a, List<int> b) {
    if (a.length != b.length) {
      return false;
    }
    for (var index = 0; index < a.length; index++) {
      if (a[index] != b[index]) {
        return false;
      }
    }
    return true;
  }

  void _selectMatch(int index) {
    final offset = _matches[index];
    widget.controller.updateSelection(
      TextSelection(baseOffset: offset, extentOffset: offset + _query.length),
      ChangeSource.local,
    );
  }

  void _restoreInitialSelection() {
    final selection = _selectionBefore;
    if (selection == null) {
      return;
    }
    final document = widget.controller.document;
    final maxOffset = math.max(0, document.length - 1);
    final base = selection.baseOffset.clamp(0, maxOffset);
    final extent = selection.extentOffset.clamp(0, maxOffset);
    widget.controller.updateSelection(
      TextSelection(baseOffset: base, extentOffset: extent),
      ChangeSource.local,
    );
  }

  void _previous() {
    if (_matches.isEmpty) {
      return;
    }
    final nextIndex = _index > 0 ? _index - 1 : _matches.length - 1;
    setState(() => _index = nextIndex);
    _selectMatch(nextIndex);
  }

  void _next() {
    if (_matches.isEmpty) {
      return;
    }
    final nextIndex = _index < _matches.length - 1 ? _index + 1 : 0;
    setState(() => _index = nextIndex);
    _selectMatch(nextIndex);
  }

  void _close() {
    _restoreInitialSelection();
    widget.onClose();
  }

  @override
  Widget build(BuildContext context) {
    final palette = context.palette;
    final isDark = Theme.of(context).brightness == Brightness.dark;
    final hasQuery = _query.isNotEmpty;
    final hasMatches = _matches.isNotEmpty;
    final countLabel = !hasQuery
        ? ''
        : hasMatches
        ? '${_index + 1}/${_matches.length}'
        : '0/0';
    final countTooltip = !hasQuery
        ? ''
        : hasMatches
        ? context.tr(
            '{current} de {total}',
            args: {'current': _index + 1, 'total': _matches.length},
          )
        : context.tr('Nenhum resultado');

    return LayoutBuilder(
      builder: (context, constraints) {
        final compact = constraints.maxWidth < 600;
        final buttonSize = compact ? 44.0 : 44.0;
        final iconSize = compact ? 20.0 : 18.0;

        return Center(
          child: ConstrainedBox(
            constraints: const BoxConstraints(maxWidth: 824),
            child: Padding(
              padding: EdgeInsets.fromLTRB(
                compact ? 12 : 24,
                0,
                compact ? 12 : 24,
                6,
              ),
              child: DecoratedBox(
                decoration: BoxDecoration(
                  borderRadius: BorderRadius.circular(14),
                  boxShadow: [
                    BoxShadow(
                      color: Colors.black.withValues(
                        alpha: isDark ? 0.18 : 0.04,
                      ),
                      blurRadius: 12,
                      offset: const Offset(0, 3),
                    ),
                  ],
                ),
                child: Material(
                  color: palette.surface,
                  shape: RoundedRectangleBorder(
                    borderRadius: BorderRadius.circular(14),
                    side: BorderSide(color: palette.divider),
                  ),
                  clipBehavior: Clip.antiAlias,
                  child: CallbackShortcuts(
                    bindings: {
                      const SingleActivator(LogicalKeyboardKey.escape): _close,
                      const SingleActivator(
                        LogicalKeyboardKey.keyF,
                        control: true,
                      ): focus,
                      const SingleActivator(
                        LogicalKeyboardKey.keyF,
                        meta: true,
                      ): focus,
                    },
                    child: Padding(
                      padding: EdgeInsets.symmetric(
                        horizontal: compact ? 8 : 10,
                        vertical: compact ? 5 : 4,
                      ),
                      child: Row(
                        children: [
                          Icon(
                            Icons.search_rounded,
                            size: iconSize,
                            color: palette.inkMuted,
                          ),
                          const SizedBox(width: 6),
                          Expanded(
                            child: TextField(
                              key: const ValueKey('note-search-field'),
                              controller: _queryController,
                              focusNode: _focusNode,
                              autofocus: true,
                              style: TextStyle(
                                fontFamily: 'Inter',
                                fontSize: compact ? 14.5 : 14,
                                color: palette.ink,
                              ),
                              textInputAction: TextInputAction.search,
                              textAlignVertical: TextAlignVertical.center,
                              onSubmitted: (_) => _next(),
                              decoration: InputDecoration(
                                isDense: true,
                                filled: false,
                                border: InputBorder.none,
                                enabledBorder: InputBorder.none,
                                focusedBorder: InputBorder.none,
                                contentPadding: EdgeInsets.zero,
                                hintText: context.tr('Pesquisar nesta nota'),
                                hintStyle: TextStyle(
                                  fontFamily: 'Inter',
                                  fontSize: compact ? 14 : 13.5,
                                  color: palette.inkMuted.withValues(
                                    alpha: 0.8,
                                  ),
                                ),
                              ),
                            ),
                          ),
                          if (hasQuery)
                            _SearchBarButton(
                              key: const ValueKey('note-search-clear'),
                              icon: Icons.cancel_rounded,
                              iconSize: 17,
                              tooltip: context.tr('Limpar pesquisa'),
                              size: buttonSize,
                              onPressed: _queryController.clear,
                            ),
                          if (hasQuery) ...[
                            const SizedBox(width: 2),
                            Tooltip(
                              message: countTooltip,
                              child: Text(
                                countLabel,
                                key: const ValueKey('note-search-count'),
                                style: context.texts.bodySmall?.copyWith(
                                  fontSize: compact ? 12 : 11.5,
                                  fontWeight: FontWeight.w600,
                                  color: hasMatches
                                      ? palette.inkMuted
                                      : Theme.of(context).colorScheme.error,
                                ),
                              ),
                            ),
                            const SizedBox(width: 4),
                          ],
                          _SearchBarButton(
                            key: const ValueKey('note-search-previous'),
                            icon: Icons.keyboard_arrow_up_rounded,
                            iconSize: iconSize,
                            tooltip: context.tr('Resultado anterior'),
                            size: buttonSize,
                            onPressed: hasMatches ? _previous : null,
                          ),
                          _SearchBarButton(
                            key: const ValueKey('note-search-next'),
                            icon: Icons.keyboard_arrow_down_rounded,
                            iconSize: iconSize,
                            tooltip: context.tr('Próximo resultado'),
                            size: buttonSize,
                            onPressed: hasMatches ? _next : null,
                          ),
                          _SearchBarButton(
                            key: const ValueKey('note-search-close'),
                            icon: Icons.close_rounded,
                            iconSize: iconSize,
                            tooltip: context.tr('Fechar pesquisa'),
                            size: buttonSize,
                            onPressed: _close,
                          ),
                        ],
                      ),
                    ),
                  ),
                ),
              ),
            ),
          ),
        );
      },
    );
  }
}

class _SearchBarButton extends StatelessWidget {
  const _SearchBarButton({
    super.key,
    required this.icon,
    required this.iconSize,
    required this.tooltip,
    required this.size,
    required this.onPressed,
  });

  final IconData icon;
  final double iconSize;
  final String tooltip;
  final double size;
  final VoidCallback? onPressed;

  @override
  Widget build(BuildContext context) {
    final palette = context.palette;
    final enabled = onPressed != null;
    final foreground = enabled
        ? palette.inkMuted
        : palette.inkMuted.withValues(alpha: 0.35);

    return Tooltip(
      message: tooltip,
      excludeFromSemantics: true,
      child: Semantics(
        button: true,
        enabled: enabled,
        label: tooltip,
        child: Material(
          color: Colors.transparent,
          borderRadius: BorderRadius.circular(9),
          clipBehavior: Clip.antiAlias,
          child: InkWell(
            onTap: onPressed,
            canRequestFocus: false,
            borderRadius: BorderRadius.circular(9),
            hoverColor: palette.surfaceMuted.withValues(alpha: 0.9),
            highlightColor: palette.surfaceMuted,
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
