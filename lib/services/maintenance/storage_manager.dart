import '../../core/delta_utils.dart';
import '../../data/app_database.dart';

class StorageNoteEntry {
  const StorageNoteEntry({
    required this.id,
    required this.title,
    required this.bytes,
  });

  final int id;
  final String title;
  final int bytes;
}

class DuplicateAttachmentGroup {
  const DuplicateAttachmentGroup({
    required this.sha256,
    required this.attachments,
    required this.wastedBytes,
  });

  final String sha256;
  final List<AttachmentMetadata> attachments;
  final int wastedBytes;
}

class StorageReport {
  const StorageReport({
    required this.totalNoteBytes,
    required this.totalAttachmentBytes,
    required this.totalMediaBytes,
    required this.largestNotes,
    required this.largestAttachments,
    required this.duplicateAttachments,
    required this.duplicateWastedBytes,
    required this.orphanMediaHashes,
    required this.orphanMediaBytes,
    required this.trashTotal,
    required this.trashCandidates30Days,
    required this.trashCandidates90Days,
    required this.cutoff30Days,
    required this.cutoff90Days,
  });

  final int totalNoteBytes;
  final int totalAttachmentBytes;
  final int totalMediaBytes;
  final List<StorageNoteEntry> largestNotes;
  final List<AttachmentMetadata> largestAttachments;
  final List<DuplicateAttachmentGroup> duplicateAttachments;
  final int duplicateWastedBytes;
  final Set<String> orphanMediaHashes;
  final int orphanMediaBytes;
  final int trashTotal;
  final int trashCandidates30Days;
  final int trashCandidates90Days;
  final DateTime cutoff30Days;
  final DateTime cutoff90Days;

  int get totalBytes => totalNoteBytes + totalAttachmentBytes + totalMediaBytes;
}

class StorageManager {
  StorageManager(this._database, {DateTime Function()? now})
    : _now = now ?? DateTime.now;

  final AppDatabase _database;
  final DateTime Function() _now;

  Future<StorageReport> analyze() async {
    final now = _now();
    final cutoff30 = now.subtract(const Duration(days: 30));
    final cutoff90 = now.subtract(const Duration(days: 90));
    final noteTotal = await _database
        .customSelect(
          'SELECT COALESCE(SUM(LENGTH(CAST(content AS BLOB))), 0) AS total FROM notes',
        )
        .getSingle();
    final totalNoteBytes = noteTotal.read<int>('total');
    final noteRows = await _database
        .customSelect(
          'SELECT id, title, LENGTH(CAST(content AS BLOB)) AS size '
          'FROM notes ORDER BY size DESC LIMIT 10',
        )
        .get();
    final largestNotes = [
      for (final row in noteRows)
        StorageNoteEntry(
          id: row.read<int>('id'),
          title: row.read<String?>('title') ?? '',
          bytes: row.read<int>('size'),
        ),
    ];

    final attachmentTotal = await _database
        .customSelect('SELECT COALESCE(SUM(size), 0) AS total FROM attachments')
        .getSingle();
    final totalAttachmentBytes = attachmentTotal.read<int>('total');
    final allAttachments = await _database.allAttachmentMetadata();
    final largestAttachments = [...allAttachments]
      ..sort((a, b) => b.size.compareTo(a.size));
    final byHash = <String, List<AttachmentMetadata>>{};
    for (final attachment in allAttachments) {
      if (attachment.sha256.isEmpty) {
        continue;
      }
      byHash.putIfAbsent(attachment.sha256, () => []).add(attachment);
    }
    final duplicates = <DuplicateAttachmentGroup>[];
    var duplicateWastedBytes = 0;
    for (final entry in byHash.entries) {
      if (entry.value.length <= 1) {
        continue;
      }
      final wasted = entry.value
          .skip(1)
          .fold<int>(0, (total, item) => total + item.size);
      duplicateWastedBytes += wasted;
      duplicates.add(
        DuplicateAttachmentGroup(
          sha256: entry.key,
          attachments: entry.value,
          wastedBytes: wasted,
        ),
      );
    }
    duplicates.sort((a, b) => b.wastedBytes.compareTo(a.wastedBytes));

    final mediaTotal = await _database
        .customSelect('SELECT COALESCE(SUM(size), 0) AS total FROM media_blobs')
        .getSingle();
    final totalMediaBytes = mediaTotal.read<int>('total');
    final mediaRows = await _database
        .customSelect('SELECT sha256, size FROM media_blobs')
        .get();
    final referenced = <String>{};
    final contentRows = await _database
        .customSelect(
          'SELECT content FROM notes UNION ALL SELECT content FROM note_versions',
        )
        .get();
    for (final row in contentRows) {
      final content = row.read<String?>('content') ?? '';
      if (content.contains(mediaReferencePrefix)) {
        referenced.addAll(mediaReferenceHashesInContent(content));
      }
    }
    final orphanHashes = <String>{};
    var orphanBytes = 0;
    for (final row in mediaRows) {
      final hash = row.read<String>('sha256');
      if (!referenced.contains(hash)) {
        orphanHashes.add(hash);
        orphanBytes += row.read<int>('size');
      }
    }

    final trashRows = await (_database.select(
      _database.notes,
    )..where((row) => row.isTrashed.equals(true))).get();
    final trashCandidates30 = trashRows
        .where((note) => note.updatedAt.isBefore(cutoff30))
        .length;
    final trashCandidates90 = trashRows
        .where((note) => note.updatedAt.isBefore(cutoff90))
        .length;

    return StorageReport(
      totalNoteBytes: totalNoteBytes,
      totalAttachmentBytes: totalAttachmentBytes,
      totalMediaBytes: totalMediaBytes,
      largestNotes: largestNotes,
      largestAttachments: largestAttachments.take(10).toList(),
      duplicateAttachments: duplicates.take(20).toList(),
      duplicateWastedBytes: duplicateWastedBytes,
      orphanMediaHashes: orphanHashes,
      orphanMediaBytes: orphanBytes,
      trashTotal: trashRows.length,
      trashCandidates30Days: trashCandidates30,
      trashCandidates90Days: trashCandidates90,
      cutoff30Days: cutoff30,
      cutoff90Days: cutoff90,
    );
  }

  Future<int> removeOrphanMedia(StorageReport report) async {
    final hashes = report.orphanMediaHashes.toSet();
    if (hashes.isEmpty) {
      return 0;
    }
    await _database.deleteMediaBlobs(hashes);
    return hashes.length;
  }

  Future<int> purgeTrashOlderThanDays(int days) {
    final cutoff = _now().subtract(Duration(days: days));
    return _database.purgeTrashOlderThan(cutoff);
  }
}
