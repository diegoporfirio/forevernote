import 'dart:math' as math;

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_quill/flutter_quill.dart';

import '../../core/app_theme.dart';
import '../../core/note_table.dart';
import '../../l10n/app_strings.dart';

class TableEmbedBuilder extends EmbedBuilder {
  const TableEmbedBuilder();

  @override
  String get key => tableEmbedType;

  @override
  bool get expanded => true;

  @override
  String toPlainText(dynamic node) {
    final table = NoteTable.tryDecode(node.value.data);
    return table?.toPlainText() ?? AppStrings.tr('[tabela inválida]');
  }

  @override
  Widget build(BuildContext context, EmbedContext embedContext) {
    return TableEmbedWidget(embedContext: embedContext);
  }
}

/// Renders a table embed as read-only content (used by document previews).
class ReadOnlyTableEmbedBuilder extends EmbedBuilder {
  const ReadOnlyTableEmbedBuilder();

  @override
  String get key => tableEmbedType;

  @override
  bool get expanded => true;

  @override
  String toPlainText(dynamic node) {
    final table = NoteTable.tryDecode(node.value.data);
    return table?.toPlainText() ?? AppStrings.tr('[tabela inválida]');
  }

  @override
  Widget build(BuildContext context, EmbedContext embedContext) {
    final table = NoteTable.tryDecode(embedContext.node.value.data);
    if (table == null) {
      return Padding(
        padding: const EdgeInsets.symmetric(vertical: 6),
        child: Text(
          AppStrings.tr('[tabela inválida]'),
          style: Theme.of(context).textTheme.bodySmall,
        ),
      );
    }
    return ReadOnlyTableView(table: table);
  }
}

class ReadOnlyTableView extends StatelessWidget {
  const ReadOnlyTableView({super.key, required this.table});

  final NoteTable table;

  @override
  Widget build(BuildContext context) {
    final palette = context.palette;
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 8),
      child: Table(
        border: TableBorder.all(color: palette.divider),
        defaultVerticalAlignment: TableCellVerticalAlignment.top,
        children: [
          for (var rowIndex = 0; rowIndex < table.rowCount; rowIndex++)
            TableRow(
              decoration: table.headerRow && rowIndex == 0
                  ? BoxDecoration(color: palette.surfaceMuted)
                  : null,
              children: [
                for (final cell in table.rows[rowIndex])
                  Padding(
                    padding: const EdgeInsets.symmetric(
                      horizontal: 10,
                      vertical: 8,
                    ),
                    child: Text(
                      cell,
                      style: context.texts.bodySmall?.copyWith(
                        fontWeight: table.headerRow && rowIndex == 0
                            ? FontWeight.w600
                            : null,
                        height: 1.4,
                      ),
                    ),
                  ),
              ],
            ),
        ],
      ),
    );
  }
}

class TableEmbedWidget extends StatefulWidget {
  const TableEmbedWidget({super.key, required this.embedContext});

  final EmbedContext embedContext;

  @override
  State<TableEmbedWidget> createState() => _TableEmbedWidgetState();
}

class _TableEmbedWidgetState extends State<TableEmbedWidget> {
  NoteTable? _table;
  List<List<TextEditingController>> _controllers = const [];
  List<List<FocusNode>> _focusNodes = const [];
  String _encoded = '';

