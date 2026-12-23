import 'dart:async';
import 'dart:convert';

import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../data/app_database.dart';
import '../../providers.dart';
import '../../services/search/search_text.dart';

enum NotesView { all, pinned, trash }

class NotesFilterState {
  const NotesFilterState({
    this.notebookId,
    this.tagId,
    this.view = NotesView.all,
    this.query = '',
    this.noNotebook = false,
    this.noTag = false,
    this.hasAttachments = false,
    this.overdueReminder = false,
    this.updatedWithinDays,
    this.sort = NoteSortOrder.updatedDesc,
  });

  final int? notebookId;
  final int? tagId;
  final NotesView view;
  final String query;
  final bool noNotebook;
  final bool noTag;
  final bool hasAttachments;
  final bool overdueReminder;
  final int? updatedWithinDays;
  final NoteSortOrder sort;

  bool get hasStructuralFilters =>
      noNotebook ||
      noTag ||
      hasAttachments ||
      overdueReminder ||
      updatedWithinDays != null ||
      sort != NoteSortOrder.updatedDesc;

  NotesFilterState copyWith({
    int? notebookId,
    int? tagId,
    NotesView? view,
    String? query,
    bool? noNotebook,
    bool? noTag,
    bool? hasAttachments,
    bool? overdueReminder,
    int? updatedWithinDays,
    bool clearUpdatedWithinDays = false,
    NoteSortOrder? sort,
    bool clearNotebook = false,
    bool clearTag = false,
  }) {
    return NotesFilterState(
      notebookId: clearNotebook ? null : (notebookId ?? this.notebookId),
      tagId: clearTag ? null : (tagId ?? this.tagId),
      view: view ?? this.view,
      query: query ?? this.query,
      noNotebook: noNotebook ?? this.noNotebook,
      noTag: noTag ?? this.noTag,
      hasAttachments: hasAttachments ?? this.hasAttachments,
      overdueReminder: overdueReminder ?? this.overdueReminder,
      updatedWithinDays: clearUpdatedWithinDays
          ? null
          : (updatedWithinDays ?? this.updatedWithinDays),
      sort: sort ?? this.sort,
    );
  }

  Map<String, dynamic> toJson() => {
    'notebookId': notebookId,
    'tagId': tagId,
    'view': view.name,
    'query': query,
    'noNotebook': noNotebook,
    'noTag': noTag,
    'hasAttachments': hasAttachments,
    'overdueReminder': overdueReminder,
    'updatedWithinDays': updatedWithinDays,
    'sort': sort.name,
  };

  factory NotesFilterState.fromJson(Map<String, dynamic> json) {
    int? intOrNull(Object? value) => value is int ? value : null;
    bool boolOr(Object? value, bool fallback) =>
        value is bool ? value : fallback;
    final query = json['query'];
    return NotesFilterState(
      notebookId: intOrNull(json['notebookId']),
      tagId: intOrNull(json['tagId']),
      view: switch (json['view']) {
        'pinned' => NotesView.pinned,
        'trash' => NotesView.trash,
        _ => NotesView.all,
      },
      query: query is String ? query : '',
      noNotebook: boolOr(json['noNotebook'], false),
      noTag: boolOr(json['noTag'], false),
      hasAttachments: boolOr(json['hasAttachments'], false),
      overdueReminder: boolOr(json['overdueReminder'], false),
      updatedWithinDays: intOrNull(json['updatedWithinDays']),
      sort: switch (json['sort']) {
        'updatedAsc' => NoteSortOrder.updatedAsc,
        'createdDesc' => NoteSortOrder.createdDesc,
        'titleAsc' => NoteSortOrder.titleAsc,
        _ => NoteSortOrder.updatedDesc,
      },
    );
  }
}

class SavedSearch {
  const SavedSearch({
    required this.id,
    required this.name,
    required this.filter,
  });

  final String id;
  final String name;
  final NotesFilterState filter;

  Map<String, dynamic> toJson() => {
    'id': id,
    'name': name,
    'filter': filter.toJson(),
  };

