import 'dart:async';

import 'package:flutter/foundation.dart';

import '../../data/app_database.dart';
import '../../l10n/app_strings.dart';
import '../../services/security/snippet_privacy_service.dart';

/// Owns the autosave, dirty-tracking and conflict-save state of a note editor.
///
/// The widget layer keeps the TextEditingController/QuillController and passes
/// snapshots through [readContent]/[readTitle]; this controller debounces
/// writes, serializes overlapping saves, stops on database failures and lets
/// the UI retry explicitly without losing the current text.
class NoteEditingController extends ChangeNotifier {
  NoteEditingController({
    required this.database,
    required this.noteId,
    required this.readContent,
    required this.readTitle,
    this.onSaved,
    this.saveDebounce = const Duration(milliseconds: 650),
    DateTime Function()? now,
  }) : _now = now ?? DateTime.now;

  final AppDatabase database;
  final int noteId;
  final String Function() readContent;
  final String Function() readTitle;
  final void Function(String content)? onSaved;
  final Duration saveDebounce;
  final DateTime Function() _now;

  Timer? _saveTimer;
  bool _saveInFlight = false;
  bool _pendingSave = false;
  Future<void>? _activeSave;
  bool _disposed = false;
  String? _disposedContent;
  String? _disposedTitle;
  bool _saving = false;
  String? _saveError;
  DateTime? _savedAt;
  String _lastSavedContent = '';
  String _lastSavedTitle = '';
  bool _readOnly = false;
  int _loadGeneration = 0;
  final List<String> _pendingEncryptionSecrets = [];

  String get lastSavedContent => _lastSavedContent;
  String get lastSavedTitle => _lastSavedTitle;
  bool get saving => _saving;
  bool get saveInFlight => _saveInFlight;
  String? get saveError => _saveError;
  DateTime? get savedAt => _savedAt;
  bool get readOnly => _readOnly;

  void setReadOnly(bool value) {
    _readOnly = value;
  }

  void loadSaved({
    required String content,
    required String title,
    bool readOnly = false,
  }) {
    _saveTimer?.cancel();
    _saveTimer = null;
    _loadGeneration++;
    _readOnly = readOnly;
    _lastSavedContent = content;
    _lastSavedTitle = title;
    _savedAt = null;
    _saveError = null;
    _saving = false;
  }

  bool editorDiffersFromSaved() {
    if (_readOnly) {
      return false;
    }
    return readContent() != _lastSavedContent || readTitle() != _lastSavedTitle;
  }

  void cancelScheduledSave() {
    _saveTimer?.cancel();
    _saveTimer = null;
  }

  void scheduleSave() {
    if (_disposed || _readOnly) {
      return;
    }
    _saveTimer?.cancel();
    _saveTimer = Timer(saveDebounce, () {
      unawaited(save());
    });
  }

  void flushSave() {
    unawaited(save());
  }

  void addEncryptionSecret(String secret) {
    _pendingEncryptionSecrets.add(secret);
  }

  Future<void> save() async {
    if (_disposed || _readOnly) {
      return;
    }
    _saveTimer?.cancel();
    _saveTimer = null;
    _pendingSave = true;
    if (_saveInFlight) {
      await _activeSave;
      if (!_disposed && editorDiffersFromSaved()) {
        await save();
      }
      return;
    }
    await _runSaveLoop();
  }

  Future<void> _runSaveLoop() async {
    _saveInFlight = true;
    final done = Completer<void>();
    _activeSave = done.future;
    try {
      while (true) {
        final String content;
        final String title;
        if (_disposed) {
          final pendingContent = _disposedContent;
          final pendingTitle = _disposedTitle;
          if (pendingContent == null ||
              pendingTitle == null ||
              (pendingContent == _lastSavedContent &&
                  pendingTitle == _lastSavedTitle)) {
            break;
          }
          content = pendingContent;
          title = pendingTitle;
          _disposedContent = null;
          _disposedTitle = null;
        } else {
          if (!_pendingSave) {
            break;
          }
          _pendingSave = false;
          content = readContent();
          title = readTitle();
          if (content == _lastSavedContent && title == _lastSavedTitle) {
            break;
          }
          _saving = true;
          _saveError = null;
          notifyListeners();
        }
        final saved = await _persist(content, title);
        if (!saved) {
          break;
        }
        if (!_disposed) {
          onSaved?.call(content);
        }
      }
    } finally {
      _saveInFlight = false;
      _activeSave = null;
      if (!_disposed) {
        _saving = false;
        notifyListeners();
      }
      if (!done.isCompleted) {
        done.complete();
      }
    }
  }

  Future<void> retrySave() async {
    if (_saveInFlight) {
      return;
    }
    cancelScheduledSave();
    await save();
  }

  Future<bool> saveBeforeConflict() async {
    cancelScheduledSave();
    await save();
    if (_disposed) {
      return false;
    }
    if (editorDiffersFromSaved()) {
      return false;
    }
    return _saveError == null;
  }

  Future<bool> _persist(String content, String title) async {
    final generation = _loadGeneration;
    final previousContent = _lastSavedContent;
    final previousTitle = _lastSavedTitle;
    final encryptionSecrets = List<String>.of(_pendingEncryptionSecrets);
    // Update the saved snapshot before awaiting the database write so the
    // stream listener does not mistake our own save for an external sync.
    _lastSavedContent = content;
    _lastSavedTitle = title;
    try {
      if (encryptionSecrets.isNotEmpty) {
        await SnippetPrivacyService(database).persistEncryptedSnippet(
          noteId: noteId,
          title: title,
          content: content,
          encryptedTexts: encryptionSecrets,
        );
        _pendingEncryptionSecrets.removeWhere(encryptionSecrets.contains);
      } else if (content != previousContent || title != previousTitle) {
        await database.updateNoteFields(noteId, title: title, content: content);
      }
      if (generation == _loadGeneration) {
        _savedAt = _now();
        _saveError = null;
      }
      return true;
    } catch (_) {
      if (generation == _loadGeneration) {
        _lastSavedContent = previousContent;
        _lastSavedTitle = previousTitle;
        _saveError = AppStrings.tr('Não foi possível salvar.');
      }
      return false;
    }
  }

  @override
  void dispose() {
    if (_disposed) {
      return;
    }
    _saveTimer?.cancel();
    _saveTimer = null;
    // Snapshot the latest edit before the widget disposes its text/quill
    // controllers. A save already in flight picks this snapshot up after the
    // active write finishes; otherwise a fire-and-forget drain persists it.
    final content = readContent();
    final title = readTitle();
    final hasPending =
        !_readOnly &&
        (content != _lastSavedContent || title != _lastSavedTitle);
    _disposed = true;
    if (hasPending) {
      _disposedContent = content;
      _disposedTitle = title;
      if (!_saveInFlight) {
        unawaited(_runSaveLoop());
      }
    }
    super.dispose();
  }
}