  /// Text fields rendered inside a Quill embed sit below the editor's
  /// [Actions]/[Shortcuts] widgets. Flutter's editable-text actions are
  /// overridable, so without this boundary Quill would treat keys pressed in a
  /// cell as editor commands (for example backspace would delete in the note
  /// and push the note text into the table). These pass-through actions claim
  /// the intents first and delegate them back to the cell's own default
  /// action.
  late final Map<Type, Action<Intent>> _cellActions = {
    for (final type in const <Type>[
      DeleteCharacterIntent,
      DeleteToNextWordBoundaryIntent,
      DeleteToLineBreakIntent,
      ExtendSelectionByCharacterIntent,
      ExtendSelectionToNextWordBoundaryIntent,
      ExtendSelectionToNextParagraphBoundaryIntent,
      ExtendSelectionToLineBreakIntent,
      ExtendSelectionVerticallyToAdjacentLineIntent,
      ExtendSelectionVerticallyToAdjacentPageIntent,
      ExtendSelectionToNextParagraphBoundaryOrCaretLocationIntent,
      ExtendSelectionToDocumentBoundaryIntent,
      ExtendSelectionToNextWordBoundaryOrCaretLocationIntent,
      ExpandSelectionToLineBreakIntent,
      ExpandSelectionToDocumentBoundaryIntent,
      ScrollToDocumentBoundaryIntent,
      SelectAllTextIntent,
      CopySelectionTextIntent,
      PasteTextIntent,
      TransposeCharactersIntent,
      UndoTextIntent,
      RedoTextIntent,
      EditableTextTapOutsideIntent,
      EditableTextTapUpOutsideIntent,
    ])
      type: _CellPassthroughAction<Intent>(),
  };

  @override
  void initState() {
    super.initState();
    _load(_decodeEmbed());
  }

  @override
  void didUpdateWidget(covariant TableEmbedWidget oldWidget) {
    super.didUpdateWidget(oldWidget);
    final next = _decodeEmbed();
    final encoded = next?.encode() ?? '';
    if (encoded == _encoded) {
      return;
    }
    _load(next);
  }

  @override
  void dispose() {
    _disposeControllers(_controllers);
    _disposeFocusNodes(_focusNodes);
    super.dispose();
  }

  NoteTable? _decodeEmbed() {
    final data = widget.embedContext.node.value.data;
    return data is String ? NoteTable.tryDecode(data) : null;
  }

