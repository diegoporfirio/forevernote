import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../data/app_database.dart';
import '../../providers.dart';

/// Whether the home dashboard is the current shell content.
///
/// Defaults to true for every new app process/ProviderContainer so cold
/// starts land on home, while background/resume or lock/unlock within the same
/// session keeps whichever note the user was viewing.
class HomeVisibilityController extends Notifier<bool> {
  @override
  bool build() => true;

  void showHome() => state = true;

  void hideHome() {
    if (state) {
      state = false;
    }
  }
}

final homeVisibleProvider = NotifierProvider<HomeVisibilityController, bool>(
  HomeVisibilityController.new,
);

final homeNoteCountProvider = StreamProvider<int>((ref) {
  return ref.watch(databaseProvider).watchActiveNoteCount();
});

final homeRecentNotesProvider = StreamProvider<List<Note>>((ref) {
  return ref.watch(databaseProvider).watchRecentNotes();
});

final homeChecklistServiceProvider = Provider<HomeChecklistService>((ref) {
  return HomeChecklistService(ref.watch(databaseProvider));
});

final homeTasksProvider = StreamProvider<List<HomeTask>>((ref) {
  return ref.watch(homeChecklistServiceProvider).watchOpenTasks();
});
