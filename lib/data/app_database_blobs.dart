part of 'app_database.dart';

/// Content-addressed remote blob cache and on-demand blob resolution.
extension AppDatabaseBlobs on AppDatabase {
  static const String blobCacheLimitSettingKey = 'blobCacheLimitMb';

  Future<void> recordSyncedBlob(String sha256, int size) {
    return into(syncedBlobs).insertOnConflictUpdate(
      SyncedBlobsCompanion.insert(sha256: sha256, size: Value(size)),
    );
  }

  Future<bool> isBlobSynced(String sha256) async {
    final row = await (select(
      syncedBlobs,
    )..where((item) => item.sha256.equals(sha256))).getSingleOrNull();
    return row != null;
  }

  Future<Set<String>> syncedBlobHashes() async {
    final query = selectOnly(syncedBlobs)..addColumns([syncedBlobs.sha256]);
    final rows = await query.get();
    return {
      for (final row in rows)
        if (row.read(syncedBlobs.sha256) != null) row.read(syncedBlobs.sha256)!,
    };
  }

  /// Returns the plaintext bytes for [sha256] when they are cached locally.
  ///
  /// The same content hash may back an attachment, an inline media blob or a
  /// note version; all three share one remote blob.
  Future<Uint8List?> localBlobBytes(String sha256) async {
    final media = await (select(
      mediaBlobs,
    )..where((row) => row.sha256.equals(sha256))).getSingleOrNull();
    if (media != null && media.cached && media.bytes.isNotEmpty) {
      // Media blob IDs are the SHA-256 of the canonical data URI, so the
      // remote blob's plaintext is that data URI (not the raw image bytes).
      return Uint8List.fromList(
        utf8.encode(buildImageDataUri(media.mimeType, media.bytes)),
      );
    }
    final attachmentRows =
        await (select(attachments)..where(
              (row) => row.sha256.equals(sha256) & row.cached.equals(true),
            ))
            .get();
    for (final row in attachmentRows) {
      if (row.bytes.isNotEmpty) {
        return row.bytes;
      }
    }
    final versionRows =
        await (select(noteVersions)..where(
              (row) =>
                  row.contentSha256.equals(sha256) &
                  row.contentCached.equals(true),
            ))
            .get();
    for (final row in versionRows) {
      if (row.content.isNotEmpty) {
        return Uint8List.fromList(utf8.encode(row.content));
      }
    }
    return null;
  }

  Future<void> cacheAttachmentBytes(String id, Uint8List bytes) async {
    await (update(attachments)..where((row) => row.id.equals(id))).write(
      AttachmentsCompanion(
        bytes: Value(bytes),
        cached: const Value(true),
        lastAccessedAt: Value(DateTime.now()),
      ),
    );
  }

  Future<void> cacheMediaBlobBytes(String sha256, Uint8List bytes) async {
    final existing = await (select(
      mediaBlobs,
    )..where((row) => row.sha256.equals(sha256))).getSingleOrNull();
    if (existing == null) {
      return;
    }
    await (update(mediaBlobs)..where((row) => row.sha256.equals(sha256))).write(
      MediaBlobsCompanion(
        bytes: Value(bytes),
        size: Value(bytes.length),
        cached: const Value(true),
        lastAccessedAt: Value(DateTime.now()),
      ),
    );
  }

  Future<void> cacheNoteVersionContent(int id, String content) async {
    await (update(noteVersions)..where((row) => row.id.equals(id))).write(
      NoteVersionsCompanion(
        content: Value(content),
        contentCached: const Value(true),
        lastAccessedAt: Value(DateTime.now()),
      ),
    );
  }

  Future<void> storeMediaBlobReference({
    required String sha256,
    required String mimeType,
    required int size,
    DateTime? createdAt,
    bool cached = false,
    Uint8List? bytes,
  }) async {
    final existing = await (select(
      mediaBlobs,
    )..where((row) => row.sha256.equals(sha256))).getSingleOrNull();
    if (existing != null) {
      if (existing.cached && cached == false) {
        return;
      }
      if (bytes != null && bytes.isNotEmpty) {
        await storeMediaBlob(
          sha256: sha256,
          mimeType: mimeType,
          bytes: bytes,
          createdAt: createdAt,
        );
      }
      return;
    }
    await into(mediaBlobs).insert(
      MediaBlobsCompanion.insert(
        sha256: sha256,
        mimeType: mimeType,
        size: size,
        bytes: bytes ?? Uint8List(0),
        cached: Value(cached && bytes != null && bytes.isNotEmpty),
        createdAt: createdAt == null ? const Value.absent() : Value(createdAt),
      ),
      mode: InsertMode.insertOrIgnore,
    );
  }

