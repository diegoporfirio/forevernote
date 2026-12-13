import 'dart:async';
import 'dart:convert';
import 'dart:math' as math;
import 'dart:typed_data';

import 'package:file_selector/file_selector.dart';
import 'package:file_saver/file_saver.dart';
import 'package:flutter/material.dart';
import 'package:flutter_quill/flutter_quill.dart';
import 'package:flutter_quill_extensions/flutter_quill_extensions.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';
import 'package:url_launcher/url_launcher.dart';

import '../../core/app_theme.dart';
import '../../core/formatting.dart';
import '../../services/service_providers.dart';
import '../backup/sync_status_widgets.dart';
import 'attachment_viewer.dart';
import 'note_conflict_banner.dart';
import 'youtube_embed.dart';
import '../../widgets/dialogs.dart';
import '../../l10n/app_strings.dart';
import '../../data/app_database.dart';
import '../../providers.dart';
import '../../services/share_service.dart';
import '../../widgets/empty_state.dart';
import 'notes_actions.dart';
import 'encrypted_text_embed.dart';
import 'note_history_dialog.dart';
import 'reminder_dialog.dart';
import 'notes_providers.dart';
import 'tag_picker_dialog.dart';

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
    return Scaffold(
      appBar: AppBar(
        leading: IconButton(
          icon: const Icon(Icons.arrow_back),
          onPressed: () => context.pop(),
        ),
        title: Text(
          context.tr('Nota'),
          style: Theme.of(context).textTheme.titleMedium,
        ),
      ),
      body: NoteEditor(noteId: noteId, isPage: true),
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
  const NoteEditor({super.key, required this.noteId, this.isPage = false});

  final int noteId;
  final bool isPage;

  @override
  ConsumerState<NoteEditor> createState() => _NoteEditorState();
}

class _NoteEditorState extends ConsumerState<NoteEditor> {
  late final AppDatabase _database;
  final _titleController = TextEditingController();
  final _titleFocusNode = FocusNode();
  final _focusNode = FocusNode();
  final _scrollController = ScrollController();
  QuillController? _quill;
  Timer? _saveTimer;
  int? _loadedNoteId;
  bool _initializing = false;
  String _lastSavedContent = '';
  String _lastSavedTitle = '';
  DateTime? _savedAt;
  bool _saving = false;
  bool _saveInFlight = false;
  bool _pendingSave = false;
  String? _saveError;
  bool _busyMedia = false;

  @override
  void initState() {
    super.initState();
    _database = ref.read(databaseProvider);
    _titleController.addListener(_scheduleSave);
  }

  @override
  void dispose() {
    _saveTimer?.cancel();
    _flushSave();
    _titleController.removeListener(_scheduleSave);
    _titleController.dispose();
    _titleFocusNode.dispose();
    _quill?.removeListener(_scheduleSave);
    _quill?.dispose();
    _focusNode.dispose();
    _scrollController.dispose();
    super.dispose();
  }

  void _initialize(Note note, {bool force = false}) {
    if (!force && _loadedNoteId == note.id) {
      return;
    }
    _saveTimer?.cancel();
    _quill?.removeListener(_scheduleSave);
    _quill?.dispose();
    final document = _documentFromJson(note.content);
    _quill = QuillController(
      document: document,
      selection: const TextSelection.collapsed(offset: 0),
    )..addListener(_scheduleSave);
    _quill!.readOnly = note.isTrashed;
    _titleController.text = note.title;
    _titleController.selection = TextSelection.collapsed(
      offset: note.title.length,
    );
    _lastSavedContent = note.content;
    _lastSavedTitle = note.title;
    _savedAt = null;
    _saveError = null;
    _loadedNoteId = note.id;
    _initializing = false;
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
    _saveTimer?.cancel();
    _saveTimer = Timer(const Duration(milliseconds: 650), _save);
  }

  void _flushSave() {
    final controller = _quill;
    if (controller == null) {
      return;
    }
    final content = jsonEncode(controller.document.toDelta().toJson());
    final title = _titleController.text;
    if (content == _lastSavedContent && title == _lastSavedTitle) {
      return;
    }
    unawaited(_persist(content, title));
  }

