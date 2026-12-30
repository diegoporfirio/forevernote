part of 'app_database.dart';

// Habit definitions and per-day completion rows.
extension AppDatabaseHabits on AppDatabase {
  /// Whether the optional habits feature is active for this vault.
  ///
  /// An explicit setting ([settingKey]) always wins (`'true'`/`'false'`).
  /// When the device never toggled the feature, existing habits count as
  /// enabled so habits received through sync or restore stay visible without
  /// asking the user to enable the feature again on every device.
  Stream<bool> watchHabitsEnabled(String settingKey) {
    return customSelect(
      'SELECT '
      '(SELECT value FROM settings WHERE key = ?) AS setting_value, '
      'EXISTS(SELECT 1 FROM habits) AS has_habits',
      variables: [Variable<String>(settingKey)],
      readsFrom: {settings, habits},
    ).watchSingle().map((row) {
      final settingValue = row.readNullable<String>('setting_value');
      if (settingValue != null) {
        return settingValue == 'true';
      }
      return row.read<int>('has_habits') != 0;
    });
  }

  /// One-shot counterpart of [watchHabitsEnabled].
  Future<bool> isHabitsEnabled(String settingKey) async {
    final settingValue = await getSetting(settingKey);
    if (settingValue != null) {
      return settingValue == 'true';
    }
    final rows = await (select(habits)..limit(1)).get();
    return rows.isNotEmpty;
  }

  Stream<List<Habit>> watchHabits({bool includeArchived = true}) {
    final query = select(habits);
    if (!includeArchived) {
      query.where((row) => row.archivedAt.isNull());
    }
    query.orderBy([
      (row) => OrderingTerm(expression: row.sortOrder),
      (row) => OrderingTerm(expression: row.createdAt),
      (row) => OrderingTerm(expression: row.title),
    ]);
    return query.watch();
  }

  Future<List<Habit>> allHabits() {
    return (select(habits)..orderBy([
          (row) => OrderingTerm(expression: row.sortOrder),
          (row) => OrderingTerm(expression: row.createdAt),
          (row) => OrderingTerm(expression: row.title),
        ]))
        .get();
  }

  Future<List<Habit>> habitsChangedSince(DateTime since) {
    return (select(
      habits,
    )..where((row) => row.updatedAt.isBiggerThanValue(since))).get();
  }

  Future<Habit?> getHabit(String id) {
    return (select(
      habits,
    )..where((row) => row.id.equals(id))).getSingleOrNull();
  }

  Stream<List<HabitEntry>> watchAllHabitEntries() {
    return (select(habitEntries)..orderBy([
          (row) => OrderingTerm(expression: row.day),
          (row) => OrderingTerm(expression: row.habitId),
        ]))
        .watch();
  }

  Future<List<HabitEntry>> allHabitEntries() => select(habitEntries).get();

  Future<List<HabitEntry>> habitEntriesChangedSince(DateTime since) {
    return (select(
      habitEntries,
    )..where((row) => row.updatedAt.isBiggerThanValue(since))).get();
  }

  Future<HabitEntry?> getHabitEntry(String habitId, String day) {
    return (select(habitEntries)
          ..where((row) => row.habitId.equals(habitId) & row.day.equals(day)))
        .getSingleOrNull();
  }

  Future<String> createHabit({
    required String title,
    String kind = 'build',
    String anchor = '',
    String minimumAction = '',
    String motivation = '',
    String ifThenPlan = '',
    int? reminderMinutes,
    int weekdays = 127,
    int? weeklyTarget,
    DateTime? now,
  }) async {
    final id = const Uuid().v4();
    final moment = now ?? DateTime.now();
    final order = await _nextHabitSortOrder();
    await into(habits).insert(
      HabitsCompanion.insert(
        id: id,
        title: title.trim(),
        kind: Value(kind),
        anchor: Value(anchor.trim()),
        minimumAction: Value(minimumAction.trim()),
        motivation: Value(motivation.trim()),
        ifThenPlan: Value(ifThenPlan.trim()),
        reminderMinutes: Value(reminderMinutes),
        weekdays: Value(weekdays),
        weeklyTarget: Value(weeklyTarget),
        sortOrder: Value(order),
        createdAt: Value(moment),
        updatedAt: Value(moment),
      ),
    );
    return id;
  }

  Future<int> _nextHabitSortOrder() async {
    final rows = await select(habits).get();
    var highest = 0;
    for (final row in rows) {
      if (row.sortOrder > highest) {
        highest = row.sortOrder;
      }
    }
    return highest + 1;
  }

  Future<void> updateHabit({
    required String id,
    required String title,
    required String kind,
    required String anchor,
    required String minimumAction,
    required String motivation,
    required String ifThenPlan,
    required int? reminderMinutes,
    required int weekdays,
    int? weeklyTarget,
    DateTime? now,
  }) {
    return (update(habits)..where((row) => row.id.equals(id))).write(
      HabitsCompanion(
        title: Value(title.trim()),
        kind: Value(kind),
        anchor: Value(anchor.trim()),
        minimumAction: Value(minimumAction.trim()),
        motivation: Value(motivation.trim()),
        ifThenPlan: Value(ifThenPlan.trim()),
        reminderMinutes: Value(reminderMinutes),
        weekdays: Value(weekdays),
        weeklyTarget: Value(weeklyTarget),
        updatedAt: Value(now ?? DateTime.now()),
      ),
    );
  }

  Future<void> setHabitArchived(
    String id, {
    required bool archived,
    DateTime? now,
  }) {
    final moment = now ?? DateTime.now();
    return (update(habits)..where((row) => row.id.equals(id))).write(
      HabitsCompanion(
        archivedAt: Value(archived ? moment : null),
        updatedAt: Value(moment),
      ),
    );
  }

  Future<void> setHabitEntry({
    required String habitId,
    required String day,
    required bool done,
    DateTime? updatedAt,
  }) {
    return into(habitEntries).insertOnConflictUpdate(
      HabitEntriesCompanion.insert(
        habitId: habitId,
        day: day,
        done: Value(done),
        updatedAt: Value(updatedAt ?? DateTime.now()),
      ),
    );
  }
}