  void _load(NoteTable? table) {
    final previousControllers = _controllers;
    final previousFocusNodes = _focusNodes;
    _table = table;
    _encoded = table?.encode() ?? '';
    if (table == null) {
      _controllers = const [];
      _focusNodes = const [];
    } else {
      _controllers = _buildControllers(table);
      _focusNodes = _buildFocusNodes(table);
    }
    if (previousControllers.isNotEmpty || previousFocusNodes.isNotEmpty) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        _disposeControllers(previousControllers);
        _disposeFocusNodes(previousFocusNodes);
      });
    }
  }

  List<List<TextEditingController>> _buildControllers(NoteTable table) {
    return [
      for (final row in table.rows)
        [for (final cell in row) TextEditingController(text: cell)],
    ];
  }

  List<List<FocusNode>> _buildFocusNodes(NoteTable table) {
    return [
      for (final row in table.rows)
        [for (var column = 0; column < row.length; column++) FocusNode()],
    ];
  }

  void _disposeControllers(List<List<TextEditingController>> controllers) {
    for (final row in controllers) {
      for (final controller in row) {
        controller.dispose();
      }
    }
  }

  void _disposeFocusNodes(List<List<FocusNode>> focusNodes) {
    for (final row in focusNodes) {
      for (final node in row) {
        node.dispose();
      }
    }
  }

  void _focusCell(int row, int column) {
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted ||
          row < 0 ||
          row >= _focusNodes.length ||
          column < 0 ||
          column >= _focusNodes[row].length) {
        return;
      }
      final node = _focusNodes[row][column];
      if (!node.hasFocus) {
        node.requestFocus();
      }
    });
  }

  void _selectCell(int row, int column) {
    if (!mounted || row < 0 || row >= _focusNodes.length) {
      return;
    }
    final rowNodes = _focusNodes[row];
    if (column < 0 || column >= rowNodes.length) {
      return;
    }
    rowNodes[column].requestFocus();
    final controller = _controllers[row][column];
    controller.selection = TextSelection(
      baseOffset: 0,
      extentOffset: controller.text.length,
    );
  }

  /// Moves focus to the cell [step] positions away in reading order (Tab),
  /// wrapping inside the table instead of letting focus jump out to the
  /// surrounding note toolbar.
  void _moveCell(int row, int column, int step) {
    final table = _table;
    if (table == null) {
      return;
    }
    final total = table.rowCount * table.columnCount;
    if (total <= 0) {
      return;
    }
    final currentIndex = row * table.columnCount + column;
    final nextIndex = (currentIndex + step + total) % total;
    _selectCell(nextIndex ~/ table.columnCount, nextIndex % table.columnCount);
  }

  /// Moves focus to the cell directly below (Enter/next on mobile keyboards),
  /// wrapping to the first row and staying inside the table. A single-row
  /// table advances to the next cell like Tab.
  void _moveCellDown(int row, int column) {
    final table = _table;
    if (table == null) {
      return;
    }
    if (table.rowCount <= 1) {
      _moveCell(row, column, 1);
      return;
    }
    _selectCell((row + 1) % table.rowCount, column);
  }

  KeyEventResult _handleCellKey(int row, int column, KeyEvent event) {
    if (event is KeyUpEvent) {
      return KeyEventResult.ignored;
    }
    if (event.logicalKey == LogicalKeyboardKey.tab) {
      _moveCell(row, column, HardwareKeyboard.instance.isShiftPressed ? -1 : 1);
      return KeyEventResult.handled;
    }
    if (_blocksEditorShortcut(event)) {
      return KeyEventResult.handled;
    }
    return KeyEventResult.ignored;
  }

  /// Prevents Quill formatting shortcuts (bold, headings, lists, ...) from
  /// acting on the note while the user types in a table cell, without blocking
  /// the standard text-editing shortcuts handled by the cell itself.
  bool _blocksEditorShortcut(KeyEvent event) {
    final keyboard = HardwareKeyboard.instance;
    final primaryModifier = keyboard.isMetaPressed || keyboard.isControlPressed;
    if (!primaryModifier || keyboard.isAltPressed) {
      return false;
    }
    switch (event.logicalKey) {
      case LogicalKeyboardKey.keyA:
      case LogicalKeyboardKey.keyC:
      case LogicalKeyboardKey.keyV:
      case LogicalKeyboardKey.keyX:
      case LogicalKeyboardKey.keyY:
      case LogicalKeyboardKey.keyZ:
      case LogicalKeyboardKey.arrowLeft:
      case LogicalKeyboardKey.arrowRight:
      case LogicalKeyboardKey.arrowUp:
      case LogicalKeyboardKey.arrowDown:
      case LogicalKeyboardKey.home:
      case LogicalKeyboardKey.end:
      case LogicalKeyboardKey.pageUp:
      case LogicalKeyboardKey.pageDown:
      case LogicalKeyboardKey.backspace:
      case LogicalKeyboardKey.delete:
        return false;
    }
    return true;
  }

  void _persist(String encoded) {
    if (widget.embedContext.readOnly) {
      return;
    }
    final controller = widget.embedContext.controller;
    final offset = widget.embedContext.node.documentOffset;
    if (offset < 0 || offset >= controller.document.length) {
      return;
    }
    _replaceTextKeepingCellFocus(
      controller,
      offset,
      1,
      BlockEmbed(tableEmbedType, encoded),
      null,
    );
  }

  /// Replaces the embed while keeping focus in the table cell.
  ///
  /// On the web, Quill's raw editor requests keyboard focus on every
  /// controller notification. Without this suppression, editing a cell moves
  /// focus back to the note editor after the first keystroke and the
  /// following characters are typed into the note, outside the table. The
  /// notification still rebuilds the editor (so the embed receives its new
  /// document node), unlike `ignoreFocus: true`, which skips that rebuild and
  /// leaves a stale node offset.
  void _replaceTextKeepingCellFocus(
    QuillController controller,
    int index,
    int length,
    Object? data,
    TextSelection? selection,
  ) {
    final previous = controller.skipRequestKeyboard;
    controller.skipRequestKeyboard = true;
    try {
      controller.replaceText(index, length, data, selection);
    } finally {
      // Some platforms/paths (keyboard already considered visible) never
      // consume the flag; don't leave it armed for the next focus request.
      if (controller.skipRequestKeyboard) {
        controller.skipRequestKeyboard = previous;
      }
    }
  }

  void _onCellChanged(int row, int column, String value) {
    final current = _table;
    if (current == null) {
      return;
    }
    final updated = current.withCell(row, column, value);
    _table = updated;
    _encoded = updated.encode();
    _persist(_encoded);
  }

  void _applyStructuralChange(NoteTable updated) {
    final previousControllers = _controllers;
    final previousFocusNodes = _focusNodes;
    final nextControllers = _buildControllers(updated);
    final nextFocusNodes = _buildFocusNodes(updated);
    setState(() {
      _table = updated;
      _encoded = updated.encode();
      _controllers = nextControllers;
      _focusNodes = nextFocusNodes;
    });
    WidgetsBinding.instance.addPostFrameCallback((_) {
      _disposeControllers(previousControllers);
      _disposeFocusNodes(previousFocusNodes);
    });
    _persist(_encoded);
  }

  void _addRow() {
    final table = _table;
    if (table == null) {
      return;
    }
    _applyStructuralChange(table.addRow());
  }

  void _removeRow(int index) {
    final table = _table;
    if (table == null) {
      return;
    }
    _applyStructuralChange(table.removeRow(index));
  }

  void _addColumn() {
    final table = _table;
    if (table == null) {
      return;
    }
    _applyStructuralChange(table.addColumn());
  }

  void _removeColumn(int index) {
    final table = _table;
    if (table == null) {
      return;
    }
    _applyStructuralChange(table.removeColumn(index));
  }

  void _toggleHeaderRow() {
    final table = _table;
    if (table == null) {
      return;
    }
    _applyStructuralChange(table.withHeaderRow(!table.headerRow));
  }

  void _deleteTable() {
    if (widget.embedContext.readOnly) {
      return;
    }
    final controller = widget.embedContext.controller;
    final offset = widget.embedContext.node.documentOffset;
    final documentLength = controller.document.length;
    if (offset < 0 || offset >= documentLength) {
      return;
    }
    final plain = controller.document.toPlainText();
    final hasFollowingNewline =
        offset + 1 < plain.length && plain[offset + 1] == '\n';
    final deleteLength = hasFollowingNewline && documentLength > 2 ? 2 : 1;
    final newMaxOffset = math.max(0, documentLength - deleteLength - 1);
    _replaceTextKeepingCellFocus(
      controller,
      offset,
      deleteLength,
      '',
      TextSelection.collapsed(offset: math.min(offset, newMaxOffset)),
    );
  }

  @override
  Widget build(BuildContext context) {
    final table = _table;
    if (table == null) {
      return _InvalidTableCard(
        readOnly: widget.embedContext.readOnly,
        onDelete: _deleteTable,
      );
    }
    final palette = context.palette;
    final readOnly = widget.embedContext.readOnly;
    final actionWidth = readOnly ? 0.0 : 44.0;

    return Actions(
      actions: _cellActions,
      child: FocusTraversalGroup(
        child: Padding(
          padding: const EdgeInsets.symmetric(vertical: 6),
          child: Container(
            decoration: BoxDecoration(
              color: palette.surface,
              borderRadius: BorderRadius.circular(12),
              border: Border.all(color: palette.divider),
            ),
            clipBehavior: Clip.antiAlias,
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              mainAxisSize: MainAxisSize.min,
              children: [
                if (table.truncated)
                  Container(
                    key: const ValueKey('table-truncated-warning'),
                    padding: const EdgeInsets.symmetric(
                      horizontal: 10,
                      vertical: 6,
                    ),
                    color: Theme.of(context).colorScheme.errorContainer
                        .withValues(alpha: 0.5),
                    child: Text(
                      context.tr(
                        'Tabela reduzida para {rows} linhas e {columns} colunas (original: {originalRows} x {originalColumns}).',
                        args: {
                          'rows': maxTableRows,
                          'columns': maxTableColumns,
                          'originalRows': table.originalRowCount,
                          'originalColumns': table.originalColumnCount,
                        },
                      ),
                      style: context.texts.bodySmall?.copyWith(
                        color: Theme.of(context).colorScheme.onErrorContainer,
                      ),
                    ),
                  ),
                LayoutBuilder(
                  builder: (context, constraints) {
                    final available = constraints.maxWidth.isFinite
                        ? constraints.maxWidth
                        : 520.0;
                    // Fill the available width: the old 260px cap left a
                    // large empty strip inside the card on the right. Only
                    // tables with many columns need horizontal scrolling.
                    final cellWidth = math.max(
                      96.0,
                      (available - actionWidth) / table.columnCount,
                    );
                    final gridWidth =
                        cellWidth * table.columnCount + actionWidth;
                    return SingleChildScrollView(
                      scrollDirection: Axis.horizontal,
                      child: SizedBox(
                        width: gridWidth,
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.stretch,
                          mainAxisSize: MainAxisSize.min,
                          children: [
                            if (!readOnly)
                              _buildColumnControls(
                                context,
                                table,
                                cellWidth,
                                actionWidth,
                              ),
                            for (
                              var rowIndex = 0;
                              rowIndex < table.rowCount;
                              rowIndex++
                            )
                              _buildRow(
                                context,
                                table,
                                rowIndex,
                                cellWidth,
                                actionWidth,
                                readOnly,
                              ),
                          ],
                        ),
                      ),
                    );
                  },
                ),
                if (!readOnly) _buildTableControls(context),
              ],
            ),
          ),
        ),
      ),
    );
  }

  Widget _buildColumnControls(
    BuildContext context,
    NoteTable table,
    double cellWidth,
    double actionWidth,
  ) {
    final palette = context.palette;
    return Container(
      height: 44,
      decoration: BoxDecoration(
        color: palette.surfaceMuted.withValues(alpha: 0.45),
        border: Border(bottom: BorderSide(color: palette.divider)),
      ),
      child: Row(
        children: [
          for (var column = 0; column < table.columnCount; column++)
            Container(
              width: cellWidth,
              decoration: BoxDecoration(
                border: Border(right: BorderSide(color: palette.divider)),
              ),
              child: Center(
                child: IconButton(
                  key: ValueKey('table-remove-column-$column'),
                  tooltip: context.tr('Remover coluna'),
                  onPressed: table.columnCount > 1
                      ? () => _removeColumn(column)
                      : null,
                  icon: Icon(
                    Icons.remove_rounded,
                    size: 15,
                    color: palette.inkMuted,
                  ),
                  padding: EdgeInsets.zero,
                  visualDensity: VisualDensity.compact,
                  constraints: const BoxConstraints.tightFor(
                    width: 44,
                    height: 44,
                  ),
                ),
              ),
            ),
          if (actionWidth > 0) SizedBox(width: actionWidth),
        ],
      ),
    );
  }

  Widget _buildRow(
    BuildContext context,
    NoteTable table,
    int rowIndex,
    double cellWidth,
    double actionWidth,
    bool readOnly,
  ) {
    final palette = context.palette;
    final isHeader = table.headerRow && rowIndex == 0;
    return IntrinsicHeight(
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          for (var column = 0; column < table.columnCount; column++)
            Listener(
              behavior: HitTestBehavior.translucent,
              onPointerUp: (_) => _focusCell(rowIndex, column),
              child: ListenableBuilder(
                listenable: _focusNodes[rowIndex][column],
                builder: (context, child) {
                  final focused = _focusNodes[rowIndex][column].hasFocus;
                  return Stack(
                    fit: StackFit.passthrough,
                    children: [
                      child!,
                      if (focused)
                        Positioned.fill(
                          child: IgnorePointer(
                            child: DecoratedBox(
                              decoration: BoxDecoration(
                                border: Border.all(
                                  color: Theme.of(context).colorScheme.primary,
                                  width: 1.5,
                                ),
                              ),
                            ),
                          ),
                        ),
                    ],
                  );
                },
                child: Container(
                  width: cellWidth,
                  constraints: const BoxConstraints(minHeight: 44),
                  decoration: BoxDecoration(
                    color: isHeader ? palette.surfaceMuted : palette.surface,
                    border: Border(
                      right: BorderSide(color: palette.divider),
                      bottom: BorderSide(color: palette.divider),
                    ),
                  ),
                  child: Focus(
                    canRequestFocus: false,
                    skipTraversal: true,
                    onKeyEvent: (node, event) =>
                        _handleCellKey(rowIndex, column, event),
                    child: TextField(
                      key: ValueKey('table-cell-$rowIndex-$column'),
                      controller: _controllers[rowIndex][column],
                      focusNode: _focusNodes[rowIndex][column],
                      readOnly: readOnly,
                      maxLines: null,
                      minLines: 1,
                      keyboardType: TextInputType.multiline,
                      textInputAction: TextInputAction.next,
                      onEditingComplete: readOnly
                          ? null
                          : () => _moveCellDown(rowIndex, column),
                      style: context.texts.bodySmall?.copyWith(
                        fontSize: 13.5,
                        height: 1.35,
                        fontWeight: isHeader
                            ? FontWeight.w600
                            : FontWeight.w400,
                        color: palette.ink,
                      ),
                      decoration: const InputDecoration(
                        isDense: true,
                        border: InputBorder.none,
                        enabledBorder: InputBorder.none,
                        focusedBorder: InputBorder.none,
                        disabledBorder: InputBorder.none,
                        contentPadding: EdgeInsets.symmetric(
                          horizontal: 10,
                          vertical: 10,
                        ),
                      ),
                      onChanged: readOnly
                          ? null
                          : (value) => _onCellChanged(rowIndex, column, value),
                    ),
                  ),
                ),
              ),
            ),
          if (actionWidth > 0)
            SizedBox(
              width: actionWidth,
              child: Center(
                child: IconButton(
                  key: ValueKey('table-remove-row-$rowIndex'),
                  tooltip: context.tr('Remover linha'),
                  onPressed: table.rowCount > 1
                      ? () => _removeRow(rowIndex)
                      : null,
                  icon: Icon(
                    Icons.remove_circle_outline_rounded,
                    size: 16,
                    color: palette.inkMuted,
                  ),
                  padding: EdgeInsets.zero,
                  visualDensity: VisualDensity.compact,
                  constraints: const BoxConstraints.tightFor(
                    width: 44,
                    height: 44,
                  ),
                ),
              ),
            ),
        ],
      ),
    );
  }

  Widget _buildTableControls(BuildContext context) {
    final palette = context.palette;
    final errorColor = Theme.of(context).colorScheme.error;
    ButtonStyle compactStyle(Color color) => TextButton.styleFrom(
      foregroundColor: color,
      visualDensity: VisualDensity.compact,
      padding: const EdgeInsets.symmetric(horizontal: 6),
      minimumSize: const Size(0, 44),
      tapTargetSize: MaterialTapTargetSize.shrinkWrap,
    );

    return Container(
      padding: const EdgeInsets.fromLTRB(6, 2, 6, 2),
      decoration: BoxDecoration(
        border: Border(top: BorderSide(color: palette.divider)),
      ),
      child: Wrap(
        crossAxisAlignment: WrapCrossAlignment.center,
        spacing: 2,
        children: [
          TextButton.icon(
            key: const ValueKey('table-add-row'),
            onPressed: _table!.rowCount < maxTableRows ? _addRow : null,
            icon: const Icon(Icons.add_rounded, size: 15),
            label: Text(
              context.tr('Adicionar linha'),
              style: const TextStyle(fontSize: 11.5),
            ),
            style: compactStyle(palette.ink),
          ),
          TextButton.icon(
            key: const ValueKey('table-add-column'),
            onPressed: _table!.columnCount < maxTableColumns
                ? _addColumn
                : null,
            icon: const Icon(Icons.add_rounded, size: 15),
            label: Text(
              context.tr('Adicionar coluna'),
              style: const TextStyle(fontSize: 11.5),
            ),
            style: compactStyle(palette.ink),
          ),
          Builder(
            builder: (context) {
              final headerEnabled = _table?.headerRow ?? false;
              final primary = Theme.of(context).colorScheme.primary;
              return Tooltip(
                message: headerEnabled
                    ? context.tr('Desativar linha de cabeçalho')
                    : context.tr('Ativar linha de cabeçalho'),
                child: Semantics(
                  button: true,
                  toggled: headerEnabled,
                  label: context.tr('Linha de cabeçalho'),
                  child: TextButton.icon(
                    key: const ValueKey('table-toggle-header'),
                    onPressed: _toggleHeaderRow,
                    icon: Icon(
                      headerEnabled
                          ? Icons.check_box_rounded
                          : Icons.check_box_outline_blank_rounded,
                      size: 15,
                    ),
                    label: Text(
                      context.tr('Cabeçalho'),
                      style: const TextStyle(fontSize: 11.5),
                    ),
                    style: compactStyle(headerEnabled ? primary : palette.ink)
                        .copyWith(
                          backgroundColor: headerEnabled
                              ? WidgetStatePropertyAll(
                                  primary.withValues(alpha: 0.12),
                                )
                              : null,
                        ),
                  ),
                ),
              );
            },
          ),
          TextButton.icon(
            key: const ValueKey('table-delete'),
            onPressed: _deleteTable,
            icon: const Icon(Icons.delete_outline_rounded, size: 15),
            label: Text(
              context.tr('Remover tabela'),
              style: const TextStyle(fontSize: 11.5),
            ),
            style: compactStyle(errorColor),
          ),
        ],
      ),
    );
  }
}