  Future<void> _save() async {
    final controller = _quill;
    if (controller == null) {
      return;
    }
    final content = jsonEncode(controller.document.toDelta().toJson());
    final title = _titleController.text;
    if (content == _lastSavedContent && title == _lastSavedTitle) {
      if (mounted && _saving) {
        setState(() => _saving = false);
      }
      return;
    }
    if (_saveInFlight) {
      _pendingSave = true;
      return;
    }
    _saveInFlight = true;
    if (mounted) {
      setState(() {
        _saving = true;
        _saveError = null;
      });
    }
    await _persist(content, title);
    if (mounted) {
      unawaited(
        ref
            .read(searchIndexServiceProvider)
            .indexInlineImagesForNote(widget.noteId),
      );
    }
    _saveInFlight = false;
    if (_pendingSave) {
      _pendingSave = false;
      await _save();
      return;
    }
    if (mounted) {
      setState(() => _saving = false);
    }
  }

  Future<void> _reloadNote() async {
    final note = await _database.getNote(widget.noteId);
    if (note != null && mounted) {
      _initialize(note, force: true);
    }
  }

  Future<void> _persist(String content, String title) async {
    try {
      if (title != _lastSavedTitle || content != _lastSavedContent) {
        await _database.updateNoteFields(
          widget.noteId,
          title: title,
          content: content,
        );
      }
      _lastSavedContent = content;
      _lastSavedTitle = title;
      _savedAt = DateTime.now();
    } catch (error) {
      _saveError = AppStrings.tr('Não foi possível salvar.');
    }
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
    final file = await openFile(acceptedTypeGroups: [typeGroup]);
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
    final file = await openFile(acceptedTypeGroups: [typeGroup]);
    if (file == null || !mounted) {
      return;
    }
    setState(() => _busyMedia = true);
    try {
      await ref
          .read(attachmentServiceProvider)
          .addFile(noteId: widget.noteId, file: file);
      if (mounted) {
        showAppSnack(context, 'Anexo adicionado.');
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
            body: controller.document.toPlainText(),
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
    await ref
        .read(databaseProvider)
        .createTemplate(
          name: name,
          title: title,
          content: jsonEncode(controller.document.toDelta().toJson()),
        );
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
      await FileSaver.instance.saveAs(
        name: name,
        bytes: bytes,
        fileExtension: 'pdf',
        mimeType: MimeType.pdf,
      );
      if (mounted) {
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
    final html = ref
        .read(htmlServiceProvider)
        .exportDelta(delta, title: title.isEmpty ? context.tr('Nota') : title);
    final name = _safeFileName(title.isEmpty ? AppStrings.tr('nota') : title);
    await FileSaver.instance.saveAs(
      name: name,
      bytes: utf8.encode(html),
      fileExtension: 'html',
      mimeType: MimeType.custom,
      customMimeType: 'text/html',
    );
    if (mounted) {
      showAppSnack(context, context.tr('Nota exportada em HTML.'));
    }
  }

  Future<void> _exportMarkdown() async {
    final controller = _quill;
    if (controller == null) {
      return;
    }
    final delta = jsonEncode(controller.document.toDelta().toJson());
    final markdown = ref.read(markdownServiceProvider).exportDelta(delta);
    final title = _titleController.text.trim();
    final name = _safeFileName(title.isEmpty ? AppStrings.tr('nota') : title);
    await FileSaver.instance.saveAs(
      name: name,
      bytes: utf8.encode(markdown),
      fileExtension: 'md',
      mimeType: MimeType.text,
    );
    if (mounted) {
      showAppSnack(context, context.tr('Nota exportada em Markdown.'));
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
    await deleteNotePermanently(ref, context, note);
    if (!mounted) {
      return;
    }
    if (widget.isPage && context.canPop()) {
      context.pop();
    }
  }

  Future<void> _restore(Note note) async {
    await ref.read(databaseProvider).setTrashed(note.id, false);
  }

  Future<void> _removeTag(Note note, Tag tag) async {
    final current = ref.read(noteTagsProvider(note.id)).value ?? const <Tag>[];
    await ref
        .read(databaseProvider)
        .setNoteTags(
          note.id,
          current.where((item) => item.id != tag.id).map((item) => item.id),
        );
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
    final notebook = notebooks
        .where((n) => n.id == note.notebookId)
        .firstOrNull;

    return Container(
      color: palette.paper,
      child: Column(
        children: [
          _EditorHeader(
            note: note,
            notebook: notebook,
            notebooks: notebooks,
            tags: noteTags,
            saving: _saving,
            saveError: _saveError,
            savedAt: _savedAt,
            onTogglePin: () => ref.read(databaseProvider).togglePinned(note),
            onMove: (notebookId) =>
                ref.read(databaseProvider).setNoteNotebook(note.id, notebookId),
            onTags: () => showTagPickerDialog(context, ref, note.id, noteTags),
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
              padding: const EdgeInsets.symmetric(horizontal: 32, vertical: 10),
              child: Row(
                children: [
                  Icon(Icons.delete_outline, size: 16, color: palette.inkMuted),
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
          ),
          if (!note.isTrashed && reminders.any((reminder) => !reminder.done))
            _ReminderBanner(
              reminder: reminders.firstWhere((reminder) => !reminder.done),
              onDone: (reminder) =>
                  ref.read(reminderServiceProvider).complete(reminder),
              onDelete: (reminder) => _deleteReminder(reminder),
            ),
          NoteConflictBanner(noteId: note.id, onReload: _reloadNote),
          if (!note.isTrashed)
            _EditorToolbar(
              controller: quill,
              onInsertImage: _insertImage,
              onAttach: _attachFile,
              onEncryptSelection: () =>
                  showEncryptSnippetDialog(context, quill),
              onInsertYoutube: () => showInsertYoutubeDialog(context, quill),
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
                  placeholder: 'Comece a escrever…',
                  padding: const EdgeInsets.fromLTRB(32, 6, 32, 48),
                  maxContentWidth: 760,
                  expands: true,
                  embedBuilders: [
                    ...FlutterQuillEmbeds.editorBuilders(
                      videoEmbedConfig: null,
                    ),
                    const EncryptedTextEmbedBuilder(),
                    const YoutubeEmbedBuilder(),
                  ],
                  onLaunchUrl: (url) async {
                    final videoId = youtubeVideoId(url);
                    if (videoId != null) {
                      await showYoutubePlayerDialog(context, videoId);
                      return;
                    }
                    final uri = Uri.tryParse(url);
                    if (uri != null) {
                      await launchUrl(
                        uri,
                        mode: LaunchMode.externalApplication,
                      );
                    }
                  },
                ),
              ),
            ),
          ),
          if (attachments.isNotEmpty)
            _AttachmentsBar(
              attachments: attachments,
              onOpen: (attachment) => showAttachmentViewer(context, attachment),
              onSave: (attachment) => ref
                  .read(attachmentServiceProvider)
                  .saveAttachment(attachment),
              onDelete: (attachment) async {
                final confirmed = await showConfirmDialog(
                  context,
                  title: context.tr('Remover anexo?'),
                  message: context.tr('O anexo será removido desta nota.'),
                  confirmLabel: context.tr('Remover'),
                  destructive: true,
                );
                if (confirmed) {
                  await ref
                      .read(databaseProvider)
                      .deleteAttachment(attachment.id);
                }
              },
            ),
        ],
      ),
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
    required this.onTogglePin,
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
  final VoidCallback onTogglePin;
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

  @override
  Widget build(BuildContext context) {
    final palette = context.palette;
    return Container(
      padding: const EdgeInsets.fromLTRB(28, 14, 16, 6),
      child: Wrap(
        crossAxisAlignment: WrapCrossAlignment.center,
        spacing: 8,
        runSpacing: 6,
        children: [
          PopupMenuButton<int>(
            tooltip: context.tr('Mover para caderno'),
            onSelected: (value) => onMove(value == -1 ? null : value),
            itemBuilder: (context) => [
              PopupMenuItem(value: -1, child: Text(context.tr('Sem caderno'))),
              for (final item in notebooks)
                PopupMenuItem(value: item.id, child: Text(item.name)),
            ],
            child: Container(
              padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 5),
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
                    style: context.texts.bodySmall?.copyWith(fontSize: 11.5),
                  ),
                  const SizedBox(width: 2),
                  Icon(
                    Icons.arrow_drop_down,
                    size: 15,
                    color: palette.inkMuted,
                  ),
                ],
              ),
            ),
          ),
          for (final tag in tags)
            Container(
              padding: const EdgeInsets.fromLTRB(9, 4, 4, 4),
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
                    style: context.texts.bodySmall?.copyWith(fontSize: 11),
                  ),
                  const SizedBox(width: 2),
                  GestureDetector(
                    onTap: () => onRemoveTag(tag),
                    child: Icon(Icons.close, size: 12, color: palette.inkMuted),
                  ),
                ],
              ),
            ),
          InkWell(
            borderRadius: BorderRadius.circular(99),
            onTap: onTags,
            child: Container(
              padding: const EdgeInsets.all(4),
              decoration: BoxDecoration(
                color: palette.surfaceMuted,
                shape: BoxShape.circle,
                border: Border.all(color: palette.divider),
              ),
              child: Icon(Icons.add, size: 13, color: palette.inkMuted),
            ),
          ),
          const SizedBox(width: 4),
          _SaveIndicator(saving: saving, error: saveError, savedAt: savedAt),
          const SizedBox(width: 6),
          NoteSyncBadge(note: note),
          const SizedBox(width: 4),
          IconButton(
            tooltip: note.isPinned
                ? context.tr('Desafixar')
                : context.tr('Fixar'),
            onPressed: onTogglePin,
            icon: Icon(
              note.isPinned ? Icons.push_pin : Icons.push_pin_outlined,
              size: 18,
              color: note.isPinned
                  ? Theme.of(context).colorScheme.primary
                  : palette.inkMuted,
            ),
          ),
          PopupMenuButton<String>(
            tooltip: context.tr('Mais ações'),
            iconSize: 18,
            onSelected: (value) {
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
            },
            itemBuilder: (context) => [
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
            ],
          ),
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
  });

