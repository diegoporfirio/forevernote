import 'package:flutter/services.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_quill/flutter_quill.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:forevernote/features/notes/checklist_editing.dart';

Document _document() {
  return Document.fromJson([
    {'insert': 'um'},
    {
      'insert': '\n',
      'attributes': {'list': 'unchecked'},
    },
    {'insert': 'dois'},
    {
      'insert': '\n',
      'attributes': {'list': 'unchecked'},
    },
    {'insert': 'três\n'},
  ]);
}

Style _lineStyle(QuillController controller, int offset) {
  final node = controller.document.queryChild(offset).node as Line;
  return node.style;
}

void main() {
  test('backspace at the start of a checklist line clears the checklist', () {
    final controller = QuillController(
      document: _document(),
      selection: const TextSelection.collapsed(offset: 3),
    );
    controller.onReplaceText = (index, len, data) =>
        !handleChecklistBackspace(controller, index, len, data);

    controller.replaceText(2, 1, '', const TextSelection.collapsed(offset: 2));

    expect(controller.document.toPlainText(), 'um\ndois\ntrês\n');
    expect(_lineStyle(controller, 0).attributes['list']?.value, 'unchecked');
    expect(_lineStyle(controller, 3).attributes.containsKey('list'), isFalse);
    expect(controller.selection.baseOffset, 3);
  });

  test('removeChecklistAtCaret converts a checked item to normal text', () {
    final controller = QuillController(
      document: Document.fromJson([
        {'insert': 'tarefa'},
        {
          'insert': '\n',
          'attributes': {'list': 'checked'},
        },
      ]),
      selection: const TextSelection.collapsed(offset: 0),
    );

    expect(removeChecklistAtCaret(controller), isTrue);
    expect(
      controller.getSelectionStyle().attributes.containsKey('list'),
      false,
    );
    expect(_lineStyle(controller, 0).attributes.containsKey('list'), isFalse);
    expect(controller.document.toPlainText(), 'tarefa\n');
  });

  test('does not change non-checklist lines or selected ranges', () {
    final controller = QuillController(
      document: _document(),
      selection: const TextSelection(baseOffset: 3, extentOffset: 6),
    );

    expect(handleChecklistBackspace(controller, 2, 1, ''), isFalse);
    expect(removeChecklistAtCaret(controller), isFalse);

    controller.updateSelection(
      const TextSelection.collapsed(offset: 9),
      ChangeSource.local,
    );
    expect(handleChecklistBackspace(controller, 8, 1, ''), isFalse);
    expect(removeChecklistAtCaret(controller), isFalse);
  });

  test('hardware backspace at checklist start is handled', () {
    final controller = QuillController(
      document: _document(),
      selection: const TextSelection.collapsed(offset: 0),
    );
    final event = KeyDownEvent(
      physicalKey: PhysicalKeyboardKey.backspace,
      logicalKey: LogicalKeyboardKey.backspace,
      timeStamp: Duration.zero,
    );

    expect(handleChecklistKeyEvent(controller, event), KeyEventResult.handled);
    expect(controller.document.toPlainText(), 'um\ndois\ntrês\n');
    expect(_lineStyle(controller, 0).attributes.containsKey('list'), isFalse);
    expect(_lineStyle(controller, 3).attributes['list']?.value, 'unchecked');
  });
}