  factory SavedSearch.fromJson(Map<String, dynamic> json) {
    final rawFilter = json['filter'];
    final id = json['id'];
    final name = json['name'];
    return SavedSearch(
      id: id is String ? id : '',
      name: name is String ? name : '',
      filter: NotesFilterState.fromJson(
        rawFilter is Map
            ? rawFilter.cast<String, dynamic>()
            : const <String, dynamic>{},
      ),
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

  void setFilter(NotesFilterState next) {
    state = next;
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
  if (filter.overdueReminder || filter.updatedWithinDays != null) {
    // These filters depend on wall-clock time; refresh once a minute while
    // active so newly overdue reminders/aged notes appear without a write.
    final timer = Timer.periodic(const Duration(minutes: 1), (_) {
      if (!database.isClosed) {
        ref.invalidateSelf();
      }
    });
    ref.onDispose(timer.cancel);
  }
  return database.watchNotes(
    notebookId: filter.notebookId,
    tagId: filter.tagId,
    noNotebook: filter.noNotebook,
    noTag: filter.noTag,
    hasAttachments: filter.hasAttachments,
    overdueReminder: filter.overdueReminder,
    updatedWithinDays: filter.updatedWithinDays,
    sort: filter.sort,
    trashed: filter.view == NotesView.trash,
    pinnedOnly: filter.view == NotesView.pinned,
    query: filter.query,
  );
});

class SavedSearchesController extends AsyncNotifier<List<SavedSearch>> {
  static const String settingsKey = 'savedSearches';

  @override
  Future<List<SavedSearch>> build() async {
    // Watch so saved searches reload when the bootstrap swaps in a
    // fresh database instance after unlock.
    final raw = await ref.watch(databaseProvider).getSetting(settingsKey);
    if (raw == null || raw.isEmpty) {
      return const <SavedSearch>[];
    }
    try {
      final decoded = jsonDecode(raw);
      if (decoded is! List) {
        return const <SavedSearch>[];
      }
      return decoded
          .whereType<Map>()
          .map((row) => SavedSearch.fromJson(row.cast<String, dynamic>()))
          .where((search) => search.id.isNotEmpty && search.name.isNotEmpty)
          .toList();
    } on FormatException {
      return const <SavedSearch>[];
    }
  }

  Future<List<SavedSearch>> _current() async {
    final loaded = state.value;
    return loaded ?? await future;
  }

  Future<SavedSearch> save({
    required String name,
    required NotesFilterState filter,
  }) async {
    final trimmed = name.trim();
    if (trimmed.isEmpty) {
      throw ArgumentError.value(name, 'name', 'must not be empty');
    }
    final current = await _current();
    final entry = SavedSearch(
      id: DateTime.now().microsecondsSinceEpoch.toString(),
      name: trimmed,
      filter: filter,
    );
    final next = [...current, entry];
    await _persist(next);
    return entry;
  }

  Future<void> remove(String id) async {
    final current = await _current();
    await _persist(current.where((item) => item.id != id).toList());
  }

  Future<void> _persist(List<SavedSearch> searches) async {
    final database = ref.read(databaseProvider);
    final encoded = jsonEncode(searches.map((item) => item.toJson()).toList());
    await database.runInternalWrite(
      () => database.setSetting(settingsKey, encoded),
    );
    state = AsyncData(searches);
  }
}

final savedSearchesProvider =
    AsyncNotifierProvider<SavedSearchesController, List<SavedSearch>>(
      SavedSearchesController.new,
    );

class SelectedNoteController extends Notifier<int?> {
  @override
  int? build() => null;

  void select(int? id) => state = id;

  void clear() => state = null;
}

final allActiveNotesProvider = StreamProvider.autoDispose<List<Note>>((ref) {
  return ref
      .watch(databaseProvider)
      .watchNotes(sort: NoteSortOrder.updatedDesc);
});

final backlinksProvider = StreamProvider.autoDispose
    .family<List<Note>, ({String title, int? excludeNoteId})>((ref, key) {
      return ref
          .watch(databaseProvider)
          .watchBacklinks(key.title, excludeNoteId: key.excludeNoteId);
    });

final selectedNoteIdProvider = NotifierProvider<SelectedNoteController, int?>(
  SelectedNoteController.new,
);

final noteByIdProvider = StreamProvider.autoDispose.family<Note?, int>((
  ref,
  id,
) {
  return ref.watch(databaseProvider).watchNote(id);
});

final noteTagsProvider = StreamProvider.autoDispose.family<List<Tag>, int>((
  ref,
  id,
) {
  return ref.watch(databaseProvider).watchNoteTags(id);
});

final attachmentsProvider = StreamProvider.autoDispose
    .family<List<AttachmentMetadata>, int>((ref, noteId) {
      return ref.watch(databaseProvider).watchAttachmentMetadata(noteId);
    });

final templatesProvider = StreamProvider<List<NoteTemplate>>((ref) {
  return ref.watch(databaseProvider).watchTemplates();
});

final noteVersionSummariesProvider = StreamProvider.autoDispose
    .family<List<NoteVersionSummary>, int>((ref, noteId) {
      return ref.watch(databaseProvider).watchNoteVersionSummaries(noteId);
    });

final noteRemindersProvider = StreamProvider.autoDispose
    .family<List<Reminder>, int>((ref, noteId) {
      return ref.watch(databaseProvider).watchReminders(noteId);
    });

final searchMatchProvider = FutureProvider.autoDispose
    .family<SearchMatch?, ({int noteId, String query})>((ref, key) {
      return ref.watch(databaseProvider).findSearchMatch(key.noteId, key.query);
    });

final noteConflictsProvider = StreamProvider.autoDispose
    .family<List<NoteConflict>, int>((ref, noteId) {
      return ref.watch(databaseProvider).watchNoteConflicts(noteId);
    });