  final bool saving;
  final String? error;
  final DateTime? savedAt;

  @override
  Widget build(BuildContext context) {
    final palette = context.palette;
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
  });

  final TextEditingController controller;
  final FocusNode focusNode;
  final bool readOnly;

  @override
  Widget build(BuildContext context) {
    return Center(
      child: ConstrainedBox(
        constraints: const BoxConstraints(maxWidth: 824),
        child: Padding(
          padding: const EdgeInsets.fromLTRB(32, 14, 32, 4),
          child: TextField(
            key: const Key('note-title-field'),
            controller: controller,
            focusNode: focusNode,
            readOnly: readOnly,
            textCapitalization: TextCapitalization.sentences,
            style: context.texts.displaySmall?.copyWith(
              fontFamily: 'Lora',
              fontWeight: FontWeight.w600,
              fontSize: 32,
              height: 1.25,
              letterSpacing: -0.6,
            ),
            maxLines: null,
            decoration: InputDecoration(
              hintText: context.tr('Sem título'),
              border: InputBorder.none,
              enabledBorder: InputBorder.none,
              focusedBorder: InputBorder.none,
              filled: false,
              contentPadding: EdgeInsets.zero,
              hintStyle: context.texts.displaySmall?.copyWith(
                fontFamily: 'Lora',
                fontWeight: FontWeight.w500,
                fontSize: 32,
                color: context.palette.inkMuted.withValues(alpha: 0.45),
              ),
            ),
          ),
        ),
      ),
    );
  }
}

