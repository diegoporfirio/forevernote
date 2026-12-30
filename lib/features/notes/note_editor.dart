import 'dart:async';
import 'dart:convert';
import 'dart:math' as math;

import 'package:file_selector/file_selector.dart';
import 'package:file_saver/file_saver.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_quill/flutter_quill.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';
import 'package:url_launcher/url_launcher.dart';

import '../../core/app_theme.dart';
import '../../core/delta_utils.dart';
import '../../core/internal_links.dart';
import '../../core/safe_file_name.dart';
import 'attachment_embed.dart';
import 'attachment_viewer.dart';
import 'note_conflict_banner.dart';
import 'note_editing_controller.dart';
import 'youtube_embed.dart';
import '../../widgets/dialogs.dart';
import '../../l10n/app_strings.dart';
import '../../data/app_database.dart';
import '../../data/database_lifecycle.dart';
import '../../providers.dart';
import '../../services/docx_service.dart';
import '../../services/share_service.dart';
import '../../widgets/empty_state.dart';
import 'notes_actions.dart';
import 'encrypted_text_embed.dart';
import 'editor_toolbar.dart';
import 'checklist_editing.dart';
import 'file_drop_region.dart';
import 'note_history_dialog.dart';
import 'note_search_bar.dart';
import 'note_editor_attachments_bar.dart';
import 'note_editor_backlinks_bar.dart';
import 'note_editor_header.dart';
import 'note_editor_reminder_banner.dart';
import 'note_editor_title.dart';
import 'reminder_dialog.dart';
import 'pdf_embed.dart';
import 'safe_image_embed.dart';
import 'table_embed.dart';
import 'tag_picker_dialog.dart';

class _OpenNoteSearchIntent extends Intent {
  const _OpenNoteSearchIntent();
}

class NoteEditorPanel extends ConsumerWidget {
  const NoteEditorPanel({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final selectedId = ref.watch(selectedNoteIdProvider);
    if (selectedId == null) {
      return const EmptyEditor();
    }
    return NoteEditor(key: ValueKey(selectedId), noteId: selectedId);
  }
}

class NoteEditorPage extends StatelessWidget {
  const NoteEditorPage({super.key, required this.noteId});

  final int noteId;

  @override
  Widget build(BuildContext context) {
    final media = MediaQuery.of(context);
    final compact = media.size.width < 600;
    final keyboardVisible = media.viewInsets.bottom > 0;
    return Scaffold(
      appBar: AppBar(
        toolbarHeight: compact ? 44 : kToolbarHeight,
        titleSpacing: compact ? 0 : null,
        leading: IconButton(
          icon: Icon(Icons.arrow_back, size: compact ? 20 : 24),
          onPressed: () {
            if (context.canPop()) {
              context.pop();
            } else {
              context.go('/');
            }
          },
        ),
        title: Text(
          context.tr('Nota'),
          style: Theme.of(context).textTheme.titleMedium
              ?.copyWith(fontSize: compact ? 15 : null),
        ),
      ),
      body: NoteEditor(
        key: ValueKey(noteId),
        noteId: noteId,
        isPage: true,
        keyboardVisible: keyboardVisible,
      ),
    );
  }
}

class EmptyEditor extends StatelessWidget {
  const EmptyEditor({super.key});

  @override
  Widget build(BuildContext context) {
    return EmptyState(
      icon: Icons.article_outlined,
      title: context.tr('Selecione uma nota'),
      message: context.tr(
        'Escolha uma nota ao lado ou crie uma nova para começar a escrever.',
      ),
    );
  }
}

class NoteEditor extends ConsumerStatefulWidget {
  const NoteEditor({
    super.key,
    required this.noteId,
    this.isPage = false,
    this.keyboardVisible = false,
    this.pickFile,
    this.pickFiles,
    this.pdfViewerBuilder,
  });

  final int noteId;
  final bool isPage;
  final bool keyboardVisible;
  final Future<XFile?> Function()? pickFile;
  final Future<List<XFile>> Function()? pickFiles;
  final Widget Function(Attachment attachment)? pdfViewerBuilder;

  @override
  ConsumerState<NoteEditor> createState() => _NoteEditorState();
}

class _NoteEditorState extends ConsumerState<NoteEditor> {
  late final AppDatabase _database;
  late final NoteEditingController _editing;
  final _titleController = TextEditingController();
  final _titleFocusNode = FocusNode();
  final _focusNode = FocusNode();
  final _scrollController = ScrollController();
  final _searchBarKey = GlobalKey<NoteSearchBarState>();
  QuillController? _quill;
  StreamSubscription<DocChange>? _quillChanges;
  bool _searchOpen = false;
  int? _loadedNoteId;
  bool _initializing = false;
  bool _busyMedia = false;
  bool _syncingFromNote = false;
  bool _disposed = false;
  late final AppLifecycleListener _lifecycle;

  String _currentContent() {
    final quill = _quill;
    if (quill == null) {
      return _editing.lastSavedContent;
    }
    return stripInternalLinks(jsonEncode(quill.document.toDelta().toJson()));
  }

  Future<void> _flushBeforeSuspend() async {
    if (_disposed || _editing.readOnly) {
      return;
    }
    await _editing.save();
  }