class _InvalidTableCard extends StatelessWidget {
  const _InvalidTableCard({required this.readOnly, required this.onDelete});

  final bool readOnly;
  final VoidCallback onDelete;

  @override
  Widget build(BuildContext context) {
    final palette = context.palette;
    return Container(
      margin: const EdgeInsets.symmetric(vertical: 6),
      padding: const EdgeInsets.fromLTRB(12, 8, 8, 8),
      decoration: BoxDecoration(
        color: palette.surfaceMuted,
        borderRadius: BorderRadius.circular(12),
        border: Border.all(color: palette.divider),
      ),
      child: Row(
        children: [
          Icon(Icons.table_chart_outlined, size: 18, color: palette.inkMuted),
          const SizedBox(width: 8),
          Expanded(
            child: Text(
              context.tr('Tabela inválida'),
              style: context.texts.bodySmall?.copyWith(color: palette.inkMuted),
            ),
          ),
          if (!readOnly)
            TextButton(
              key: const ValueKey('table-delete'),
              onPressed: onDelete,
              child: Text(context.tr('Remover tabela')),
            ),
        ],
      ),
    );
  }
}

Future<void> showInsertTableDialog(
  BuildContext context,
  QuillController controller,
) async {
  if (controller.readOnly) {
    return;
  }
  final table = await showDialog<NoteTable>(
    context: context,
    builder: (context) => const _InsertTableDialog(),
  );
  if (table == null || !context.mounted) {
    return;
  }
  insertTableIntoController(controller, table);
}