class _EditorToolbar extends StatelessWidget {
  const _EditorToolbar({
    required this.controller,
    required this.onInsertImage,
    required this.onAttach,
    required this.onEncryptSelection,
    required this.onInsertYoutube,
  });

  final QuillController controller;
  final VoidCallback onInsertImage;
  final VoidCallback onAttach;
  final VoidCallback onEncryptSelection;
  final VoidCallback onInsertYoutube;

  @override
  Widget build(BuildContext context) {
    final palette = context.palette;
    return Center(
      child: ConstrainedBox(
        constraints: const BoxConstraints(maxWidth: 824),
        child: Padding(
          padding: const EdgeInsets.fromLTRB(24, 6, 24, 2),
          child: Container(
            decoration: BoxDecoration(
              color: palette.surfaceMuted.withValues(alpha: 0.65),
              borderRadius: BorderRadius.circular(12),
              border: Border.all(color: palette.divider),
            ),
            padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 3),
            child: QuillSimpleToolbar(
              controller: controller,
              config: QuillSimpleToolbarConfig(
                multiRowsDisplay: true,
                showDividers: true,
                showFontFamily: false,
                showFontSize: false,
                showBoldButton: true,
                showItalicButton: true,
                showUnderLineButton: true,
                showStrikeThrough: true,
                showInlineCode: true,
                showColorButton: false,
                showBackgroundColorButton: false,
                showClearFormat: false,
                showAlignmentButtons: false,
                showHeaderStyle: true,
                showListNumbers: true,
                showListBullets: true,
                showListCheck: true,
                showCodeBlock: true,
                showQuote: true,
                showIndent: false,
                showLink: true,
                showUndo: true,
                showRedo: true,
                showDirection: false,
                showSearchButton: false,
                showSubscript: false,
                showSuperscript: false,
                showSmallButton: false,
                showLineHeightButton: false,
                customButtons: [
                  QuillToolbarCustomButtonOptions(
                    tooltip: context.tr('Inserir imagem'),
                    icon: const Icon(Icons.image_outlined, size: 17),
                    onPressed: onInsertImage,
                  ),
                  QuillToolbarCustomButtonOptions(
                    tooltip: context.tr('Anexar arquivo'),
                    icon: const Icon(Icons.attach_file, size: 17),
                    onPressed: onAttach,
                  ),
                  QuillToolbarCustomButtonOptions(
                    tooltip: context.tr('Inserir vídeo do YouTube'),
                    icon: const Icon(Icons.smart_display_outlined, size: 17),
                    onPressed: onInsertYoutube,
                  ),
                  QuillToolbarCustomButtonOptions(
                    tooltip: context.tr('Criptografar trecho'),
                    icon: const Icon(Icons.lock_outline, size: 17),
                    onPressed: onEncryptSelection,
                  ),
                ],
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
    required this.onOpen,
    required this.onSave,
    required this.onDelete,
  });

  final List<Attachment> attachments;
  final ValueChanged<Attachment> onOpen;
  final ValueChanged<Attachment> onSave;
  final ValueChanged<Attachment> onDelete;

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
    return Container(
      width: double.infinity,
      padding: const EdgeInsets.fromLTRB(28, 10, 20, 10),
      decoration: BoxDecoration(
        color: palette.surfaceMuted.withValues(alpha: 0.5),
        border: Border(top: BorderSide(color: palette.divider)),
      ),
      child: Wrap(
        spacing: 8,
        runSpacing: 6,
        children: [
          for (final attachment in attachments)
            Material(
              color: palette.surface,
              shape: StadiumBorder(side: BorderSide(color: palette.divider)),
              clipBehavior: Clip.antiAlias,
              child: InkWell(
                onTap: () => onOpen(attachment),
                child: Padding(
                  padding: const EdgeInsets.fromLTRB(9, 5, 4, 5),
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
                        constraints: const BoxConstraints(maxWidth: 180),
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
                        icon: Icon(Icons.more_horiz, color: palette.inkMuted),
                        onSelected: (value) {
                          if (value == 'open') {
                            onOpen(attachment);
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