  Future<List<Map<String, dynamic>>> mediaBlobMetadataForHashes(
    Iterable<String> hashes,
  ) async {
    final values = hashes.toSet().toList();
    if (values.isEmpty) {
      return const [];
    }
    final rows = await (select(
      mediaBlobs,
    )..where((row) => row.sha256.isIn(values))).get();
    return [
      for (final row in rows)
        <String, dynamic>{
          'sha256': row.sha256,
          'mimeType': row.mimeType,
          'size': row.size,
          'createdAt': row.createdAt.toUtc().toIso8601String(),
        },
    ];
  }

  Future<List<AttachmentMetadata>> attachmentsMetadataForNotes(
    Iterable<int> noteIds,
  ) async {
    final values = noteIds.toSet().toList();
    if (values.isEmpty) {
      return const <AttachmentMetadata>[];
    }
    final query = selectOnly(attachments)
      ..addColumns([
        attachments.id,
        attachments.noteId,
        attachments.name,
        attachments.mimeType,
        attachments.size,
        attachments.sha256,
        attachments.createdAt,
      ])
      ..where(attachments.noteId.isIn(values))
      ..orderBy([OrderingTerm(expression: attachments.createdAt)]);
    return (await query.get()).map(_readAttachmentMetadata).toList();
  }

  Future<List<MediaBlob>> mediaBlobsMetadataForHashes(
    Iterable<String> hashes,
  ) async {
    final values = hashes.toSet().toList();
    if (values.isEmpty) {
      return const <MediaBlob>[];
    }
    final query = selectOnly(mediaBlobs)
      ..addColumns([
        mediaBlobs.sha256,
        mediaBlobs.mimeType,
        mediaBlobs.size,
        mediaBlobs.cached,
        mediaBlobs.lastAccessedAt,
        mediaBlobs.createdAt,
      ])
      ..where(mediaBlobs.sha256.isIn(values));
    final rows = await query.get();
    return [
      for (final row in rows)
        MediaBlob(
          sha256: row.read(mediaBlobs.sha256)!,
          mimeType: row.read(mediaBlobs.mimeType) ?? '',
          size: row.read(mediaBlobs.size) ?? 0,
          bytes: Uint8List(0),
          cached: row.read(mediaBlobs.cached) ?? false,
          lastAccessedAt: row.read(mediaBlobs.lastAccessedAt),
          createdAt:
              row.read(mediaBlobs.createdAt) ??
              DateTime.fromMillisecondsSinceEpoch(0),
        ),
    ];
  }

  Future<void> mergeAttachmentText({
    required String attachmentId,
    required int noteId,
    required String content,
    required String status,
    required String source,
    String pageStarts = '[]',
    DateTime? updatedAt,
  }) {
    return into(attachmentTexts).insertOnConflictUpdate(
      AttachmentTextsCompanion.insert(
        attachmentId: attachmentId,
        noteId: noteId,
        content: Value(content),
        status: Value(status),
        source: Value(source),
        pageStarts: Value(pageStarts),
        updatedAt: updatedAt == null ? const Value.absent() : Value(updatedAt),
      ),
    );
  }

  Future<void> upsertNoteImageTextRow({
    required int noteId,
    required String imageHash,
    required String content,
    required String status,
    DateTime? updatedAt,
  }) async {
    await into(noteImageTexts).insertOnConflictUpdate(
      NoteImageTextsCompanion.insert(
        noteId: noteId,
        imageHash: imageHash,
        content: Value(content),
        status: Value(status),
        updatedAt: updatedAt == null ? const Value.absent() : Value(updatedAt),
      ),
    );
    try {
      await customStatement('DELETE FROM image_search WHERE note_id = ?', [
        noteId,
      ]);
      await customStatement(
        "INSERT INTO image_search(note_id, body) "
        "SELECT note_id, group_concat(content, char(10)) "
        "FROM note_image_texts WHERE note_id = ? AND status = 'done' "
        "AND content <> '' GROUP BY note_id",
        [noteId],
      );
    } catch (_) {
      // FTS is optional; the LIKE fallback still works.
    }
  }