void insertTableIntoController(QuillController controller, NoteTable table) {
  if (controller.readOnly) {
    return;
  }
  final selection = controller.selection;
  var index = selection.isValid
      ? selection.start
      : controller.document.length - 1;
  index = index.clamp(0, math.max(0, controller.document.length - 1));

  if (selection.isValid && !selection.isCollapsed) {
    controller.replaceText(
      index,
      selection.end - selection.start,
      '',
      TextSelection.collapsed(offset: index),
    );
  }

  var plain = controller.document.toPlainText();
  if (index > 0 && index <= plain.length && plain[index - 1] != '\n') {
    controller.replaceText(
      index,
      0,
      '\n',
      TextSelection.collapsed(offset: index + 1),
    );
    index += 1;
  }

  controller.replaceText(
    index,
    0,
    BlockEmbed(tableEmbedType, table.encode()),
    TextSelection.collapsed(offset: index + 1),
  );

  plain = controller.document.toPlainText();
  if (index + 1 < plain.length && plain[index + 1] != '\n') {
    controller.replaceText(
      index + 1,
      0,
      '\n',
      TextSelection.collapsed(offset: index + 2),
    );
  }

  final maxOffset = math.max(0, controller.document.length - 1);
  controller.updateSelection(
    TextSelection.collapsed(offset: math.min(index + 2, maxOffset)),
    ChangeSource.local,
  );
}

