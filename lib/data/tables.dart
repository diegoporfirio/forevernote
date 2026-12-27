import 'package:drift/drift.dart';

class Notebooks extends Table {
  IntColumn get id => integer().autoIncrement()();
  TextColumn get name => text().withLength(min: 1, max: 120)();
  TextColumn get color => text().nullable()();
  IntColumn get sortOrder => integer().withDefault(const Constant(0))();
  DateTimeColumn get createdAt => dateTime().withDefault(currentDateAndTime)();
  DateTimeColumn get updatedAt => dateTime().withDefault(currentDateAndTime)();
}

class Notes extends Table {
  IntColumn get id => integer().autoIncrement()();
  IntColumn get notebookId => integer().nullable().references(
    Notebooks,
    #id,
    onDelete: KeyAction.setNull,
  )();
  TextColumn get title => text().withDefault(const Constant(''))();
  TextColumn get content => text()();
  TextColumn get plainText => text().withDefault(const Constant(''))();
  BoolColumn get isPinned => boolean().withDefault(const Constant(false))();
  BoolColumn get isTrashed => boolean().withDefault(const Constant(false))();
  DateTimeColumn get createdAt => dateTime().withDefault(currentDateAndTime)();
  DateTimeColumn get updatedAt => dateTime().withDefault(currentDateAndTime)();
  IntColumn get revision => integer().withDefault(const Constant(1))();
}

class Tags extends Table {
  IntColumn get id => integer().autoIncrement()();
  TextColumn get name => text().withLength(min: 1, max: 60).unique()();
  TextColumn get color => text().nullable()();
  DateTimeColumn get updatedAt => dateTime().withDefault(currentDateAndTime)();
}

