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
import '../../core/formatting.dart';
import '../../services/service_providers.dart';
import '../backup/sync_status_widgets.dart';
import 'attachment_embed.dart';
import 'attachment_viewer.dart';
import 'note_conflict_banner.dart';
import 'note_editing_controller.dart';
import 'youtube_embed.dart';
import '../../widgets/dialogs.dart';
import '../../l10n/app_strings.dart';
import '../../data/app_database.dart';
import '../../providers.dart';
import '../../security/vault_controller.dart';
import '../../services/share_service.dart';
import '../../widgets/empty_state.dart';
import 'notes_actions.dart';
import 'encrypted_text_embed.dart';
import 'editor_toolbar.dart';
import 'checklist_editing.dart';
import 'note_history_dialog.dart';
import 'note_search_bar.dart';
import 'reminder_dialog.dart';
import 'notes_providers.dart';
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
    this.pdfViewerBuilder,
  });

  final int noteId;
  final bool isPage;
  final bool keyboardVisible;
  final Future<XFile?> Function()? pickFile;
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
  bool _searchOpen = false;
  int? _loadedNoteId;
  bool _initializing = false;
  bool _busyMedia = false;
  bool _syncingFromNote = false;
  bool _disposed = false;

  String _currentContent() {
    final quill = _quill;
    if (quill == null) {
      return _editing.lastSavedContent;
    }
    return stripInternalLinks(jsonEncode(quill.document.toDelta().toJson()));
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
      onSaved: () {
        if (mounted && !_disposed) {
          unawaited(
            ref
                .read(searchIndexServiceProvider)
                .indexInlineImagesForNote(widget.noteId),
          );
        }
      },
    )..addListener(_onEditingChanged);
    _titleController.addListener(_scheduleSave);
  }

  void _onEditingChanged() {
    if (mounted && !_disposed) {
      setState(() {});
    }
  }

  @override
  void dispose() {
    _disposed = true;
    _editing.flushSave();
    _editing.removeListener(_onEditingChanged);
    _editing.dispose();
    _titleController.removeListener(_scheduleSave);
    _titleController.dispose();
    _titleFocusNode.dispose();
    _quill?.removeListener(_scheduleSave);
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
    if (note.content.contains('[[')) {
      _loadInternalLinksContent(note.content).then(
        (annotated) {
          if (!mounted || _disposed || token != _initializeToken) {
            return;
          }
          _applyLoadedNote(note, annotated);
        },
        onError: (Object _) {
          // Degrade to the raw content instead of staying on the spinner
          // forever when the link index cannot be loaded.
          if (!mounted || _disposed || token != _initializeToken) {
            return;
          }
          _applyLoadedNote(note, note.content);
        },
      );
      return;
    }
    _applyLoadedNote(note, note.content);
  }

  Future<String> _loadInternalLinksContent(String content) async {
    final notes = await _database.allNotes();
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
    _quill?.removeListener(_scheduleSave);
    _quill?.dispose();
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
    _quill = controller..addListener(_scheduleSave);
    _quill!.readOnly = note.isTrashed;
    _titleController.text = note.title;
    _titleController.selection = TextSelection.collapsed(
      offset: note.title.length,
    );
    _editing.loadSaved(content: note.content, title: note.title);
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
    return jsonEncode(controller.document.toDelta().toJson()) !=
            _editing.lastSavedContent ||
        _titleController.text != _editing.lastSavedTitle;
  }

  Future<void> _retrySave() => _editing.retrySave();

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
          .syncNow(session);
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

  Future<void> _attachFile() async {
    final typeGroup = XTypeGroup(label: AppStrings.tr('Anexos'));
    final file = widget.pickFile != null
        ? await widget.pickFile!()
        : await openFile(acceptedTypeGroups: [typeGroup]);
    if (file == null || !mounted) {
      return;
    }
    setState(() => _busyMedia = true);
    try {
      final attachment = await ref
          .read(attachmentServiceProvider)
          .addFile(noteId: widget.noteId, file: file);
      if (attachment != null && mounted) {
        final controller = _quill;
        if (controller != null) {
          if (isPdfAttachment(attachment.mimeType, attachment.name)) {
            insertPdfAttachmentEmbed(controller, attachment.id);
          } else {
            insertAttachmentEmbed(controller, attachment.id);
          }
          _scheduleSave();
          await _save();
        }
      }
      if (mounted) {
        showAppSnack(context, context.tr('Anexo adicionado.'));
      }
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
    if (confirmed && mounted) {
      await ref.read(reminderServiceProvider).delete(reminder);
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
    return input
        .replaceAll(RegExp(r'[\\/:*?"<>|]'), '-')
        .replaceAll(RegExp(r'\s+'), ' ')
        .trim();
  }

  Future<void> _toggleTrash(Note note) async {
    await toggleNoteTrash(ref, context, note);
    if (!mounted) {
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
      if (value != null && _loadedNoteId != value.id) {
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
          (value.content != _editing.lastSavedContent ||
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
    return LayoutBuilder(
      builder: (context, constraints) {
        final compact = constraints.maxWidth < 600;
        final compactKeyboard = compact && keyboardVisible;
        return Container(
          color: palette.paper,
          child: Column(
            children: [
              if (!compactKeyboard)
                _EditorHeader(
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
                  onTags: () =>
                      showTagPickerDialog(context, ref, note.id, noteTags),
                  onRemoveTag: (tag) => _removeTag(note, tag),
                  onExport: _exportMarkdown,
                  onExportHtml: _exportHtml,
                  onExportPdf: _exportPdf,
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
                          foregroundColor: Theme.of(context).colorScheme.error,
                        ),
                        child: Text(context.tr('Excluir')),
                      ),
                    ],
                  ),
                ),
              _EditorTitle(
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
                      _ReminderBanner(
                        reminder: reminder,
                        onDone: (reminder) => ref
                            .read(reminderServiceProvider)
                            .complete(reminder),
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
                  onEncryptSelection: () => unawaited(_encryptSelection(quill)),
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
                          ref
                              .read(selectedNoteIdProvider.notifier)
                              .select(linkedNoteId);
                          if (widget.isPage) {
                            unawaited(context.push('/note/$linkedNoteId'));
                          }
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
                        SingleActivator(LogicalKeyboardKey.keyF, control: true):
                            _OpenNoteSearchIntent(),
                        SingleActivator(LogicalKeyboardKey.keyF, meta: true):
                            _OpenNoteSearchIntent(),
                      },
                      // flutter_quill offers no stable alternative to intercept a
                      // hardware backspace at the very start of the document.
                      // ignore: experimental_member_use
                      onKeyPressed: (event, node) => _focusNode.hasPrimaryFocus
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
                _BacklinksBar(
                  notes: backlinks,
                  onOpen: (linked) {
                    ref.read(selectedNoteIdProvider.notifier).select(linked.id);
                    if (widget.isPage) {
                      unawaited(context.push('/note/${linked.id}'));
                    }
                  },
                ),
              if (attachments.isNotEmpty)
                _AttachmentsBar(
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
                              ? context.tr('Este PDF já está no corpo da nota.')
                              : context.tr(
                                  'Este anexo já está no corpo da nota.',
                                ),
                        );
                      }
                      return;
                    }
                    if (isPdfAttachment(attachment.mimeType, attachment.name)) {
                      insertPdfAttachmentEmbed(controller, attachment.id);
                    } else {
                      insertAttachmentEmbed(controller, attachment.id);
                    }
                    _scheduleSave();
                    await _save();
                  },
                  onOpen: (attachment) async {
                    final full = await _database.getAttachment(attachment.id);
                    if (full != null && context.mounted) {
                      await showAttachmentViewer(context, full);
                    }
                  },
                  onSave: (attachment) async {
                    final full = await _database.getAttachment(attachment.id);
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
                      message: context.tr('O anexo será removido desta nota.'),
                      confirmLabel: context.tr('Remover'),
                      destructive: true,
                    );
                    if (confirmed) {
                      final database = ref.read(databaseProvider);
                      final full = await database.getAttachment(attachment.id);
                      await database.deleteAttachment(attachment.id);
                      if (context.mounted) {
                        showAppSnack(
                          context,
                          context.tr('Anexo removido.'),
                          actionLabel: context.tr('Desfazer'),
                          onAction: () async {
                            if (full != null) {
                              await database.restoreAttachment(full);
                              await ref
                                  .read(searchIndexServiceProvider)
                                  .processPending();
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
    );
  }
}

class _EditorHeader extends StatelessWidget {
  const _EditorHeader({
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
    required this.onTags,
    required this.onRemoveTag,
    required this.onExport,
    required this.onExportHtml,
    required this.onExportPdf,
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
  final VoidCallback onTags;
  final ValueChanged<Tag> onRemoveTag;
  final VoidCallback onExport;
  final VoidCallback onExportHtml;
  final VoidCallback onExportPdf;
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
    return Container(
      padding: EdgeInsets.fromLTRB(
        compact ? 7 : 9,
        compact ? 3 : 4,
        4,
        compact ? 3 : 4,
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
              fontSize: compact ? 10.5 : 11,
            ),
          ),
          const SizedBox(width: 2),
          Tooltip(
            message: context.tr('Remover tag'),
            child: SizedBox(
              width: 40,
              height: 40,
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
    return InkWell(
      borderRadius: BorderRadius.circular(99),
      onTap: onTags,
      child: Container(
        width: 40,
        height: 40,
        alignment: Alignment.center,
        decoration: BoxDecoration(
          color: palette.surfaceMuted,
          shape: BoxShape.circle,
          border: Border.all(color: palette.divider),
        ),
        child: Icon(
          Icons.add,
          size: compact ? 12 : 13,
          color: palette.inkMuted,
        ),
      ),
    );
  }

  Widget _syncButton(BuildContext context) {
    final palette = context.palette;
    if (syncing) {
      final size = compact ? 36.0 : 40.0;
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
        constraints: const BoxConstraints.tightFor(width: 36, height: 36),
        style: IconButton.styleFrom(
          tapTargetSize: MaterialTapTargetSize.shrinkWrap,
          minimumSize: const Size(36, 36),
          maximumSize: const Size(36, 36),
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
      constraints: const BoxConstraints.tightFor(width: 36, height: 36),
      style: IconButton.styleFrom(
        tapTargetSize: MaterialTapTargetSize.shrinkWrap,
        minimumSize: const Size(36, 36),
        maximumSize: const Size(36, 36),
        padding: EdgeInsets.zero,
      ),
      icon: Icon(icon, size: 20, color: color),
    );
  }

  void _handleMoreSelected(String value) {
    switch (value) {
      case 'export':
        onExport();
      case 'export-html':
        onExportHtml();
      case 'export-pdf':
        onExportPdf();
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
          minimumSize: const Size(36, 36),
          maximumSize: const Size(36, 36),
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
        padding: const EdgeInsets.fromLTRB(12, 4, 4, 2),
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
                    _SaveIndicator(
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
          _SaveIndicator(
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

class _SaveIndicator extends StatelessWidget {
  const _SaveIndicator({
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
          constraints: const BoxConstraints.tightFor(width: 28, height: 28),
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

class _EditorTitle extends StatelessWidget {
  const _EditorTitle({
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

class _AttachmentsBar extends StatelessWidget {
  const _AttachmentsBar({
    required this.attachments,
    required this.onInsert,
    required this.onOpen,
    required this.onSave,
    required this.onDelete,
  });

  final List<AttachmentMetadata> attachments;
  final ValueChanged<AttachmentMetadata> onInsert;
  final ValueChanged<AttachmentMetadata> onOpen;
  final ValueChanged<AttachmentMetadata> onSave;
  final ValueChanged<AttachmentMetadata> onDelete;

  IconData _iconFor(String mime) {
    if (mime.startsWith('image/')) {
      return Icons.image_outlined;
    }
    if (mime == 'application/pdf') {
      return Icons.picture_as_pdf_outlined;
    }
    if (mime.startsWith('text/')) {
      return Icons.description_outlined;
    }
    return Icons.attach_file;
  }

  @override
  Widget build(BuildContext context) {
    final palette = context.palette;
    return LayoutBuilder(
      builder: (context, constraints) {
        final compact = constraints.maxWidth < 600;
        return Container(
          key: const ValueKey('note-attachments-bar'),
          width: double.infinity,
          padding: const EdgeInsets.fromLTRB(16, 6, 16, 6),
          decoration: BoxDecoration(
            color: palette.surfaceMuted.withValues(alpha: 0.5),
            border: Border(top: BorderSide(color: palette.divider)),
          ),
          child: SingleChildScrollView(
            key: const ValueKey('note-attachments-scroll'),
            scrollDirection: Axis.horizontal,
            child: Row(
              children: [
                for (final attachment in attachments) ...[
                  if (attachment != attachments.first) const SizedBox(width: 8),
                  Material(
                    key: ValueKey('attachment-chip-${attachment.id}'),
                    color: palette.surface,
                    shape: StadiumBorder(
                      side: BorderSide(color: palette.divider),
                    ),
                    clipBehavior: Clip.antiAlias,
                    child: InkWell(
                      onTap: () => onOpen(attachment),
                      child: Padding(
                        padding: const EdgeInsets.fromLTRB(9, 4, 2, 4),
                        child: Row(
                          mainAxisSize: MainAxisSize.min,
                          children: [
                            Icon(
                              _iconFor(attachment.mimeType),
                              size: 13,
                              color: palette.inkMuted,
                            ),
                            const SizedBox(width: 6),
                            ConstrainedBox(
                              constraints: BoxConstraints(
                                maxWidth: compact ? 120 : 180,
                              ),
                              child: Text(
                                attachment.name,
                                overflow: TextOverflow.ellipsis,
                                style: context.texts.bodySmall?.copyWith(
                                  fontSize: 11,
                                ),
                              ),
                            ),
                            const SizedBox(width: 4),
                            Text(
                              formatBytes(attachment.size),
                              style: context.texts.bodySmall?.copyWith(
                                fontSize: 10,
                                color: palette.inkMuted,
                              ),
                            ),
                            const SizedBox(width: 2),
                            PopupMenuButton<String>(
                              tooltip: context.tr('Ações do anexo'),
                              padding: EdgeInsets.zero,
                              iconSize: 14,
                              style: IconButton.styleFrom(
                                minimumSize: const Size(30, 30),
                                padding: EdgeInsets.zero,
                                tapTargetSize: MaterialTapTargetSize.shrinkWrap,
                                visualDensity: VisualDensity.compact,
                              ),
                              icon: Icon(
                                Icons.more_horiz,
                                color: palette.inkMuted,
                              ),
                              onSelected: (value) {
                                if (value == 'open') {
                                  onOpen(attachment);
                                } else if (value == 'insert') {
                                  onInsert(attachment);
                                } else if (value == 'save') {
                                  onSave(attachment);
                                } else if (value == 'delete') {
                                  onDelete(attachment);
                                }
                              },
                              itemBuilder: (context) => [
                                PopupMenuItem(
                                  value: 'open',
                                  child: Text(context.tr('Abrir')),
                                ),
                                PopupMenuItem(
                                  value: 'insert',
                                  child: Text(
                                    context.tr('Inserir no corpo da nota'),
                                  ),
                                ),
                                PopupMenuItem(
                                  value: 'save',
                                  child: Text(context.tr('Salvar como…')),
                                ),
                                PopupMenuItem(
                                  value: 'delete',
                                  child: Text(context.tr('Remover')),
                                ),
                              ],
                            ),
                          ],
                        ),
                      ),
                    ),
                  ),
                ],
              ],
            ),
          ),
        );
      },
    );
  }
}

class _BacklinksBar extends StatelessWidget {
  const _BacklinksBar({required this.notes, required this.onOpen});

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

class _ReminderBanner extends StatelessWidget {
  const _ReminderBanner({
    required this.reminder,
    required this.onDone,
    required this.onDelete,
  });

  final Reminder reminder;
  final ValueChanged<Reminder> onDone;
  final ValueChanged<Reminder> onDelete;

  @override
  Widget build(BuildContext context) {
    final palette = context.palette;
    return Container(
      margin: const EdgeInsets.fromLTRB(32, 0, 32, 8),
      padding: const EdgeInsets.fromLTRB(14, 8, 6, 8),
      decoration: BoxDecoration(
        color: palette.surfaceMuted,
        borderRadius: BorderRadius.circular(12),
        border: Border.all(color: palette.divider),
      ),
      child: Row(
        children: [
          Icon(
            Icons.notifications_active_outlined,
            size: 18,
            color: Theme.of(context).colorScheme.primary,
          ),
          const SizedBox(width: 10),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  formatFullDate(reminder.remindAt),
                  style: context.texts.labelMedium,
                ),
                if (reminder.message.trim().isNotEmpty)
                  Text(
                    reminder.message,
                    style: context.texts.bodySmall?.copyWith(
                      color: palette.inkMuted,
                    ),
                  ),
              ],
            ),
          ),
          TextButton(
            onPressed: () => onDone(reminder),
            child: Text(context.tr('Concluir')),
          ),
          IconButton(
            tooltip: context.tr('Remover lembrete'),
            onPressed: () => onDelete(reminder),
            icon: const Icon(Icons.close, size: 16),
          ),
        ],
      ),
    );
  }
}