class _InsertTableDialog extends StatefulWidget {
  const _InsertTableDialog();

  @override
  State<_InsertTableDialog> createState() => _InsertTableDialogState();
}

class _InsertTableDialogState extends State<_InsertTableDialog> {
  static const _maxRows = 20;
  static const _maxColumns = 10;

  int _rows = 3;
  int _columns = 3;
  bool _headerRow = true;

  @override
  Widget build(BuildContext context) {
    final palette = context.palette;
    return AlertDialog(
      title: Text(context.tr('Inserir tabela')),
      content: SizedBox(
        width: 340,
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            _CountRow(
              label: context.tr('Linhas'),
              value: _rows,
              min: 1,
              max: _maxRows,
              minusKey: const ValueKey('table-rows-minus'),
              plusKey: const ValueKey('table-rows-plus'),
              onChanged: (value) => setState(() => _rows = value),
            ),
            const SizedBox(height: 8),
            _CountRow(
              label: context.tr('Colunas'),
              value: _columns,
              min: 1,
              max: _maxColumns,
              minusKey: const ValueKey('table-columns-minus'),
              plusKey: const ValueKey('table-columns-plus'),
              onChanged: (value) => setState(() => _columns = value),
            ),
            const SizedBox(height: 8),
            SwitchListTile(
              key: const ValueKey('table-header-switch'),
              contentPadding: EdgeInsets.zero,
              title: Text(
                context.tr('Linha de cabeçalho'),
                style: context.texts.bodySmall,
              ),
              value: _headerRow,
              onChanged: (value) => setState(() => _headerRow = value),
            ),
            const SizedBox(height: 4),
            Text(
              context.tr(
                'A tabela será inserida na posição do cursor e pode ser editada diretamente.',
              ),
              style: context.texts.bodySmall?.copyWith(
                color: palette.inkMuted,
                height: 1.4,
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
          key: const ValueKey('table-dialog-confirm'),
          onPressed: () => Navigator.of(context).pop(
            NoteTable.empty(
              rows: _rows,
              columns: _columns,
              headerRow: _headerRow,
            ),
          ),
          child: Text(context.tr('Inserir')),
        ),
      ],
    );
  }
}

class _CountRow extends StatelessWidget {
  const _CountRow({
    required this.label,
    required this.value,
    required this.min,
    required this.max,
    required this.minusKey,
    required this.plusKey,
    required this.onChanged,
  });