  @override
  void initState() {
    super.initState();
    _database = ref.read(databaseProvider);
    _editing = NoteEditingController(
      database: _database,
      noteId: widget.noteId,
      readContent: _currentContent,
      readTitle: () => _titleController.text,
      onSaved: (content) {
        if (!mounted || _disposed) {
          return;
        }
        // Plain-text edits are indexed by note_search triggers; only inline
        // images need the image text pipeline updated after a save.
        if (!content.contains('data:image/') && !content.contains('fnmedia:')) {
          return;
        }
        unawaited(
          ref
              .read(searchIndexServiceProvider)
              .indexInlineImagesForNote(widget.noteId),
        );
      },
    )..addListener(_onEditingChanged);
    _titleController.addListener(_scheduleSave);
    DatabaseLifecycle.instance.addBeforeSuspend(_flushBeforeSuspend);
    _lifecycle = AppLifecycleListener(
      onStateChange: (state) {
        if (state == AppLifecycleState.inactive ||
            state == AppLifecycleState.hidden ||
            state == AppLifecycleState.paused) {
          if (!_disposed && !_editing.readOnly) {
            unawaited(_editing.save());
          }
        }
      },
    );
  }

  void _onEditingChanged() {
    if (mounted && !_disposed) {
      setState(() {});
    }
  }

  @override
  void dispose() {
    _disposed = true;
    DatabaseLifecycle.instance.removeBeforeSuspend(_flushBeforeSuspend);
    _lifecycle.dispose();
    // Snapshot and persist while the title/quill controllers are still alive.
    _editing.removeListener(_onEditingChanged);
    _editing.dispose();
    _titleController.removeListener(_scheduleSave);
    _titleController.dispose();
    _titleFocusNode.dispose();
    _quillChanges?.cancel();
    _quillChanges = null;
    final quill = _quill;
    _quill = null;
    quill?.dispose();
    _focusNode.dispose();
    _scrollController.dispose();
    super.dispose();
  }

  int _initializeToken = 0;

  void _initialize(Note note, {bool force = false}) {
    if (!force && _loadedNoteId == note.id) {
      return;
    }
    final token = ++_initializeToken;
    _prepareLoadedContent(note).then(
      (content) {
        if (!mounted || _disposed || token != _initializeToken) {
          return;
        }
        _applyLoadedNote(note, content);
      },
      onError: (Object _) {
        // Degrade to the raw content instead of staying on the spinner
        // forever when hydration or the link index cannot be loaded.
        if (!mounted || _disposed || token != _initializeToken) {
          return;
        }
        _applyLoadedNote(note, note.content);
      },
    );
  }

  Future<String> _prepareLoadedContent(Note note) async {
    // Inline images can live as lazy `fnmedia:` references after a sync or
    // restore; hydrate them (downloading missing blobs on demand) before
    // handing the Delta to the editor.
    final hydrated = await _database.hydrateContentMedia(note.content);
    if (!hydrated.contains('[[')) {
      return hydrated;
    }
    return _loadInternalLinksContent(hydrated);
  }

  Future<String> _loadInternalLinksContent(String content) async {
    final notes = await _database.noteTitleTargets();
    final byTitle = <String, int>{};
    for (final note in notes) {
      final title = note.title.trim().toLowerCase();
      if (title.isNotEmpty) {
        byTitle.putIfAbsent(title, () => note.id);
      }
    }
    return annotateInternalLinks(
      content,
      (title) => byTitle[title.trim().toLowerCase()],
    );
  }

  void _applyLoadedNote(Note note, String annotatedContent) {
    _editing.cancelScheduledSave();
    final previousQuill = _quill;
    _quillChanges?.cancel();
    _quillChanges = null;
    previousQuill?.dispose();
    final document = _documentFromJson(annotatedContent);
    final controller = QuillController(
      document: document,
      selection: const TextSelection.collapsed(offset: 0),
    );
    controller.onReplaceText = (index, len, data) {
      if (handleChecklistBackspace(controller, index, len, data)) {
        return false;
      }
      return true;
    };
    _quill = controller;
    // Selection/cursor moves also notify ChangeNotifier listeners; only
    // document changes should schedule an autosave and serialize the Delta.
    _quillChanges = controller.changes.listen((change) {
      if (change.source == ChangeSource.local) {
        _scheduleSave();
      }
    });
    _quill!.readOnly = note.isTrashed;
    _titleController.text = note.title;
    _titleController.selection = TextSelection.collapsed(
      offset: note.title.length,
    );
    // Snapshot the normalized/hydrated Delta currently inside _quill so
    // opening a note with fnmedia: references or Quill-normalized ops does
    // not immediately mark the editor dirty and trigger phantom writes.
    _editing.loadSaved(
      content: _currentContent(),
      title: note.title,
      readOnly: note.isTrashed,
    );
    _loadedNoteId = note.id;
    _initializing = false;
    _searchOpen = false;
    if (mounted) {
      setState(() {});
      if (note.title.trim().isEmpty && !note.isTrashed) {
        WidgetsBinding.instance.addPostFrameCallback((_) {
          if (mounted) {
            _titleFocusNode.requestFocus();
          }
        });
      }
    }
  }