class NoteTags extends Table {
  IntColumn get noteId =>
      integer().references(Notes, #id, onDelete: KeyAction.cascade)();
  IntColumn get tagId =>
      integer().references(Tags, #id, onDelete: KeyAction.cascade)();

  @override
  Set<Column<Object>> get primaryKey => {noteId, tagId};
}

class Attachments extends Table {
  TextColumn get id => text()();
  IntColumn get noteId =>
      integer().references(Notes, #id, onDelete: KeyAction.cascade)();
  TextColumn get name => text()();
  TextColumn get mimeType => text()();
  IntColumn get size => integer()();
  TextColumn get sha256 => text()();
  BlobColumn get bytes => blob()();
  BoolColumn get cached => boolean().withDefault(const Constant(true))();
  DateTimeColumn get lastAccessedAt => dateTime().nullable()();
  DateTimeColumn get createdAt => dateTime().withDefault(currentDateAndTime)();

  @override
  Set<Column<Object>> get primaryKey => {id};
}

/// Content-addressed media blobs referenced from note history, snapshots and
/// deltas instead of repeating inline Base64 images in every version.
class MediaBlobs extends Table {
  TextColumn get sha256 => text()();
  TextColumn get mimeType => text()();
  IntColumn get size => integer()();
  BlobColumn get bytes => blob()();
  BoolColumn get cached => boolean().withDefault(const Constant(true))();
  DateTimeColumn get lastAccessedAt => dateTime().nullable()();
  DateTimeColumn get createdAt => dateTime().withDefault(currentDateAndTime)();

  @override
  Set<Column<Object>> get primaryKey => {sha256};
}

/// Content-addressed blobs known to exist encrypted in the Drive `blobs/`
/// folder. Only these blobs can be evicted from the local cache and fetched
/// again on demand; local-only blobs are never dropped before syncing.
class SyncedBlobs extends Table {
  TextColumn get sha256 => text()();
  IntColumn get size => integer().withDefault(const Constant(0))();
  DateTimeColumn get uploadedAt => dateTime().withDefault(currentDateAndTime)();

  @override
  Set<Column<Object>> get primaryKey => {sha256};
}

class Settings extends Table {
  TextColumn get key => text()();
  TextColumn get value => text()();

  @override
  Set<Column<Object>> get primaryKey => {key};
}

/// Maps local IDs (integers, specific to each database) to stable
/// identifiers used in sync between devices.
class SyncIds extends Table {
  TextColumn get entity => text()();
  IntColumn get localId => integer()();
  TextColumn get syncId => text()();

  @override
  Set<Column<Object>> get primaryKey => {entity, localId};
}

/// Drive deltas already applied by this device, keyed by the Drive file ID
/// (the stable identity the sync manifest also uses). The file name is kept
/// only for diagnostics and legacy-name fallback during migration.
class AppliedDeltas extends Table {
  TextColumn get fileId => text()();
  TextColumn get fileName => text()();
  DateTimeColumn get appliedAt => dateTime().withDefault(currentDateAndTime)();

  @override
  Set<Column<Object>> get primaryKey => {fileId};
}

/// Retired sync IDs that must keep resolving to a canonical sync ID.
///
/// When two devices create the same-named tag before their first sync, the
/// losing sync ID is recorded here instead of overwriting the local tag's
/// mapping, so a third device referencing either ID still resolves.
class SyncIdAliases extends Table {
  TextColumn get entity => text()();
  TextColumn get retiredSyncId => text()();
  TextColumn get canonicalSyncId => text()();

  @override
  Set<Column<Object>> get primaryKey => {entity, retiredSyncId};
}

/// Tombstones of permanently deleted entities, so the deletion
/// propagates during sync instead of the note being resurrected.
class SyncTombstones extends Table {
  TextColumn get entity => text()();
  TextColumn get syncId => text()();
  DateTimeColumn get deletedAt => dateTime()();

  @override
  Set<Column<Object>> get primaryKey => {entity, syncId};
}

/// Reusable note templates (meeting, journal, idea, etc.).
class NoteTemplates extends Table {
  IntColumn get id => integer().autoIncrement()();
  TextColumn get name => text().withLength(min: 1, max: 80)();
  TextColumn get title => text().withDefault(const Constant(''))();
  TextColumn get content => text()();
  TextColumn get plainText => text().withDefault(const Constant(''))();
  DateTimeColumn get createdAt => dateTime().withDefault(currentDateAndTime)();
  DateTimeColumn get updatedAt => dateTime().withDefault(currentDateAndTime)();
}

/// Local version history of a note, preserved before each change.
class NoteVersions extends Table {
  IntColumn get id => integer().autoIncrement()();
  IntColumn get noteId =>
      integer().references(Notes, #id, onDelete: KeyAction.cascade)();
  TextColumn get title => text()();
  TextColumn get content => text()();
  TextColumn get plainText => text()();
  TextColumn get contentSha256 => text().nullable()();
  BoolColumn get contentCached => boolean().withDefault(const Constant(true))();
  DateTimeColumn get lastAccessedAt => dateTime().nullable()();
  TextColumn get label => text().nullable()();
  BoolColumn get isCheckpoint => boolean().withDefault(const Constant(false))();
  DateTimeColumn get createdAt => dateTime().withDefault(currentDateAndTime)();
}

/// Local recovery points created before syncs and restorations.
///
/// They hold a full compressed snapshot inside the encrypted database
/// itself, to undo an unexpected merge without relying on the cloud.
class RecoveryPoints extends Table {
  IntColumn get id => integer().autoIncrement()();
  DateTimeColumn get createdAt => dateTime().withDefault(currentDateAndTime)();
  TextColumn get reason => text()();
  IntColumn get noteCount => integer().withDefault(const Constant(0))();
  IntColumn get attachmentCount => integer().withDefault(const Constant(0))();
  BlobColumn get data => blob()();
}

/// Local reminders attached to notes.
class Reminders extends Table {
  IntColumn get id => integer().autoIncrement()();
  IntColumn get noteId =>
      integer().references(Notes, #id, onDelete: KeyAction.cascade)();
  DateTimeColumn get remindAt => dateTime()();
  TextColumn get message => text().withDefault(const Constant(''))();
  BoolColumn get done => boolean().withDefault(const Constant(false))();
  TextColumn get recurrence => text().withDefault(const Constant('none'))();
  DateTimeColumn get createdAt => dateTime().withDefault(currentDateAndTime)();
  DateTimeColumn get updatedAt => dateTime().nullable()();
}

/// Extracted text from an attachment (PDF text layer or OCR), used by search.
class AttachmentTexts extends Table {
  TextColumn get attachmentId =>
      text().references(Attachments, #id, onDelete: KeyAction.cascade)();
  IntColumn get noteId =>
      integer().references(Notes, #id, onDelete: KeyAction.cascade)();
  TextColumn get content => text().withDefault(const Constant(''))();
  TextColumn get status => text().withDefault(const Constant('pending'))();
  TextColumn get source => text().withDefault(const Constant(''))();
  TextColumn get pageStarts => text().withDefault(const Constant('[]'))();
  DateTimeColumn get updatedAt => dateTime().withDefault(currentDateAndTime)();

  @override
  Set<Column<Object>> get primaryKey => {attachmentId};
}

/// OCR text for images embedded directly in a note's rich content.
class NoteImageTexts extends Table {
  IntColumn get noteId =>
      integer().references(Notes, #id, onDelete: KeyAction.cascade)();
  TextColumn get imageHash => text()();
  TextColumn get content => text().withDefault(const Constant(''))();
  TextColumn get status => text().withDefault(const Constant('pending'))();
  DateTimeColumn get updatedAt => dateTime().withDefault(currentDateAndTime)();

  @override
  Set<Column<Object>> get primaryKey => {noteId, imageHash};
}

/// User-defined habits shown on the home dashboard and in the habits
/// notebook. IDs are UUIDs so devices can merge rows without local ID mapping.
class Habits extends Table {
  TextColumn get id => text()();
  TextColumn get title => text()();
  TextColumn get kind => text().withDefault(const Constant('build'))();
  TextColumn get anchor => text().withDefault(const Constant(''))();
  TextColumn get minimumAction => text().withDefault(const Constant(''))();
  TextColumn get motivation => text().withDefault(const Constant(''))();
  TextColumn get ifThenPlan => text().withDefault(const Constant(''))();
  IntColumn get reminderMinutes => integer().nullable()();
  IntColumn get weekdays => integer().withDefault(const Constant(127))();

  /// Weekly quota (1..7 times per week). Null keeps the fixed-weekday schedule.
  IntColumn get weeklyTarget => integer().nullable()();
  IntColumn get sortOrder => integer().withDefault(const Constant(0))();
  DateTimeColumn get createdAt => dateTime().withDefault(currentDateAndTime)();
  DateTimeColumn get updatedAt => dateTime().withDefault(currentDateAndTime)();
  DateTimeColumn get archivedAt => dateTime().nullable()();

  @override
  Set<Column<Object>> get primaryKey => {id};
}

/// Per-day habit completion. Days are local calendar days (`YYYY-MM-DD`) so
/// consecutive checks stay aligned with the user's wall clock.
class HabitEntries extends Table {
  TextColumn get habitId =>
      text().references(Habits, #id, onDelete: KeyAction.cascade)();
  TextColumn get day => text()();
  BoolColumn get done => boolean().withDefault(const Constant(false))();
  DateTimeColumn get updatedAt => dateTime().withDefault(currentDateAndTime)();

  @override
  Set<Column<Object>> get primaryKey => {habitId, day};
}

/// Two versions of the same note preserved when devices edit it concurrently.
class NoteConflicts extends Table {
  IntColumn get id => integer().autoIncrement()();
  IntColumn get noteId =>
      integer().references(Notes, #id, onDelete: KeyAction.cascade)();
  IntColumn get otherNoteId => integer().nullable().references(
    Notes,
    #id,
    onDelete: KeyAction.setNull,
  )();
  TextColumn get localTitle => text()();
  TextColumn get localContent => text()();
  TextColumn get remoteTitle => text()();
  TextColumn get remoteContent => text()();
  DateTimeColumn get createdAt => dateTime().withDefault(currentDateAndTime)();
  DateTimeColumn get resolvedAt => dateTime().nullable()();
}