  final String label;
  final int value;
  final int min;
  final int max;
  final Key minusKey;
  final Key plusKey;
  final ValueChanged<int> onChanged;

  @override
  Widget build(BuildContext context) {
    return Row(
      children: [
        Expanded(child: Text(label, style: context.texts.bodyMedium)),
        IconButton(
          key: minusKey,
          tooltip: context.tr('Diminuir'),
          onPressed: value > min ? () => onChanged(value - 1) : null,
          icon: const Icon(Icons.remove_circle_outline_rounded),
        ),
        SizedBox(
          width: 28,
          child: Text(
            '$value',
            textAlign: TextAlign.center,
            style: context.texts.titleSmall,
          ),
        ),
        IconButton(
          key: plusKey,
          tooltip: context.tr('Aumentar'),
          onPressed: value < max ? () => onChanged(value + 1) : null,
          icon: const Icon(Icons.add_circle_outline_rounded),
        ),
      ],
    );
  }
}

/// Delegates an intent back to the editable text's default action so a table
/// cell keeps normal text-editing behavior instead of being overridden by the
/// surrounding Quill editor.
class _CellPassthroughAction<T extends Intent> extends Action<T> {
  @override
  bool get isActionEnabled => callingAction?.isActionEnabled ?? false;

  @override
  bool consumesKey(T intent) => callingAction?.consumesKey(intent) ?? true;

  @override
  Object? invoke(T intent) => callingAction?.invoke(intent);
}
