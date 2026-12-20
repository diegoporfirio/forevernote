import 'package:flutter/services.dart';
import 'package:flutter/widgets.dart' show KeyEventResult;
import 'package:flutter_quill/flutter_quill.dart';

bool _isChecklistAttribute(Attribute<dynamic>? attribute) {
  final value = attribute?.value;
  return value == Attribute.unchecked.value || value == Attribute.checked.value;
}

bool _isChecklistLineStart(QuillController controller, int offset) {
  final document = controller.document;
  if (offset < 0 || offset >= document.length) {
    return false;
  }
  final query = document.queryChild(offset);
  final node = query.node;
  if (node is! Line || query.offset != 0) {
    return false;
  }
  return _isChecklistAttribute(node.style.attributes[Attribute.list.key]);
}

bool _clearChecklistLine(QuillController controller, int lineStart) {
  controller.formatText(
    lineStart,
    0,
    Attribute.clone(Attribute.unchecked, null),
  );
  return true;
}

/// Clears the checklist formatting of the line at the caret.
bool removeChecklistAtCaret(QuillController controller) {
  if (controller.readOnly) {
    return false;
  }
  final selection = controller.selection;
  if (!selection.isValid || !selection.isCollapsed) {
    return false;
  }
  if (!_isChecklistLineStart(controller, selection.baseOffset)) {
    return false;
  }
  return _clearChecklistLine(controller, selection.baseOffset);
}

/// Intercepts a backspace at the beginning of a checklist line so it converts
/// the line back to a normal paragraph instead of merging with the previous
/// line (or doing nothing at the start of the document).
///
/// Returns `true` when the change was handled and the default replacement must
/// be skipped.
bool handleChecklistBackspace(
  QuillController controller,
  int index,
  int len,
  Object? data,
) {
  if (controller.readOnly || len <= 0) {
    return false;
  }
  if (data is! String || data.isNotEmpty) {
    return false;
  }
  final selection = controller.selection;
  if (!selection.isValid || !selection.isCollapsed) {
    return false;
  }
  final caret = selection.baseOffset;
  if (index + len != caret) {
    return false;
  }
  if (!_isChecklistLineStart(controller, caret)) {
    return false;
  }
  return _clearChecklistLine(controller, caret);
}

/// Hardware-keyboard counterpart of [handleChecklistBackspace].
KeyEventResult? handleChecklistKeyEvent(
  QuillController controller,
  KeyEvent event,
) {
  if (event is KeyUpEvent) {
    return null;
  }
  if (event.logicalKey != LogicalKeyboardKey.backspace) {
    return null;
  }
  final keyboard = HardwareKeyboard.instance;
  if (keyboard.isControlPressed ||
      keyboard.isAltPressed ||
      keyboard.isMetaPressed) {
    return null;
  }
  if (!removeChecklistAtCaret(controller)) {
    return null;
  }
  return KeyEventResult.handled;
}
