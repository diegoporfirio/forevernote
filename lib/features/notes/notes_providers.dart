import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../data/app_database.dart';
import '../../providers.dart';
import '../../services/search/search_text.dart';
import '../../services/service_providers.dart';

enum NotesView { all, pinned, trash }

class NotesFilterState {
  const NotesFilterState({
    this.notebookId,
    this.tagId,
    this.view = NotesView.all,
    this.query = '',
  });

  final int? notebookId;
  final int? tagId;
  final NotesView view;
  final String query;

  NotesFilterState copyWith({
    int? notebookId,
    int? tagId,
    NotesView? view,
    String? query,
    bool clearNotebook = false,
    bool clearTag = false,
  }) {
    return NotesFilterState(
      notebookId: clearNotebook ? null : (notebookId ?? this.notebookId),
      tagId: clearTag ? null : (tagId ?? this.tagId),
      view: view ?? this.view,
      query: query ?? this.query,
    );
  }
}

class NotesFilterController extends Notifier<NotesFilterState> {
  @override
  NotesFilterState build() => const NotesFilterState();

  void showAll() {
    state = const NotesFilterState();
  }

  void showPinned() {
    state = const NotesFilterState(view: NotesView.pinned);
  }

  void showTrash() {
    state = const NotesFilterState(view: NotesView.trash);
  }

  void selectNotebook(int id) {
    state = NotesFilterState(notebookId: id);
  }

  void selectTag(int id) {
    state = NotesFilterState(tagId: id);
  }

  void setQuery(String query) {
    state = state.copyWith(query: query);
  }
}

final notesFilterProvider =
    NotifierProvider<NotesFilterController, NotesFilterState>(
      NotesFilterController.new,
    );

final notebooksProvider = StreamProvider<List<Notebook>>((ref) {
  return ref.watch(databaseProvider).watchNotebooks();
});

final tagsProvider = StreamProvider<List<Tag>>((ref) {
  return ref.watch(databaseProvider).watchTags();
});

final notesListProvider = StreamProvider<List<Note>>((ref) {
  ref.watch(searchReadyProvider);
  final filter = ref.watch(notesFilterProvider);
  final database = ref.watch(databaseProvider);
  return database.watchNotes(
    notebookId: filter.notebookId,
    tagId: filter.tagId,
    trashed: filter.view == NotesView.trash,
    pinnedOnly: filter.view == NotesView.pinned,
    query: filter.query,
  );
});

class SelectedNoteController extends Notifier<int?> {
  @override
  int? build() => null;

  void select(int? id) => state = id;

  void clear() => state = null;
}

final selectedNoteIdProvider = NotifierProvider<SelectedNoteController, int?>(
  SelectedNoteController.new,
);

final noteByIdProvider = StreamProvider.family<Note?, int>((ref, id) {
  return ref.watch(databaseProvider).watchNote(id);
});

final noteTagsProvider = StreamProvider.family<List<Tag>, int>((ref, id) {
  return ref.watch(databaseProvider).watchNoteTags(id);
});

final attachmentsProvider = StreamProvider.family<List<Attachment>, int>((
  ref,
  noteId,
) {
  return ref.watch(databaseProvider).watchAttachments(noteId);
});

final templatesProvider = StreamProvider<List<NoteTemplate>>((ref) {
  return ref.watch(databaseProvider).watchTemplates();
});

final noteVersionsProvider = StreamProvider.family<List<NoteVersion>, int>((
  ref,
  noteId,
) {
  return ref.watch(databaseProvider).watchNoteVersions(noteId);
});

final noteRemindersProvider = StreamProvider.family<List<Reminder>, int>((
  ref,
  noteId,
) {
  return ref.watch(databaseProvider).watchReminders(noteId);
});

final searchMatchProvider =
    FutureProvider.family<SearchMatch?, ({int noteId, String query})>((
      ref,
      key,
    ) {
      return ref.watch(databaseProvider).findSearchMatch(key.noteId, key.query);
    });

final noteConflictsProvider = StreamProvider.family<List<NoteConflict>, int>((
  ref,
  noteId,
) {
  return ref.watch(databaseProvider).watchNoteConflicts(noteId);
});

final unresolvedConflictCountProvider = FutureProvider<int>((ref) {
  return ref.watch(databaseProvider).unresolvedConflictCount();
});