  Future<bool> attachmentTextsChangedSince(DateTime? since) async {
    final query = selectOnly(attachmentTexts)
      ..addColumns([attachmentTexts.updatedAt])
      ..limit(1);
    if (since != null) {
      query.where(attachmentTexts.updatedAt.isBiggerThanValue(since));
    }
    final rows = await query.get();
    return rows.isNotEmpty;
  }

  Future<bool> noteImageTextsChangedSince(DateTime? since) async {
    final query = selectOnly(noteImageTexts)
      ..addColumns([noteImageTexts.updatedAt])
      ..limit(1);
    if (since != null) {
      query.where(noteImageTexts.updatedAt.isBiggerThanValue(since));
    }
    final rows = await query.get();
    return rows.isNotEmpty;
  }

  Future<void> deleteObsoleteNoteImageTexts(
    int noteId,
    Set<String> hashes,
  ) async {
    await transaction(() async {
      if (hashes.isEmpty) {
        await (delete(
          noteImageTexts,
        )..where((row) => row.noteId.equals(noteId))).go();
      } else {
        await (delete(noteImageTexts)..where(
              (row) =>
                  row.noteId.equals(noteId) & row.imageHash.isNotIn(hashes),
            ))
            .go();
      }
      try {
        await customStatement('DELETE FROM image_search WHERE note_id = ?', [
          noteId,
        ]);
        await customStatement(
          "INSERT INTO image_search(note_id, body) "
          "SELECT note_id, group_concat(content, char(10)) "
          "FROM note_image_texts WHERE note_id = ? AND status = 'done' "
          "AND content <> '' GROUP BY note_id",
          [noteId],
        );
      } catch (_) {
        // FTS is optional.
      }
    });
  }

  Future<int> blobCacheLimitMb() async {
    final raw = await getSetting(blobCacheLimitSettingKey);
    final parsed = int.tryParse(raw ?? '');
    return (parsed ?? 1024).clamp(0, 1024 * 1024);
  }

  /// Evicts least-recently-used cached blobs (attachments, inline media and
  /// note versions) whose plaintext is confirmed to exist encrypted on Drive,
  /// keeping local cached bytes under the configured limit. Local-only blobs
  /// that were never synced are never evicted.
  Future<int> enforceBlobCacheLimit({int? limitMb}) async {
    final limit = (limitMb ?? await blobCacheLimitMb()) * 1024 * 1024;
    if (limit <= 0) {
      return 0;
    }
    final synced = await syncedBlobHashes();
    if (synced.isEmpty) {
      return 0;
    }
    // Query only metadata and SQL byte lengths — never materialize up to 1 GB
    // of cached blobs into RAM just to compute eviction order.
    final attachmentRows = await customSelect(
      'SELECT id, sha256, length(bytes) AS byte_len, last_accessed_at, created_at '
      'FROM attachments WHERE cached = 1 AND length(bytes) > 0',
    ).get();
    final mediaRows = await customSelect(
      'SELECT sha256, length(bytes) AS byte_len, last_accessed_at, created_at '
      'FROM media_blobs WHERE cached = 1 AND length(bytes) > 0',
    ).get();
    final versionRows = await customSelect(
      'SELECT id, content_sha256, length(CAST(content AS BLOB)) AS byte_len, '
      'last_accessed_at, created_at '
      'FROM note_versions WHERE content_cached = 1 AND content_sha256 IS NOT NULL '
      "AND content <> ''",
    ).get();

    DateTime readDate(Object? value) {
      return typeMapping.read(DriftSqlType.dateTime, value) ??
          DateTime.fromMillisecondsSinceEpoch(0);
    }

    final candidates = <_BlobCacheCandidate>[];
    var total = 0;
    for (final row in attachmentRows) {
      final sha = row.data['sha256'] as String?;
      final id = row.data['id'] as String?;
      final len = (row.data['byte_len'] as int?) ?? 0;
      if (sha == null || id == null || !synced.contains(sha) || len <= 0) {
        continue;
      }
      total += len;
      candidates.add(
        _BlobCacheCandidate(
          kind: _BlobCacheKind.attachment,
          sha256: sha,
          id: id,
          size: len,
          lastAccessed: readDate(
            row.data['last_accessed_at'] ?? row.data['created_at'],
          ),
        ),
      );
    }
    for (final row in mediaRows) {
      final sha = row.data['sha256'] as String?;
      final len = (row.data['byte_len'] as int?) ?? 0;
      if (sha == null || !synced.contains(sha) || len <= 0) {
        continue;
      }
      total += len;
      candidates.add(
        _BlobCacheCandidate(
          kind: _BlobCacheKind.media,
          sha256: sha,
          id: sha,
          size: len,
          lastAccessed: readDate(
            row.data['last_accessed_at'] ?? row.data['created_at'],
          ),
        ),
      );
    }
    for (final row in versionRows) {
      final sha = row.data['content_sha256'] as String?;
      final id = row.data['id'] as int?;
      final len = (row.data['byte_len'] as int?) ?? 0;
      if (sha == null || id == null || !synced.contains(sha) || len <= 0) {
        continue;
      }
      total += len;
      candidates.add(
        _BlobCacheCandidate(
          kind: _BlobCacheKind.version,
          sha256: sha,
          id: '$id',
          size: len,
          lastAccessed: readDate(
            row.data['last_accessed_at'] ?? row.data['created_at'],
          ),
        ),
      );
    }
    if (total <= limit) {
      return 0;
    }
    candidates.sort((a, b) => a.lastAccessed.compareTo(b.lastAccessed));
    var freed = 0;
    await transaction(() async {
      for (final candidate in candidates) {
        if (total <= limit) {
          break;
        }
        switch (candidate.kind) {
          case _BlobCacheKind.attachment:
            await (update(
              attachments,
            )..where((row) => row.id.equals(candidate.id))).write(
              AttachmentsCompanion(
                bytes: Value(Uint8List(0)),
                cached: const Value(false),
              ),
            );
          case _BlobCacheKind.media:
            await (update(
              mediaBlobs,
            )..where((row) => row.sha256.equals(candidate.id))).write(
              MediaBlobsCompanion(
                bytes: Value(Uint8List(0)),
                cached: const Value(false),
              ),
            );
          case _BlobCacheKind.version:
            final id = int.tryParse(candidate.id);
            if (id == null) {
              continue;
            }
            await (update(
              noteVersions,
            )..where((row) => row.id.equals(id))).write(
              const NoteVersionsCompanion(
                content: Value(''),
                contentCached: Value(false),
              ),
            );
        }
        total -= candidate.size;
        freed += candidate.size;
      }
    });
    return freed;
  }