  void _openSearch() {
    if (_searchOpen) {
      _searchBarKey.currentState?.focus();
      return;
    }
    setState(() => _searchOpen = true);
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted) {
        _searchBarKey.currentState?.focus();
      }
    });
  }

  void _closeSearch() {
    if (!_searchOpen) {
      return;
    }
    setState(() => _searchOpen = false);
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted) {
        _focusNode.requestFocus();
      }
    });
  }

  Document _documentFromJson(String content) {
    try {
      final decoded = jsonDecode(content);
      if (decoded is List) {
        return Document.fromJson(decoded.cast<dynamic>());
      }
    } catch (_) {
      // Invalid content: start empty.
    }
    return Document();
  }

  void _scheduleSave() {
    if (_loadedNoteId != widget.noteId) {
      return;
    }
    _editing.scheduleSave();
  }

  Future<void> _save() async {
    if (_quill == null) {
      return;
    }
    await _editing.save();
  }

  bool _editorDiffersFromSaved(QuillController controller) {
    // Internal links are annotated in memory and stripped before saving, so
    // compare the same normalized representation stored in lastSavedContent.
    final content = stripInternalLinks(
      jsonEncode(controller.document.toDelta().toJson()),
    );
    return content != _editing.lastSavedContent ||
        _titleController.text != _editing.lastSavedTitle;
  }

  Future<void> _retrySave() => _editing.retrySave();

  Future<void> _duplicateNote(Note note) async {
    if (note.isTrashed || _disposed) {
      return;
    }
    // Flush pending typing/title edits before cloning the database row.
    await _save();
    if (!mounted) {
      return;
    }
    if (_editing.saveError != null) {
      showAppSnack(context, _editing.saveError!, error: true);
      return;
    }
    await duplicateNote(
      ref,
      context,
      note,
      titleOverride: _titleController.text,
    );
  }

  Future<bool> _saveBeforeConflict() async {
    if (_disposed) {
      return false;
    }
    return _editing.saveBeforeConflict();
  }

  Future<void> _reloadNote() async {
    try {
      final note = await _database.getNote(widget.noteId);
      if (note != null && mounted) {
        _initialize(note, force: true);
      }
    } catch (_) {
      if (mounted) {
        showAppSnack(
          context,
          context.tr('Não foi possível recarregar a nota.'),
          error: true,
        );
      }
    }
  }

  Future<void> _reloadIfEditorClean() async {
    final controller = _quill;
    if (controller == null) {
      return;
    }
    if (_editorDiffersFromSaved(controller)) {
      return;
    }
    await _reloadNote();
  }

  Future<void> _syncFromNote() async {
    if (_syncingFromNote) {
      return;
    }
    final session = ref.read(vaultControllerProvider).session;
    if (session == null) {
      if (mounted) {
        showAppSnack(
          context,
          context.tr('Desbloqueie o cofre primeiro.'),
          error: true,
        );
      }
      return;
    }
    final backup = ref.read(backupControllerProvider);
    if (!backup.configured || !backup.connected) {
      if (mounted) {
        showAppSnack(
          context,
          context.tr(
            'Conecte o Google Drive em Configurações → Backup para sincronizar.',
          ),
          error: true,
        );
      }
      return;
    }
    setState(() => _syncingFromNote = true);
    try {
      // Persist the note being edited before merging the cloud so this sync
      // uploads the current content and the editor can safely reload after.
      await _save();
      if (!mounted) {
        return;
      }
      if (_editing.saveError != null) {
        showAppSnack(context, _editing.saveError!, error: true);
        return;
      }
      final ok = await ref
          .read(backupControllerProvider.notifier)
          .syncNote(session, widget.noteId);
      if (!mounted) {
        return;
      }
      await _reloadIfEditorClean();
      if (!mounted) {
        return;
      }
      if (ok) {
        final message =
            ref.read(backupControllerProvider).message ??
            context.tr('Sincronização concluída.');
        showAppSnack(context, message);
      } else {
        final error = ref.read(backupControllerProvider).error;
        if (error != null) {
          showAppSnack(context, error, error: true);
        } else if (!ref.read(backupControllerProvider).busy) {
          showAppSnack(
            context,
            context.tr('Não foi possível sincronizar.'),
            error: true,
          );
        }
      }
    } finally {
      if (mounted) {
        setState(() => _syncingFromNote = false);
      }
    }
  }

  Future<void> _encryptSelection(QuillController controller) async {
    final encryptedText = await showEncryptSnippetDialog(
      context,
      controller,
      crypto: ref.read(snippetCryptoProvider),
      onManageBackups: () {
        if (mounted) {
          unawaited(context.push('/backup'));
        }
      },
    );
    if (encryptedText == null || !mounted) {
      return;
    }
    _editing.addEncryptionSecret(encryptedText);
    _editing.cancelScheduledSave();
    await _editing.save();
  }

  Future<void> _insertImage() async {
    final typeGroup = XTypeGroup(
      label: AppStrings.tr('Imagens'),
      extensions: ['jpg', 'jpeg', 'png', 'gif', 'webp', 'heic', 'heif'],
      mimeTypes: [
        'image/jpeg',
        'image/png',
        'image/gif',
        'image/webp',
        'image/heic',
        'image/heif',
      ],
    );
    final file = widget.pickFile != null
        ? await widget.pickFile!()
        : await openFile(acceptedTypeGroups: [typeGroup]);
    if (file == null || !mounted) {
      return;
    }
    setState(() => _busyMedia = true);
    try {
      final dataUri = await ref
          .read(attachmentServiceProvider)
          .imageDataUri(file);
      final controller = _quill;
      if (controller == null) {
        return;
      }
      final offset = controller.selection.baseOffset >= 0
          ? controller.selection.baseOffset
          : controller.document.length;
      final insertOffset = math.min(offset, controller.document.length);
      controller.document.insert(insertOffset, BlockEmbed.image(dataUri));
      controller.updateSelection(
        TextSelection.collapsed(offset: insertOffset + 1),
        ChangeSource.local,
      );
      _scheduleSave();
      await _save();
    } on Exception catch (error) {
      if (mounted) {
        showAppSnack(context, error.toString(), error: true);
      }
    } finally {
      if (mounted) {
        setState(() => _busyMedia = false);
      }
    }
  }

  Future<List<XFile>> _pickAttachmentFiles() async {
    final pickFiles = widget.pickFiles;
    if (pickFiles != null) {
      return pickFiles();
    }
    final pickFile = widget.pickFile;
    if (pickFile != null) {
      final file = await pickFile();
      return file == null ? const <XFile>[] : <XFile>[file];
    }
    final typeGroup = XTypeGroup(label: AppStrings.tr('Anexos'));
    return openFiles(acceptedTypeGroups: [typeGroup]);
  }

  Future<void> _attachFile() async {
    final files = await _pickAttachmentFiles();
    if (!mounted) {
      return;
    }
    await _attachFiles(files);
  }

  Future<void> _attachFiles(List<XFile> files) async {
    if (files.isEmpty || !mounted) {
      return;
    }
    setState(() => _busyMedia = true);
    final attached = <Attachment>[];
    final failures = <String>[];
    try {
      final service = ref.read(attachmentServiceProvider);
      for (final file in files) {
        if (!mounted) {
          return;
        }
        try {
          final attachment = await service.addFile(
            noteId: widget.noteId,
            file: file,
          );
          if (attachment != null) {
            attached.add(attachment);
          }
        } catch (error) {
          failures.add('${file.name}: $error');
        }
      }
      if (!mounted) {
        return;
      }
      final controller = _quill;
      if (attached.isNotEmpty && controller != null) {
        for (final attachment in attached) {
          if (isPdfAttachment(attachment.mimeType, attachment.name)) {
            insertPdfAttachmentEmbed(controller, attachment.id);
          } else {
            insertAttachmentEmbed(controller, attachment.id);
          }
        }
        _scheduleSave();
        await _save();
      }
      if (!mounted) {
        return;
      }
      if (failures.isNotEmpty) {
        showAppSnack(
          context,
          context.tr(
            'Não foi possível anexar: {error}',
            args: {'error': failures.join('; ')},
          ),
          error: true,
        );
      } else if (attached.isNotEmpty) {
        showAppSnack(
          context,
          attached.length == 1
              ? context.tr('Anexo adicionado.')
              : context.tr(
                  '{count} anexos adicionados.',
                  args: {'count': attached.length},
                ),
        );
      }
    } catch (error) {
      if (mounted) {
        showAppSnack(context, error.toString(), error: true);
      }
    } finally {
      if (mounted) {
        setState(() => _busyMedia = false);
      }
    }
  }

  Future<void> _shareHtml() async {
    final controller = _quill;
    if (controller == null) {
      return;
    }
    final title = _titleController.text.trim();
    final html = ref
        .read(htmlServiceProvider)
        .exportDelta(
          jsonEncode(controller.document.toDelta().toJson()),
          title: title.isEmpty ? context.tr('Nota') : title,
        );
    if (html.trim().isEmpty) {
      if (mounted) {
        showAppSnack(
          context,
          context.tr(
            'Não foi possível exportar: {error}',
            args: {'error': AppStrings.tr('resultado vazio')},
          ),
          error: true,
        );
      }
      return;
    }
    await _shareBytes(
      name: '${_safeFileName(title.isEmpty ? context.tr('nota') : title)}.html',
      bytes: utf8.encode(html),
      mimeType: 'text/html',
      title: title,
    );
  }

  Future<void> _sharePdf() async {
    final controller = _quill;
    if (controller == null) {
      return;
    }
    final title = _titleController.text.trim();
    setState(() => _busyMedia = true);
    try {
      final bytes = await ref
          .read(pdfServiceProvider)
          .exportDelta(
            jsonEncode(controller.document.toDelta().toJson()),
            title: title.isEmpty ? AppStrings.tr('Nota') : title,
          );
      await _shareBytes(
        name:
            '${_safeFileName(title.isEmpty ? AppStrings.tr('nota') : title)}.pdf',
        bytes: bytes,
        mimeType: 'application/pdf',
        title: title,
      );
    } catch (error) {
      if (mounted) {
        showAppSnack(
          context,
          context.tr(
            'Não foi possível compartilhar o PDF: {error}',
            args: {'error': error},
          ),
          error: true,
        );
      }
    } finally {
      if (mounted) {
        setState(() => _busyMedia = false);
      }
    }
  }

  /// Anchor rect for the iPad share popover; null is only safe on phones.
  Rect? get _shareOrigin {
    if (!mounted) {
      return null;
    }
    final box = context.findRenderObject();
    if (box is! RenderBox || !box.hasSize) {
      return null;
    }
    final offset = box.localToGlobal(Offset.zero);
    return offset & box.size;
  }

  Future<void> _shareBytes({
    required String name,
    required List<int> bytes,
    required String mimeType,
    required String title,
  }) async {
    try {
      await ref
          .read(shareServiceProvider)
          .shareFile(
            file: ShareFileData(
              name: name,
              bytes: Uint8List.fromList(bytes),
              mimeType: mimeType,
            ),
            title: title.isEmpty ? null : title,
            sharePositionOrigin: _shareOrigin,
          );
    } catch (error) {
      if (mounted) {
        showAppSnack(
          context,
          context.tr(
            'Não foi possível compartilhar: {error}',
            args: {'error': error},
          ),
          error: true,
        );
      }
    }
  }

  Future<void> _shareNote() async {
    final controller = _quill;
    if (controller == null) {
      return;
    }
    try {
      await ref
          .read(shareServiceProvider)
          .shareNote(
            title: _titleController.text,
            body: plainTextFromDeltaJson(
              jsonEncode(controller.document.toDelta().toJson()),
            ),
            sharePositionOrigin: _shareOrigin,
          );
    } catch (error) {
      if (mounted) {
        showAppSnack(
          context,
          context.tr(
            'Não foi possível compartilhar: {error}',
            args: {'error': error},
          ),
          error: true,
        );
      }
    }
  }

  Future<void> _showHistory(Note note) async {
    await _save();
    if (!mounted) {
      return;
    }
    final restored = await showNoteHistoryDialog(context, ref, note.id);
    if (!restored || !mounted) {
      return;
    }
    final updated = await _database.getNote(note.id);
    if (updated == null || !mounted) {
      return;
    }
    _loadedNoteId = null;
    _initialize(updated);
  }

  Future<void> _deleteReminder(Reminder reminder) async {
    final confirmed = await showConfirmDialog(
      context,
      title: context.tr('Remover lembrete?'),
      message: context.tr('O aviso não será mais exibido.'),
      confirmLabel: context.tr('Remover'),
      destructive: true,
    );
    if (!confirmed || !mounted) {
      return;
    }
    try {
      await ref.read(reminderServiceProvider).delete(reminder);
    } catch (error) {
      if (mounted) {
        showAppSnack(
          context,
          context.tr(
            'Não foi possível concluir a ação: {error}',
            args: {'error': error},
          ),
          error: true,
        );
      }
    }
  }

  Future<void> _completeReminder(Reminder reminder) async {
    try {
      await ref.read(reminderServiceProvider).complete(reminder);
    } catch (error) {
      if (mounted) {
        showAppSnack(
          context,
          context.tr(
            'Não foi possível concluir a ação: {error}',
            args: {'error': error},
          ),
          error: true,
        );
      }
    }
  }

  Future<void> _saveAsTemplate() async {
    final controller = _quill;
    if (controller == null) {
      return;
    }
    final title = _titleController.text.trim();
    final name = await showTextPromptDialog(
      context,
      title: context.tr('Salvar como modelo'),
      label: context.tr('Nome do modelo'),
      initialValue: title.isEmpty ? context.tr('Meu modelo') : title,
      confirmLabel: context.tr('Salvar modelo'),
    );
    if (name == null || !mounted) {
      return;
    }
    try {
      await ref
          .read(databaseProvider)
          .createTemplate(
            name: name,
            title: title,
            content: jsonEncode(controller.document.toDelta().toJson()),
          );
    } catch (_) {
      if (mounted) {
        showAppSnack(
          context,
          context.tr('Não foi possível salvar o modelo.'),
          error: true,
        );
      }
      return;
    }
    if (mounted) {
      showAppSnack(
        context,
        context.tr('Modelo "{name}" salvo.', args: {'name': name}),
      );
    }
  }

  Future<void> _exportPdf() async {
    final controller = _quill;
    if (controller == null) {
      return;
    }
    final delta = jsonEncode(controller.document.toDelta().toJson());
    final title = _titleController.text.trim();
    setState(() => _busyMedia = true);
    try {
      final bytes = await ref
          .read(pdfServiceProvider)
          .exportDelta(
            delta,
            title: title.isEmpty ? AppStrings.tr('Nota') : title,
          );
      final name = _safeFileName(title.isEmpty ? AppStrings.tr('nota') : title);
      final saved = await FileSaver.instance.saveAs(
        name: name,
        bytes: bytes,
        fileExtension: 'pdf',
        mimeType: MimeType.pdf,
      );
      if (mounted && saved != null && saved.isNotEmpty) {
        showAppSnack(context, context.tr('Nota exportada em PDF.'));
      }
    } catch (error) {
      if (mounted) {
        showAppSnack(
          context,
          context.tr(
            'Não foi possível gerar o PDF: {error}',
            args: {'error': error},
          ),
          error: true,
        );
      }
    } finally {
      if (mounted) {
        setState(() => _busyMedia = false);
      }
    }
  }

  Future<void> _exportWord() async {
    final controller = _quill;
    if (controller == null) {
      return;
    }
    final delta = jsonEncode(controller.document.toDelta().toJson());
    final title = _titleController.text.trim();
    setState(() => _busyMedia = true);
    try {
      final bytes = ref
          .read(docxServiceProvider)
          .exportDelta(
            delta,
            title: title.isEmpty ? AppStrings.tr('Nota') : title,
          );
      final name = _safeFileName(title.isEmpty ? AppStrings.tr('nota') : title);
      final saved = await FileSaver.instance.saveAs(
        name: name,
        bytes: bytes,
        fileExtension: 'docx',
        mimeType: MimeType.custom,
        customMimeType: DocxService.docxMimeType,
      );
      if (mounted && saved != null && saved.isNotEmpty) {
        showAppSnack(context, context.tr('Nota exportada em Word.'));
      }
    } catch (error) {
      if (mounted) {
        showAppSnack(
          context,
          context.tr(
            'Não foi possível exportar o Word: {error}',
            args: {'error': error},
          ),
          error: true,
        );
      }
    } finally {
      if (mounted) {
        setState(() => _busyMedia = false);
      }
    }
  }

  Future<void> _exportHtml() async {
    final controller = _quill;
    if (controller == null) {
      return;
    }
    final delta = jsonEncode(controller.document.toDelta().toJson());
    final title = _titleController.text.trim();
    try {
      final html = ref
          .read(htmlServiceProvider)
          .exportDelta(
            delta,
            title: title.isEmpty ? context.tr('Nota') : title,
          );
      final name = _safeFileName(title.isEmpty ? AppStrings.tr('nota') : title);
      final saved = await FileSaver.instance.saveAs(
        name: name,
        bytes: utf8.encode(html),
        fileExtension: 'html',
        mimeType: MimeType.custom,
        customMimeType: 'text/html',
      );
      if (mounted && saved != null && saved.isNotEmpty) {
        showAppSnack(context, context.tr('Nota exportada em HTML.'));
      }
    } catch (error) {
      if (mounted) {
        showAppSnack(
          context,
          context.tr(
            'Não foi possível exportar: {error}',
            args: {'error': error},
          ),
          error: true,
        );
      }
    }
  }

  Future<void> _exportMarkdown() async {
    final controller = _quill;
    if (controller == null) {
      return;
    }
    final delta = jsonEncode(controller.document.toDelta().toJson());
    try {
      final markdown = ref.read(markdownServiceProvider).exportDelta(delta);
      final title = _titleController.text.trim();
      final name = _safeFileName(title.isEmpty ? AppStrings.tr('nota') : title);
      final saved = await FileSaver.instance.saveAs(
        name: name,
        bytes: utf8.encode(markdown),
        fileExtension: 'md',
        mimeType: MimeType.text,
      );
      if (mounted && saved != null && saved.isNotEmpty) {
        showAppSnack(context, context.tr('Nota exportada em Markdown.'));
      }
    } catch (error) {
      if (mounted) {
        showAppSnack(
          context,
          context.tr(
            'Não foi possível exportar: {error}',
            args: {'error': error},
          ),
          error: true,
        );
      }
    }
  }

  String _safeFileName(String input) {
    return safeAttachmentFileName(input, fallback: AppStrings.tr('nota'));
  }

  Future<void> _toggleTrash(Note note) async {
    final toggled = await toggleNoteTrash(ref, context, note);
    if (!mounted || !toggled) {
      return;
    }
    if (widget.isPage && note.isTrashed == false) {
      context.pop();
    }
  }

  Future<void> _deleteNote(Note note) async {
    final deleted = await deleteNotePermanently(ref, context, note);
    if (!mounted || !deleted) {
      return;
    }
    if (widget.isPage && context.canPop()) {
      context.pop();
    }
  }

  void _openLinkedNote(int linkedNoteId) {
    if (!widget.isPage) {
      final currentList = ref.read(notesListProvider).value;
      if (currentList != null &&
          !currentList.any((item) => item.id == linkedNoteId)) {
        // Clear any restricting notebook/tag filter so the linked note is not
        // evicted from the split-view editor on the next autosave.
        ref.read(notesFilterProvider.notifier).showAll();
      }
    }
    ref.read(selectedNoteIdProvider.notifier).select(linkedNoteId);
    if (widget.isPage) {
      unawaited(context.push('/note/$linkedNoteId'));
    }
  }

  Future<void> _restore(Note note) async {
    try {
      await ref.read(databaseProvider).setTrashed(note.id, false);
    } catch (_) {
      if (mounted) {
        showAppSnack(
          context,
          context.tr('Não foi possível restaurar a nota.'),
          error: true,
        );
      }
    }
  }

  Future<Attachment?> _loadAttachmentForAction(String id) async {
    final full = await _database.getAttachment(id);
    if (full == null) {
      return null;
    }
    if (full.cached && (full.bytes.isNotEmpty || full.size == 0)) {
      return full;
    }
    if (mounted) {
      showAppSnack(
        context,
        context.tr('Conecte-se ao Google Drive para baixar este anexo.'),
        error: true,
      );
    }
    return null;
  }

  Future<void> _removeTag(Note note, Tag tag) async {
    final current = ref.read(noteTagsProvider(note.id)).value ?? const <Tag>[];
    try {
      await ref
          .read(databaseProvider)
          .setNoteTags(
            note.id,
            current.where((item) => item.id != tag.id).map((item) => item.id),
          );
    } catch (_) {
      if (mounted) {
        showAppSnack(
          context,
          context.tr('Não foi possível remover a tag.'),
          error: true,
        );
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    final noteAsync = ref.watch(noteByIdProvider(widget.noteId));
    final note = noteAsync.value;

    ref.listen<AsyncValue<Note?>>(noteByIdProvider(widget.noteId), (_, next) {
      final value = next.value;
      if (value != null && _loadedNoteId != value.id && !_initializing) {
        _initializing = true;
        WidgetsBinding.instance.addPostFrameCallback((_) {
          if (mounted) {
            _initialize(value);
          }
        });
      }
      // Show content merged from the cloud when the note was not being edited.
      // Unsaved local text is never discarded by a background sync.
      if (value != null &&
          _loadedNoteId == value.id &&
          (dehydrateInlineImages(value.content) !=
                  dehydrateInlineImages(_editing.lastSavedContent) ||
              value.title != _editing.lastSavedTitle)) {
        final controller = _quill;
        if (controller != null &&
            !_editing.saveInFlight &&
            !_editorDiffersFromSaved(controller)) {
          WidgetsBinding.instance.addPostFrameCallback((_) {
            if (mounted && !_disposed) {
              _initialize(value, force: true);
            }
          });
        }
      }
      if (next.hasValue && next.value == null && _loadedNoteId != null) {
        if (widget.isPage && mounted && context.canPop()) {
          WidgetsBinding.instance.addPostFrameCallback((_) {
            if (mounted && context.canPop()) {
              context.pop();
            }
          });
        }
      }
    });

    if (note == null) {
      if (noteAsync.isLoading) {
        return const Center(child: CircularProgressIndicator());
      }
      return EmptyState(
        icon: Icons.article_outlined,
        title: context.tr('Nota não encontrada'),
        message: context.tr('Ela pode ter sido excluída em outro lugar.'),
      );
    }

    if (_loadedNoteId != note.id && !_initializing) {
      _initializing = true;
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted) {
          _initialize(note);
        }
      });
    }

    if (_loadedNoteId != note.id) {
      return const Center(child: CircularProgressIndicator());
    }

    final quill = _quill!;
    quill.readOnly = note.isTrashed;
    _editing.setReadOnly(note.isTrashed);
    final palette = context.palette;
    final notebooks = ref.watch(notebooksProvider).value ?? const [];
    final noteTags = ref.watch(noteTagsProvider(note.id)).value ?? const [];
    final attachments =
        ref.watch(attachmentsProvider(note.id)).value ?? const [];
    final reminders =
        ref.watch(noteRemindersProvider(note.id)).value ?? const [];
    final backlinks = note.title.trim().isEmpty
        ? const <Note>[]
        : (ref
                  .watch(
                    backlinksProvider((
                      title: note.title,
                      excludeNoteId: note.id,
                    )),
                  )
                  .value ??
              const <Note>[]);
    final notebook = notebooks
        .where((n) => n.id == note.notebookId)
        .firstOrNull;

    final keyboardVisible = widget.keyboardVisible;
    final syncBusy = ref.watch(
      backupControllerProvider.select((state) => state.busy),
    );

    // Compact derives from the editor pane width — in split layouts the
    // pane can be narrow even on a wide window.
    return FileDropRegion(
      enabled: !note.isTrashed,
      onFilesDropped: _attachFiles,
      child: LayoutBuilder(
        builder: (context, constraints) {
          final compact = constraints.maxWidth < 600;
          final compactKeyboard = compact && keyboardVisible;
          return Container(
            color: palette.paper,
            child: Column(
              children: [
                if (!compactKeyboard)
                  EditorHeader(
                    note: note,
                    notebook: notebook,
                    notebooks: notebooks,
                    tags: noteTags,
                    saving: _editing.saving,
                    saveError: _editing.saveError,
                    savedAt: _editing.savedAt,
                    onRetrySave: _retrySave,
                    compact: compact,
                    syncing: _syncingFromNote || syncBusy,
                    onSync: _syncFromNote,
                    onTogglePin: () =>
                        ref.read(databaseProvider).togglePinned(note),
                    onSearch: _openSearch,
                    onMove: (notebookId) => ref
                        .read(databaseProvider)
                        .setNoteNotebook(note.id, notebookId),
                    onDuplicate: () => _duplicateNote(note),
                    onTags: () =>
                        showTagPickerDialog(context, ref, note.id, noteTags),
                    onRemoveTag: (tag) => _removeTag(note, tag),
                    onExport: _exportMarkdown,
                    onExportHtml: _exportHtml,
                    onExportPdf: _exportPdf,
                    onExportWord: _exportWord,
                    onSaveTemplate: _saveAsTemplate,
                    onHistory: () => _showHistory(note),
                    onReminder: () => showReminderDialog(context, ref, note),
                    onShare: _shareNote,
                    onShareHtml: _shareHtml,
                    onSharePdf: _sharePdf,
                    onTrash: () => _toggleTrash(note),
                    onDelete: () => _deleteNote(note),
                    onRestore: () => _restore(note),
                  ),
                if (note.isTrashed)
                  Container(
                    width: double.infinity,
                    color: palette.surfaceMuted,
                    padding: const EdgeInsets.symmetric(
                      horizontal: 32,
                      vertical: 10,
                    ),
                    child: Row(
                      children: [
                        Icon(
                          Icons.delete_outline,
                          size: 16,
                          color: palette.inkMuted,
                        ),
                        const SizedBox(width: 8),
                        Expanded(
                          child: Text(
                            context.tr('Esta nota está na lixeira.'),
                            style: context.texts.bodySmall?.copyWith(
                              color: palette.inkMuted,
                            ),
                          ),
                        ),
                        TextButton(
                          onPressed: () => _restore(note),
                          child: Text(context.tr('Restaurar')),
                        ),
                        TextButton(
                          onPressed: () => _deleteNote(note),
                          style: TextButton.styleFrom(
                            foregroundColor: Theme.of(context)
                                .colorScheme
                                .error,
                          ),
                          child: Text(context.tr('Excluir')),
                        ),
                      ],
                    ),
                  ),
                EditorTitle(
                  controller: _titleController,
                  focusNode: _titleFocusNode,
                  readOnly: note.isTrashed,
                  compact: compact,
                  collapsed: compactKeyboard,
                ),
                if (!note.isTrashed &&
                    reminders.any((reminder) => !reminder.done))
                  Column(
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    children: [
                      for (final reminder in reminders.where(
                        (reminder) => !reminder.done,
                      ))
                        ReminderBanner(
                          reminder: reminder,
                          onDone: (reminder) => _completeReminder(reminder),
                          onDelete: (reminder) => _deleteReminder(reminder),
                        ),
                    ],
                  ),
                NoteConflictBanner(
                  noteId: note.id,
                  onReload: _reloadNote,
                  onBeforeAction: _saveBeforeConflict,
                ),
                if (!note.isTrashed)
                  EditorToolbar(
                    controller: quill,
                    dense: compactKeyboard,
                    onInsertImage: _insertImage,
                    onAttach: _attachFile,
                    onEncryptSelection: () =>
                        unawaited(_encryptSelection(quill)),
                    onInsertYoutube: () =>
                        showInsertYoutubeDialog(context, quill),
                  ),
                if (_searchOpen)
                  NoteSearchBar(
                    key: _searchBarKey,
                    controller: quill,
                    onClose: _closeSearch,
                  ),
                if (_busyMedia) const LinearProgressIndicator(minHeight: 2),
                Expanded(
                  child: DefaultTextStyle(
                    style: TextStyle(
                      fontFamily: 'Inter',
                      fontSize: 16,
                      height: 1.7,
                      color: palette.ink,
                    ),
                    child: QuillEditor.basic(
                      controller: quill,
                      focusNode: _focusNode,
                      scrollController: _scrollController,
                      config: QuillEditorConfig(
                        placeholder: context.tr('Comece a escrever…'),
                        padding: compact
                            ? const EdgeInsets.fromLTRB(16, 4, 16, 24)
                            : const EdgeInsets.fromLTRB(32, 6, 32, 48),
                        maxContentWidth: 760,
                        expands: true,
                        embedBuilders: [
                          SafeImageEmbedBuilder(
                            downloadImage: (source) => ref
                                .read(externalImageServiceProvider)
                                .downloadAsDataUri(source),
                          ),
                          PdfAttachmentEmbedBuilder(
                            loadAttachment: (id) =>
                                ref.read(databaseProvider).getAttachment(id),
                            viewerBuilder: widget.pdfViewerBuilder,
                          ),
                          AttachmentEmbedBuilder(
                            loadAttachment: (id) =>
                                ref.read(databaseProvider).getAttachment(id),
                            pdfViewerBuilder: widget.pdfViewerBuilder,
                          ),
                          const EncryptedTextEmbedBuilder(),
                          const YoutubeEmbedBuilder(),
                          const TableEmbedBuilder(),
                        ],
                        onLaunchUrl: (url) async {
                          final linkedNoteId = internalLinkNoteId(url);
                          if (linkedNoteId != null) {
                            _openLinkedNote(linkedNoteId);
                            return;
                          }
                          final videoId = youtubeVideoId(url);
                          if (videoId != null) {
                            await showYoutubePlayerDialog(context, videoId);
                            return;
                          }
                          final uri = Uri.tryParse(url);
                          if (uri != null && isAllowedLinkUrl(url)) {
                            await launchUrl(
                              uri,
                              mode: LaunchMode.externalApplication,
                            );
                          }
                        },
                        customShortcuts: const {
                          SingleActivator(
                            LogicalKeyboardKey.keyF,
                            control: true,
                          ): _OpenNoteSearchIntent(),
                          SingleActivator(LogicalKeyboardKey.keyF, meta: true):
                              _OpenNoteSearchIntent(),
                        },
                        // flutter_quill offers no stable alternative to intercept a
                        // hardware backspace at the very start of the document.
                        // ignore: experimental_member_use
                        onKeyPressed: (event, node) =>
                            _focusNode.hasPrimaryFocus
                            ? handleChecklistKeyEvent(quill, event)
                            : null,
                        customActions: {
                          _OpenNoteSearchIntent:
                              CallbackAction<_OpenNoteSearchIntent>(
                                onInvoke: (_) {
                                  _openSearch();
                                  return null;
                                },
                              ),
                        },
                      ),
                    ),
                  ),
                ),
                if (backlinks.isNotEmpty)
                  BacklinksBar(
                    notes: backlinks,
                    onOpen: (linked) => _openLinkedNote(linked.id),
                  ),
                if (attachments.isNotEmpty)
                  AttachmentsBar(
                    attachments: attachments,
                    onInsert: (attachment) async {
                      final controller = _quill;
                      if (controller == null) {
                        return;
                      }
                      if (deltaContainsAttachment(
                        _currentContent(),
                        attachment.id,
                      )) {
                        if (mounted) {
                          final isPdf = isPdfAttachment(
                            attachment.mimeType,
                            attachment.name,
                          );
                          showAppSnack(
                            context,
                            isPdf
                                ? context.tr(
                                    'Este PDF já está no corpo da nota.',
                                  )
                                : context.tr(
                                    'Este anexo já está no corpo da nota.',
                                  ),
                          );
                        }
                        return;
                      }
                      if (isPdfAttachment(
                        attachment.mimeType,
                        attachment.name,
                      )) {
                        insertPdfAttachmentEmbed(controller, attachment.id);
                      } else {
                        insertAttachmentEmbed(controller, attachment.id);
                      }
                      _scheduleSave();
                      await _save();
                    },
                    onOpen: (attachment) async {
                      final full = await _loadAttachmentForAction(
                        attachment.id,
                      );
                      if (full != null && context.mounted) {
                        await showAttachmentViewer(context, full);
                      }
                    },
                    onSave: (attachment) async {
                      final full = await _loadAttachmentForAction(
                        attachment.id,
                      );
                      if (full != null) {
                        await ref
                            .read(attachmentServiceProvider)
                            .saveAttachment(full);
                      }
                    },
                    onDelete: (attachment) async {
                      final confirmed = await showConfirmDialog(
                        context,
                        title: context.tr('Remover anexo?'),
                        message: context.tr(
                          'O anexo será removido desta nota.',
                        ),
                        confirmLabel: context.tr('Remover'),
                        destructive: true,
                      );
                      if (confirmed) {
                        final database = ref.read(databaseProvider);
                        final searchIndex = ref.read(
                          searchIndexServiceProvider,
                        );
                        final full = await database.getAttachment(
                          attachment.id,
                          allowRemoteFetch: false,
                        );
                        await database.deleteAttachment(attachment.id);
                        if (context.mounted) {
                          showAppSnack(
                            context,
                            context.tr('Anexo removido.'),
                            actionLabel: context.tr('Desfazer'),
                            onAction: () async {
                              if (full != null && !database.isClosed) {
                                await database.restoreAttachment(full);
                                await searchIndex.processPending();
                              }
                            },
                          );
                        }
                      }
                    },
                  ),
              ],
            ),
          );
        },
      ),
    );
  }
}
