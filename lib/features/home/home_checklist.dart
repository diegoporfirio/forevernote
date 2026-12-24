import 'dart:convert';

import '../../data/app_database.dart';
import '../../l10n/app_strings.dart';

/// One checklist line parsed from a Quill Delta document.
class ChecklistLine {
  const ChecklistLine({
    required this.lineIndex,
    required this.text,
    required this.checked,
  });

  /// Zero-based visual line index in the Delta document.
  final int lineIndex;
  final String text;
  final bool checked;
}

/// An open checklist item shown on the home dashboard.
class HomeTask {
  const HomeTask({
    required this.noteId,
    required this.noteTitle,
    required this.lineIndex,
    required this.text,
  });

  final int noteId;
  final String noteTitle;
  final int lineIndex;
  final String text;
}

bool _isChecklistList(Object? value) =>
    value == 'checked' || value == 'unchecked';

/// Extracts checklist lines (`list: checked`/`unchecked`) from Delta JSON.
///
/// Block attributes live on the newline character in Quill Deltas, so the
/// parser walks the inserted text and tracks the line text until each `\n`.
List<ChecklistLine> parseChecklistLines(String content) {
  Object? decoded;
  try {
    decoded = jsonDecode(content);
  } catch (_) {
    return const [];
  }
  if (decoded is! List) {
    return const [];
  }
  final lines = <ChecklistLine>[];
  final buffer = StringBuffer();
  var lineIndex = 0;
  for (final operation in decoded) {
    if (operation is! Map) {
      continue;
    }
    final insert = operation['insert'];
    final attributes = operation['attributes'];
    if (insert is String) {
      for (var index = 0; index < insert.length; index++) {
        final char = insert[index];
        if (char != '\n') {
          buffer.write(char);
          continue;
        }
        final list = attributes is Map ? attributes['list'] : null;
        if (_isChecklistList(list)) {
          lines.add(
            ChecklistLine(
              lineIndex: lineIndex,
              text: buffer.toString().trim(),
              checked: list == 'checked',
            ),
          );
        }
        buffer.clear();
        lineIndex++;
      }
    } else if (insert is Map) {
      // Embeds occupy one position on their line; keep task text readable
      // without exposing raw embed payloads.
      buffer.write(' ');
    }
  }
  return lines;
}

/// Rewrites the checklist state of [lineIndex] while preserving the rest of
/// the Delta JSON. Returns null when the target line is missing, unreadable or
/// not a checklist line.
String? setChecklistLineChecked(
  String content, {
  required int lineIndex,
  required bool checked,
}) {
  Object? decoded;
  try {
    decoded = jsonDecode(content);
  } catch (_) {
    return null;
  }
  if (decoded is! List) {
    return null;
  }
  var currentLine = 0;
  for (var opIndex = 0; opIndex < decoded.length; opIndex++) {
    final operation = decoded[opIndex];
    if (operation is! Map) {
      continue;
    }
    final insert = operation['insert'];
    if (insert is! String) {
      continue;
    }
    for (var charIndex = 0; charIndex < insert.length; charIndex++) {
      if (insert.codeUnitAt(charIndex) != 0x0A) {
        continue;
      }
      if (currentLine != lineIndex) {
        currentLine++;
        continue;
      }
      final attributes = operation['attributes'];
      final list = attributes is Map ? attributes['list'] : null;
      if (!_isChecklistList(list)) {
        return null;
      }
      final target = checked ? 'checked' : 'unchecked';
      if (list == target) {
        return content;
      }
      final originalList = list as String;
      final replacement = <Map<String, dynamic>>[];
      final textBuffer = StringBuffer();
      void flushText() {
        if (textBuffer.isEmpty) {
          return;
        }
        final textAttributes = <String, dynamic>{};
        if (attributes is Map) {
          attributes.forEach((key, value) {
            if (key is String && key != 'list') {
              textAttributes[key] = value;
            }
          });
        }
        final textOperation = <String, dynamic>{
          'insert': textBuffer.toString(),
        };
        if (textAttributes.isNotEmpty) {
          textOperation['attributes'] = textAttributes;
        }
        replacement.add(textOperation);
        textBuffer.clear();
      }

      for (var index = 0; index < insert.length; index++) {
        final char = insert[index];
        if (char != '\n') {
          textBuffer.write(char);
          continue;
        }
        flushText();
        final lineAttributes = <String, dynamic>{};
        if (attributes is Map) {
          attributes.forEach((key, value) {
            if (key is String) {
              lineAttributes[key] = value;
            }
          });
        }
        lineAttributes['list'] = index == charIndex ? target : originalList;
        replacement.add({'insert': '\n', 'attributes': lineAttributes});
      }
      flushText();
      decoded.replaceRange(opIndex, opIndex + 1, replacement);
      return jsonEncode(decoded);
    }
  }
  return null;
}

/// Reads open checklist items from notes and completes them in place.
class HomeChecklistService {
  HomeChecklistService(this._database);

  final AppDatabase _database;

  Stream<List<HomeTask>> watchOpenTasks() {
    final cache = <int, ({int revision, List<ChecklistLine> lines})>{};
    return _database.watchNotesWithOpenChecklists().map((notes) {
      final seenIds = <int>{};
      final tasks = <HomeTask>[];
      for (final note in notes) {
        seenIds.add(note.id);
        final cached = cache[note.id];
        final lines = cached != null && cached.revision == note.revision
            ? cached.lines
            : parseChecklistLines(note.content);
        cache[note.id] = (revision: note.revision, lines: lines);
        final title = note.title.trim().isEmpty
            ? AppStrings.tr('Sem título')
            : note.title.trim();
        for (final line in lines) {
          if (!line.checked && line.text.isNotEmpty) {
            tasks.add(
              HomeTask(
                noteId: note.id,
                noteTitle: title,
                lineIndex: line.lineIndex,
                text: line.text,
              ),
            );
          }
        }
      }
      cache.removeWhere((id, _) => !seenIds.contains(id));
      return tasks;
    });
  }

  Future<bool> completeTask(HomeTask task) async {
    final note = await _database.getNote(task.noteId);
    if (note == null || note.isTrashed) {
      return false;
    }
    final updated = setChecklistLineChecked(
      note.content,
      lineIndex: task.lineIndex,
      checked: true,
    );
    if (updated == null) {
      return false;
    }
    if (updated != note.content) {
      await _database.updateNoteFields(task.noteId, content: updated);
    }
    return true;
  }
}