  /// Fetches every evicted blob so a self-contained local backup can be
  /// exported. Returns the number of blobs that could not be fetched.
  Future<int> ensureAllBlobsCached() async {
    var failures = 0;
    final attachmentRows = await (select(
      attachments,
    )..where((row) => row.cached.equals(false))).get();
    for (final row in attachmentRows) {
      final bytes = await _fetchRemoteBlob(row.sha256);
      if (bytes == null || (row.size > 0 && bytes.length != row.size)) {
        failures++;
        continue;
      }
      await runInternalWrite(() => cacheAttachmentBytes(row.id, bytes));
    }
    final mediaRows = await (select(
      mediaBlobs,
    )..where((row) => row.cached.equals(false))).get();
    for (final row in mediaRows) {
      final payload = await _fetchRemoteBlob(row.sha256);
      if (payload == null) {
        failures++;
        continue;
      }
      final String uri;
      try {
        uri = utf8.decode(payload);
      } on FormatException {
        failures++;
        continue;
      }
      final raw = decodeDataUriBytes(uri);
      if (raw == null || (row.size > 0 && raw.length != row.size)) {
        failures++;
        continue;
      }
      await runInternalWrite(() => cacheMediaBlobBytes(row.sha256, raw));
    }
    final versionRows = await (select(
      noteVersions,
    )..where((row) => row.contentCached.equals(false))).get();
    for (final row in versionRows) {
      final sha = row.contentSha256;
      if (sha == null) {
        failures++;
        continue;
      }
      final payload = await _fetchRemoteBlob(sha);
      if (payload == null) {
        failures++;
        continue;
      }
      final String content;
      try {
        content = utf8.decode(payload);
      } on FormatException {
        failures++;
        continue;
      }
      await runInternalWrite(() => cacheNoteVersionContent(row.id, content));
    }
    return failures;
  }
}

enum _BlobCacheKind { attachment, media, version }

class _BlobCacheCandidate {
  const _BlobCacheCandidate({
    required this.kind,
    required this.sha256,
    required this.id,
    required this.size,
    required this.lastAccessed,
  });

  final _BlobCacheKind kind;
  final String sha256;
  final String id;
  final int size;
  final DateTime lastAccessed;
}
