import 'dart:async';
import 'dart:convert';
import 'dart:typed_data';

import 'package:crypto/crypto.dart';
import 'package:flutter/foundation.dart' show visibleForTesting;
import 'package:googleapis/drive/v3.dart' as drive;
import 'package:googleapis_auth/googleapis_auth.dart'
    show AccessDeniedException;
import 'package:http/http.dart' as http;

import '../../core/app_config.dart';
import '../../l10n/app_strings.dart';
import '../../security/vault_models.dart';
import 'google_auth.dart';
import 'google_auth_sign_in.dart';
import 'snapshot_file.dart';
import 'sync_blob_file.dart';
import '../sync/sync_manifest.dart';
import 'stream_digest.dart';

class DriveBackupFile {
  const DriveBackupFile({
    required this.id,
    required this.name,
    required this.size,
    required this.createdAt,
  });

  final String id;
  final String name;
  final int size;
  final DateTime? createdAt;
}

class DriveUploadResult {
  const DriveUploadResult({required this.file, required this.sha256});

  final DriveBackupFile file;
  final String sha256;
}

class DriveException implements Exception {
  const DriveException(this.message);

  final String message;

  @override
  String toString() => message;
}

DriveException _driveError(
  String message, [
  Map<String, Object?> args = const <String, Object?>{},
]) => DriveException(AppStrings.tr(message, args: args));

GoogleAuthException _sessionExpired() => GoogleAuthException(
  AppStrings.tr('A sessão do Google expirou. Entre novamente.'),
);

/// Canonical `vault.json` bytes for [metadata]: the exact encoding
/// [GoogleDriveService.uploadVaultMetadata] writes, derived from the
/// parsed object (never from raw file bytes) so every device hashes the
/// same representation.
Uint8List vaultMetadataBytes(VaultMetadata metadata) =>
    Uint8List.fromList(utf8.encode(jsonEncode(metadata.toJson())));

/// SHA-256 (hex) of [vaultMetadataBytes]. Recorded in the sealed sync
/// manifest together with `metadataVersion` so a rolled-back
/// `vault.json` can be detected by other devices.
String vaultMetadataSha256(VaultMetadata metadata) =>
    sha256.convert(vaultMetadataBytes(metadata)).toString();

class GoogleDriveService {
  GoogleDriveService(
    this._auth, {
    this.retryDelays = const [
      Duration(milliseconds: 300),
      Duration(milliseconds: 900),
    ],
    this.requestTimeout = const Duration(seconds: 60),
  });

  final GoogleAuthService _auth;
  final List<Duration> retryDelays;
  final Duration requestTimeout;
  String? _rootFolderId;
  String? _snapshotsFolderId;
  String? _deltasFolderId;
  String? _blobsFolderId;
  String? _notesFolderId;
  bool _hasDuplicateFolders = false;

  static String noteSyncFileName(String syncId) => 'note_$syncId.fns';

  static String _escapeDriveQuery(String value) =>
      value.replaceAll(r'\', r'\\').replaceAll("'", r"\'");

  void _clearFolderCache() {
    _rootFolderId = null;
    _snapshotsFolderId = null;
    _deltasFolderId = null;
    _blobsFolderId = null;
    _notesFolderId = null;
    _hasDuplicateFolders = false;
  }

  /// True when folder resolution found more than one candidate folder (for
  /// example two devices creating the root concurrently). The oldest folder
  /// is always chosen deterministically so every device converges on it;
  /// callers surface this so the user knows duplicates exist.
  bool get hasDuplicateFolders => _hasDuplicateFolders;

  bool get isConfigured => _auth.isConfigured;
  bool get requiresWebButton => _auth.requiresWebButton;
  String? get accountEmail => _auth.accountEmail;

  Future<bool> hasSavedSession() async {
    try {
      return await _auth.hasSavedSession();
    } catch (_) {
      return false;
    }
  }

  Future<void> connect() async {
    final client = await _auth.client(interactive: true);
    client.close();
  }

  Future<void> disconnect() async {
    await _auth.signOut();
    _rootFolderId = null;
    _snapshotsFolderId = null;
    _deltasFolderId = null;
    _blobsFolderId = null;
    _notesFolderId = null;
    _hasDuplicateFolders = false;
  }

  Future<T> _withClient<T>(
    Future<T> Function(drive.DriveApi api) action,
  ) async {
    final canRetryAuth =
        _auth is GoogleSignInAuthService && _auth.supportsSilentTokenRetry;
    var retriedAuth = false;
    for (var attempt = 0; ; attempt++) {
      final rawClient = await _auth.client();
      final client = _TimeoutHttpClient(rawClient, requestTimeout);
      var retryDelay = Duration.zero;
      var retryImmediately = false;
      try {
        final api = drive.DriveApi(client);
        return await action(api);
      } on drive.DetailedApiRequestError catch (error) {
        if (error.status == 404) {
          _clearFolderCache();
        }
        if (error.status == 401) {
          if (canRetryAuth && !retriedAuth) {
            retriedAuth = true;
            retryImmediately = true;
          } else {
            throw _sessionExpired();
          }
        } else if (_isRetryableStatus(error.status) &&
            attempt < retryDelays.length) {
          retryDelay = retryDelays[attempt];
        } else {
          throw _driveError(_describe(error));
        }
      } on AccessDeniedException {
        throw _sessionExpired();
      } on GoogleAuthException {
        if (canRetryAuth && !retriedAuth) {
          retriedAuth = true;
          retryImmediately = true;
        } else {
          rethrow;
        }
      } on DriveException {
        rethrow;
      } on FormatException {
        rethrow;
      } on Exception catch (error) {
        if (_isRetryableNetworkError(error) && attempt < retryDelays.length) {
          retryDelay = retryDelays[attempt];
        } else {
          throw _driveError('Falha ao falar com o Google Drive: {error}', {
            'error': error,
          });
        }
      } finally {
        client.close();
      }
      if (!retryImmediately) {
        await Future<void>.delayed(retryDelay);
      }
    }
  }

  static bool _isRetryableNetworkError(Object error) {
    if (error is TimeoutException || error is http.ClientException) {
      return true;
    }
    final message = error.toString().toLowerCase();
    return message.contains('socketexception') ||
        message.contains('handshakeexception') ||
        message.contains('httpexception') ||
        message.contains('failed host lookup') ||
        message.contains('connection reset') ||
        message.contains('connection closed') ||
        message.contains('connection refused') ||
        message.contains('network is unreachable') ||
        message.contains('timed out');
  }

  static bool _isRetryableStatus(int? status) =>
      status == 429 ||
      status == 500 ||
      status == 502 ||
      status == 503 ||
      status == 504;

  String _describe(drive.DetailedApiRequestError error) {
    return switch (error.status) {
      401 => AppStrings.tr('A sessão do Google expirou. Entre novamente.'),
      403 => AppStrings.tr(
        'O Google Drive negou o acesso. Verifique se a permissão do Drive foi concedida.',
      ),
      404 => AppStrings.tr('O arquivo não existe mais no Drive.'),
      429 => AppStrings.tr(
        'Muitas requisições ao Drive. Tente novamente em instantes.',
      ),
      _ => AppStrings.tr(
        'Erro do Google Drive ({status}): {message}',
        args: {'status': error.status, 'message': error.message},
      ),
    };
  }

  Future<String?> _findRootFolder(drive.DriveApi api) async {
    // Do not filter by `'root' in parents`: with the drive.file scope the app
    // cannot query the Drive root, so that filter returns nothing and a new
    // ForeverNote folder is created on every launch. Under drive.file the
    // name/mimeType search only returns folders created by this app.
    final rootList = await api.files.list(
      q:
          "name = '${AppConfig.driveFolderName}' and "
          "mimeType = 'application/vnd.google-apps.folder' and trashed = false",
      spaces: 'drive',
      orderBy: 'createdTime',
      pageSize: 10,
      $fields: 'files(id,name,createdTime)',
    );
    if (rootList.files == null || rootList.files!.isEmpty) {
      return null;
    }
    // Two devices racing the first sync can create duplicate roots. Always
    // converging on the oldest keeps every session on the same folder
    // instead of splitting backups across folders per launch.
    if (rootList.files!.length > 1) {
      _hasDuplicateFolders = true;
    }
    return rootList.files!.first.id;
  }

  Future<String?> _findChildFolder(
    drive.DriveApi api, {
    required String name,
    required String parentId,
  }) async {
    final list = await api.files.list(
      q:
          "name = '$name' and "
          "'$parentId' in parents and "
          "mimeType = 'application/vnd.google-apps.folder' and trashed = false",
      spaces: 'drive',
      orderBy: 'createdTime',
      pageSize: 10,
      $fields: 'files(id,name,createdTime)',
    );
    if (list.files == null || list.files!.isEmpty) {
      return null;
    }
    if (list.files!.length > 1) {
      _hasDuplicateFolders = true;
    }
    return list.files!.first.id;
  }

  Future<void> _ensureFolders(drive.DriveApi api) async {
    if (_rootFolderId != null &&
        _snapshotsFolderId != null &&
        _deltasFolderId != null &&
        _blobsFolderId != null &&
        _notesFolderId != null) {
      return;
    }

    var rootId = await _findRootFolder(api);
    if (rootId == null) {
      final created = await api.files.create(
        drive.File(
          name: AppConfig.driveFolderName,
          mimeType: 'application/vnd.google-apps.folder',
          parents: const ['root'],
        ),
        $fields: 'id',
      );
      rootId = created.id;
    }
    if (rootId == null) {
      throw _driveError('Não foi possível criar a pasta no Drive.');
    }
    _rootFolderId = rootId;

    var snapshotsId = await _findChildFolder(
      api,
      name: AppConfig.driveSnapshotsFolderName,
      parentId: rootId,
    );
    if (snapshotsId == null) {
      final created = await api.files.create(
        drive.File(
          name: AppConfig.driveSnapshotsFolderName,
          mimeType: 'application/vnd.google-apps.folder',
          parents: [rootId],
        ),
        $fields: 'id',
      );
      snapshotsId = created.id;
    }
    if (snapshotsId == null) {
      throw _driveError('Não foi possível criar a pasta de backups no Drive.');
    }
    _snapshotsFolderId = snapshotsId;

    var deltasId = await _findChildFolder(
      api,
      name: AppConfig.driveDeltasFolderName,
      parentId: rootId,
    );
    if (deltasId == null) {
      final created = await api.files.create(
        drive.File(
          name: AppConfig.driveDeltasFolderName,
          mimeType: 'application/vnd.google-apps.folder',
          parents: [rootId],
        ),
        $fields: 'id',
      );
      deltasId = created.id;
    }
    if (deltasId == null) {
      throw _driveError(
        'Não foi possível criar a pasta de sincronização no Drive.',
      );
    }
    _deltasFolderId = deltasId;

    var blobsId = await _findChildFolder(
      api,
      name: AppConfig.driveBlobsFolderName,
      parentId: rootId,
    );
    if (blobsId == null) {
      final created = await api.files.create(
        drive.File(
          name: AppConfig.driveBlobsFolderName,
          mimeType: 'application/vnd.google-apps.folder',
          parents: [rootId],
        ),
        $fields: 'id',
      );
      blobsId = created.id;
    }
    if (blobsId == null) {
      throw _driveError('Não foi possível criar a pasta de blobs no Drive.');
    }
    _blobsFolderId = blobsId;

    var notesId = await _findChildFolder(
      api,
      name: AppConfig.driveNotesFolderName,
      parentId: rootId,
    );
    if (notesId == null) {
      final created = await api.files.create(
        drive.File(
          name: AppConfig.driveNotesFolderName,
          mimeType: 'application/vnd.google-apps.folder',
          parents: [rootId],
        ),
        $fields: 'id',
      );
      notesId = created.id;
    }
    if (notesId == null) {
      throw _driveError('Não foi possível criar a pasta de notas no Drive.');
    }
    _notesFolderId = notesId;
  }

  /// Finds the encrypted content-addressed blob file for [sha256Hex], or null
  /// when it was not uploaded yet.
  Future<DriveBackupFile?> findBlob(String sha256Hex) {
    return _withClient((api) async {
      await _ensureFolders(api);
      final name = _escapeDriveQuery(SyncBlobFile.fileNameFor(sha256Hex));
      final list = await api.files.list(
        q: "name = '$name' and '$_blobsFolderId' in parents and trashed = false",
        spaces: 'drive',
        orderBy: 'createdTime',
        pageSize: 10,
        $fields: 'files(id,name,size,createdTime)',
      );
      final files = list.files;
      if (files == null || files.isEmpty) {
        return null;
      }
      final file = files.first;
      if (file.id == null) {
        return null;
      }
      return DriveBackupFile(
        id: file.id!,
        name: file.name ?? name,
        size: int.tryParse(file.size ?? '') ?? 0,
        createdAt: file.createdTime,
      );
    });
  }

  /// Uploads an already sealed encrypted blob by deterministic name. A retry
  /// updates the existing file instead of creating duplicates.
  Future<DriveBackupFile> uploadBlobStream({
    required String sha256Hex,
    required Stream<List<int>> Function() bytes,
  }) async {
    final fileName = SyncBlobFile.fileNameFor(sha256Hex);
    return _withClient((api) async {
      await _ensureFolders(api);
      final parentId = _blobsFolderId!;
      String? createdFileId;
      var createdNewFile = false;
      try {
        final digest = StreamDigest();
        var total = 0;
        final transformed = bytes().transform(
          StreamTransformer<List<int>, List<int>>.fromHandlers(
            handleData: (chunk, sink) {
              total += chunk.length;
              if (total > SyncBlobFile.defaultMaxBlobBytes + 1024 * 1024) {
                sink.addError(
                  _driveError(
                    'O blob de sincronização excede o limite de tamanho permitido ({size} bytes).',
                    {'size': SyncBlobFile.defaultMaxBlobBytes},
                  ),
                );
                return;
              }
              digest.add(chunk);
              sink.add(chunk);
            },
            handleError: (error, stackTrace, sink) {
              sink.addError(error, stackTrace);
            },
            handleDone: (sink) {
              digest.close();
              sink.close();
            },
          ),
        );
        final media = drive.Media(
          transformed,
          null,
          contentType: 'application/octet-stream',
        );
        final escapedName = _escapeDriveQuery(fileName);
        final existingList = await api.files.list(
          q: "name = '$escapedName' and '$parentId' in parents and trashed = false",
          spaces: 'drive',
          orderBy: 'createdTime',
          pageSize: 10,
          $fields: 'files(id,name)',
        );
        final existing =
            (existingList.files != null && existingList.files!.isNotEmpty)
            ? existingList.files!.first
            : null;
        final uploadOptions = drive.ResumableUploadOptions(
          chunkSize: SnapshotFile.streamChunkSize,
          numberOfAttempts: retryDelays.isEmpty ? 1 : retryDelays.length + 1,
          backoffFunction: (failedAttempts) {
            final index = failedAttempts - 1;
            if (index < 0 || index >= retryDelays.length) {
              return null;
            }
            return retryDelays[index];
          },
        );
        final drive.File created;
        if (existing?.id != null) {
          createdFileId = existing!.id;
          // Drive API v3 forbids writing `parents` in files.update (PATCH).
          created = await api.files.update(
            drive.File(name: fileName),
            existing.id!,
            uploadMedia: media,
            uploadOptions: uploadOptions,
            $fields: 'id,name,size,createdTime',
          );
        } else {
          created = await api.files.create(
            drive.File(name: fileName, parents: [parentId]),
            uploadMedia: media,
            uploadOptions: uploadOptions,
            $fields: 'id,name,size,createdTime',
          );
          createdFileId = created.id;
          createdNewFile = true;
        }
        final uploadedSize = int.tryParse(created.size ?? '') ?? total;
        if (uploadedSize != total) {
          if (createdNewFile) {
            await _deleteFileQuietly(api, createdFileId);
          }
          createdFileId = null;
          throw _driveError(
            'O Google Drive recebeu {size} bytes, mas o blob tem {expected}. O arquivo foi removido.',
            {'size': uploadedSize, 'expected': total},
          );
        }
        return DriveBackupFile(
          id: created.id ?? '',
          name: created.name ?? fileName,
          size: uploadedSize,
          createdAt: created.createdTime,
        );
      } catch (_) {
        if (createdNewFile) {
          await _deleteFileQuietly(api, createdFileId);
        }
        rethrow;
      }
    });
  }

  Stream<List<int>> downloadBlobStream(String fileId, {int? expectedSize}) {
    return _downloadFileStream(
      fileId,
      expectedSize: expectedSize,
      maxBytes: SyncBlobFile.defaultMaxBlobBytes + 1024 * 1024,
    );
  }

  /// Finds the encrypted single-note sync file (`notes/note_<syncId>.fns`).
  Future<DriveBackupFile?> findNoteSyncFile(String syncId) {
    final fileName = noteSyncFileName(syncId);
    return _withClient((api) async {
      await _ensureFolders(api);
      final escaped = _escapeDriveQuery(fileName);
      final list = await api.files.list(
        q: "name = '$escaped' and '$_notesFolderId' in parents and trashed = false",
        spaces: 'drive',
        orderBy: 'createdTime',
        pageSize: 10,
        $fields: 'files(id,name,size,createdTime)',
      );
      final files = list.files;
      if (files == null || files.isEmpty) {
        return null;
      }
      final file = files.first;
      if (file.id == null) {
        return null;
      }
      return DriveBackupFile(
        id: file.id!,
        name: file.name ?? fileName,
        size: int.tryParse(file.size ?? '') ?? 0,
        createdAt: file.createdTime,
      );
    });
  }

  /// Uploads or updates a sealed single-note sync file by deterministic name.
  Future<DriveUploadResult> uploadNoteSyncFile({
    required String syncId,
    required Uint8List bytes,
  }) {
    return _uploadSealedStream(
      fileName: noteSyncFileName(syncId),
      bytes: () => Stream<List<int>>.value(bytes),
      snapshot: false,
      noteSync: true,
    );
  }

  Future<void> uploadVaultMetadata(VaultMetadata metadata) async {
    final bytes = vaultMetadataBytes(metadata);
    await _withClient((api) async {
      await _ensureFolders(api);
      final rootId = _rootFolderId!;
      final existing = await api.files.list(
        q:
            "name = '${AppConfig.driveVaultFileName}' and "
            "'$rootId' in parents and trashed = false",
        spaces: 'drive',
        orderBy: 'createdTime',
        pageSize: 10,
        $fields: 'files(id,name,createdTime)',
      );
      final media = drive.Media(
        Stream<List<int>>.value(bytes),
        bytes.length,
        contentType: 'application/json',
      );
      final file = (existing.files != null && existing.files!.isNotEmpty)
          ? existing.files!.first
          : null;
      if (file?.id != null) {
        await api.files.update(
          drive.File(),
          file!.id!,
          uploadMedia: media,
          $fields: 'id',
        );
      } else {
        await api.files.create(
          drive.File(name: AppConfig.driveVaultFileName, parents: [rootId]),
          uploadMedia: media,
          $fields: 'id',
        );
      }
    });
  }

  Future<DriveBackupFile> uploadSnapshot({
    required String fileName,
    required Uint8List bytes,
  }) async {
    final result = await uploadSnapshotStream(
      fileName: fileName,
      bytes: () => Stream<List<int>>.value(bytes),
    );
    return result.file;
  }

  Future<DriveBackupFile> uploadDelta({
    required String fileName,
    required Uint8List bytes,
  }) async {
    final result = await uploadDeltaStream(
      fileName: fileName,
      bytes: () => Stream<List<int>>.value(bytes),
    );
    return result.file;
  }

  Future<DriveUploadResult> uploadSnapshotStream({
    required String fileName,
    required Stream<List<int>> Function() bytes,
  }) {
    return _uploadSealedStream(
      fileName: fileName,
      bytes: bytes,
      snapshot: true,
    );
  }

  Future<DriveUploadResult> uploadDeltaStream({
    required String fileName,
    required Stream<List<int>> Function() bytes,
  }) {
    return _uploadSealedStream(
      fileName: fileName,
      bytes: bytes,
      snapshot: false,
    );
  }

  Future<DriveUploadResult> _uploadSealedStream({
    required String fileName,
    required Stream<List<int>> Function() bytes,
    required bool snapshot,
    bool noteSync = false,
  }) {
    return _withClient((api) async {
      final prepared = await _prepareSealedUploadStream(bytes());
      String? createdFileId;
      var createdNewFile = false;
      try {
        await _ensureFolders(api);
        final parentId = noteSync
            ? _notesFolderId!
            : snapshot
            ? _snapshotsFolderId!
            : _deltasFolderId!;
        final digest = StreamDigest();
        var total = 0;
        final transformed = prepared.stream.transform(
          StreamTransformer<List<int>, List<int>>.fromHandlers(
            handleData: (chunk, sink) {
              total += chunk.length;
              if (total > SnapshotFile.maxBackupBytes) {
                sink.addError(
                  _driveError(
                    'O backup excede o limite de tamanho permitido ({size} bytes).',
                    {'size': SnapshotFile.maxBackupBytes},
                  ),
                );
                return;
              }
              digest.add(chunk);
              sink.add(chunk);
            },
            handleError: (error, stackTrace, sink) {
              sink.addError(error, stackTrace);
            },
            handleDone: (sink) {
              digest.close();
              sink.close();
            },
          ),
        );
        final media = drive.Media(
          transformed,
          null,
          contentType: 'application/octet-stream',
        );
        // Idempotent by deterministic name: a retry after a lost response
        // updates the already-created file instead of duplicating it.
        final escapedName = _escapeDriveQuery(fileName);
        final existingList = await api.files.list(
          q:
              "name = '$escapedName' and "
              "'$parentId' in parents and trashed = false",
          spaces: 'drive',
          orderBy: 'createdTime',
          pageSize: 10,
          $fields: 'files(id,name)',
        );
        final existing =
            (existingList.files != null && existingList.files!.isNotEmpty)
            ? existingList.files!.first
            : null;
        final uploadOptions = drive.ResumableUploadOptions(
          chunkSize: SnapshotFile.streamChunkSize,
          numberOfAttempts: retryDelays.isEmpty ? 1 : retryDelays.length + 1,
          backoffFunction: (failedAttempts) {
            final index = failedAttempts - 1;
            if (index < 0 || index >= retryDelays.length) {
              return null;
            }
            return retryDelays[index];
          },
        );
        final drive.File created;
        if (existing?.id != null) {
          createdFileId = existing!.id;
          // Drive API v3 forbids writing `parents` in files.update (PATCH).
          created = await api.files.update(
            drive.File(name: fileName),
            existing.id!,
            uploadMedia: media,
            uploadOptions: uploadOptions,
            $fields: 'id,name,size,createdTime',
          );
        } else {
          created = await api.files.create(
            drive.File(name: fileName, parents: [parentId]),
            uploadMedia: media,
            uploadOptions: uploadOptions,
            $fields: 'id,name,size,createdTime',
          );
          createdFileId = created.id;
          createdNewFile = true;
        }
        final uploadedSize = int.tryParse(created.size ?? '') ?? total;
        if (uploadedSize != total) {
          if (createdNewFile) {
            await _deleteFileQuietly(api, createdFileId);
          }
          createdFileId = null;
          throw _driveError(
            snapshot
                ? 'O Google Drive recebeu {size} bytes, mas o backup tem {expected}. O arquivo foi removido.'
                : 'O Google Drive recebeu {size} bytes, mas o delta tem {expected}. O arquivo foi removido.',
            {'size': uploadedSize, 'expected': total},
          );
        }
        return DriveUploadResult(
          file: DriveBackupFile(
            id: created.id ?? '',
            name: created.name ?? fileName,
            size: uploadedSize,
            createdAt: created.createdTime,
          ),
          sha256: digest.sha256Hex,
        );
      } catch (_) {
        // Never leave a partial upload behind: unlisted garbage files must
        // not survive to displace valid backups during retention pruning.
        // A pre-existing file being updated is kept: its previous content
        // is still the last complete upload under this deterministic name.
        if (createdNewFile) {
          await _deleteFileQuietly(api, createdFileId);
        }
        await prepared.cancel();
        rethrow;
      }
    });
  }

  Future<void> _deleteFileQuietly(drive.DriveApi api, String? fileId) async {
    if (fileId == null || fileId.isEmpty) {
      return;
    }
    try {
      await api.files.delete(fileId);
    } catch (_) {
      // Best effort: the original error matters more than cleanup failures.
    }
  }

  Future<_PreparedUploadStream> _prepareSealedUploadStream(
    Stream<List<int>> input,
  ) async {
    final iterator = StreamIterator<List<int>>(input);
    final prefix = BytesBuilder(copy: false);
    var total = 0;
    int? requiredBytes;
    var canceled = false;
    Future<void> cancel() async {
      if (canceled) {
        return;
      }
      canceled = true;
      await iterator.cancel();
    }

    try {
      while (requiredBytes == null || total < requiredBytes) {
        if (!await iterator.moveNext()) {
          break;
        }
        final chunk = iterator.current;
        if (chunk.isEmpty) {
          continue;
        }
        prefix.add(chunk);
        total += chunk.length;
        if (requiredBytes == null && total >= 9) {
          final bytes = prefix.toBytes();
          _validateSealedPrefix(bytes);
          final headerLength = ByteData.sublistView(
            bytes,
            5,
            9,
          ).getUint32(0, Endian.big);
          if (headerLength <= 0 || headerLength > 64 * 1024) {
            throw _sealedUploadBlocked('Cabeçalho de backup inválido.');
          }
          requiredBytes = 9 + headerLength + 1;
        }
      }
      final headerPrefix = prefix.takeBytes();
      try {
        SnapshotFile.parse(headerPrefix);
      } on FormatException catch (error) {
        throw _sealedUploadBlocked(error.message);
      }
      return _PreparedUploadStream(
        stream: (() async* {
          try {
            if (headerPrefix.isNotEmpty) {
              yield headerPrefix;
            }
            while (await iterator.moveNext()) {
              final chunk = iterator.current;
              if (chunk.isNotEmpty) {
                yield chunk;
              }
            }
          } finally {
            await cancel();
          }
        })(),
        cancel: cancel,
      );
    } catch (_) {
      await cancel();
      rethrow;
    }
  }

  void _validateSealedPrefix(Uint8List bytes) {
    for (var index = 0; index < SnapshotFile.magic.length; index++) {
      if (bytes[index] != SnapshotFile.magic[index]) {
        throw _sealedUploadBlocked(
          AppStrings.tr('Este arquivo não é um backup do ForeverNote.'),
        );
      }
    }
    final version = bytes[4];
    if (version != SnapshotFile.legacyVersion &&
        version != SnapshotFile.currentVersion) {
      throw _sealedUploadBlocked(
        AppStrings.tr(
          'Versão de backup não suportada ({version}).',
          args: {'version': version},
        ),
      );
    }
  }

  DriveException _sealedUploadBlocked(String error) {
    return _driveError(
      'O upload foi bloqueado porque o conteúdo não é um backup criptografado válido: {error}',
      {'error': error},
    );
  }

  Future<void> uploadSyncManifest(Uint8List bytes) async {
    SyncManifestFile.parse(bytes);
    await _withClient((api) async {
      await _ensureFolders(api);
      final rootId = _rootFolderId!;
      final existing = await api.files.list(
        q:
            "name = '${AppConfig.driveSyncManifestFileName}' and "
            "'$rootId' in parents and trashed = false",
        spaces: 'drive',
        orderBy: 'createdTime',
        pageSize: 10,
        $fields: 'files(id,name,createdTime)',
      );
      final media = drive.Media(
        Stream<List<int>>.value(bytes),
        bytes.length,
        contentType: 'application/octet-stream',
      );
      final file = (existing.files != null && existing.files!.isNotEmpty)
          ? existing.files!.first
          : null;
      if (file?.id != null) {
        await api.files.update(
          drive.File(),
          file!.id!,
          uploadMedia: media,
          $fields: 'id',
        );
      } else {
        await api.files.create(
          drive.File(
            name: AppConfig.driveSyncManifestFileName,
            parents: [rootId],
          ),
          uploadMedia: media,
          $fields: 'id',
        );
      }
    });
  }

  /// Upper bound for the small remote metadata files buffered fully in
  /// memory (`vault.json`, sync manifest). A replaced/huge file on
  /// Drive is a local memory-DoS vector, so the cap is enforced while
  /// streaming, before the bytes accumulate. Snapshots and deltas use
  /// the streaming download path with its own decoded-size cap.
  static const int maxMetadataDownloadBytes = 1024 * 1024;

  /// Reads [stream] fully, failing as soon as more than [maxBytes]
  /// arrive instead of buffering an arbitrarily large remote file.
  @visibleForTesting
  static Future<Uint8List> readCapped(
    Stream<List<int>> stream,
    int maxBytes,
  ) async {
    final builder = BytesBuilder(copy: false);
    var total = 0;
    await for (final chunk in stream) {
      total += chunk.length;
      if (total > maxBytes) {
        throw _driveError(
          'Um arquivo remoto excede o limite de tamanho permitido.',
        );
      }
      builder.add(chunk);
    }
    return builder.takeBytes();
  }

  Future<VaultMetadata?> downloadVaultMetadata() async {
    return _withClient((api) async {
      final rootId = await _findRootFolder(api);
      if (rootId == null) {
        return null;
      }
      final list = await api.files.list(
        q:
            "name = '${AppConfig.driveVaultFileName}' and "
            "'$rootId' in parents and trashed = false",
        spaces: 'drive',
        orderBy: 'createdTime',
        pageSize: 10,
        $fields: 'files(id,name,createdTime)',
      );
      final file = (list.files != null && list.files!.isNotEmpty)
          ? list.files!.first
          : null;
      if (file?.id == null) {
        return null;
      }
      final media = await api.files.get(
        file!.id!,
        downloadOptions: drive.DownloadOptions.fullMedia,
      ) as drive.Media;
      final bytes = await readCapped(media.stream, maxMetadataDownloadBytes);
      final decoded = jsonDecode(utf8.decode(bytes));
      if (decoded is! Map) {
        throw _driveError('O vault.json remoto está corrompido.');
      }
      try {
        return VaultMetadata.fromJson(decoded.cast<String, dynamic>());
      } on Object catch (error) {
        throw _driveError('O vault.json remoto está corrompido: {error}', {
          'error': error,
        });
      }
    });
  }

  Future<Uint8List?> downloadSyncManifest() async {
    return _withClient((api) async {
      await _ensureFolders(api);
      final rootId = _rootFolderId!;
      final list = await api.files.list(
        q:
            "name = '${AppConfig.driveSyncManifestFileName}' and "
            "'$rootId' in parents and trashed = false",
        spaces: 'drive',
        orderBy: 'createdTime',
        pageSize: 10,
        $fields: 'files(id,name,createdTime)',
      );
      final file = (list.files != null && list.files!.isNotEmpty)
          ? list.files!.first
          : null;
      if (file?.id == null) {
        return null;
      }
      final media = await api.files.get(
        file!.id!,
        downloadOptions: drive.DownloadOptions.fullMedia,
      ) as drive.Media;
      return readCapped(media.stream, maxMetadataDownloadBytes);
    });
  }

  Future<List<drive.File>> _listAllFiles(
    drive.DriveApi api, {
    required String query,
    String? orderBy,
  }) async {
    final files = <drive.File>[];
    String? pageToken;
    do {
      final list = await api.files.list(
        q: query,
        spaces: 'drive',
        orderBy: orderBy,
        pageSize: 1000,
        pageToken: pageToken,
        $fields: 'nextPageToken, files(id,name,size,createdTime)',
      );
      final page = list.files;
      if (page != null) {
        files.addAll(page);
      }
      pageToken = list.nextPageToken;
    } while (pageToken != null && pageToken.isNotEmpty);
    return files;
  }

  Future<List<DriveBackupFile>> listDeltas() async {
    return _withClient((api) async {
      await _ensureFolders(api);
      final files = await _listAllFiles(
        api,
        query: "'$_deltasFolderId' in parents and trashed = false",
        orderBy: 'createdTime desc',
      );
      return files
          .where((file) => file.id != null)
          .map(
            (file) => DriveBackupFile(
              id: file.id!,
              name: file.name ?? 'delta.fnec',
              size: int.tryParse(file.size ?? '') ?? 0,
              createdAt: file.createdTime,
            ),
          )
          .toList();
    });
  }

  Future<Uint8List> downloadDelta(String fileId, {int? expectedSize}) {
    return downloadSnapshot(fileId, expectedSize: expectedSize);
  }

  Stream<List<int>> downloadDeltaStream(String fileId, {int? expectedSize}) {
    return downloadSnapshotStream(fileId, expectedSize: expectedSize);
  }

  Future<void> deleteDelta(String fileId) {
    return deleteSnapshot(fileId);
  }

  Future<List<DriveBackupFile>> listSnapshots() async {
    return _withClient((api) async {
      await _ensureFolders(api);
      final files = await _listAllFiles(
        api,
        query: "'$_snapshotsFolderId' in parents and trashed = false",
        orderBy: 'createdTime desc',
      );
      return files
          .where((file) => file.id != null)
          .map(
            (file) => DriveBackupFile(
              id: file.id!,
              name: file.name ?? 'backup.fnec',
              size: int.tryParse(file.size ?? '') ?? 0,
              createdAt: file.createdTime,
            ),
          )
          .toList();
    });
  }

  /// Streams a backup or delta from Drive with download-size validation as
  /// chunks arrive.
  Stream<List<int>> downloadSnapshotStream(String fileId, {int? expectedSize}) {
    return _downloadFileStream(
      fileId,
      expectedSize: expectedSize,
      maxBytes: SnapshotFile.defaultMaxDecodedBytes,
    );
  }

  Stream<List<int>> _downloadFileStream(
    String fileId, {
    int? expectedSize,
    required int maxBytes,
  }) async* {
    if (expectedSize != null && expectedSize > maxBytes) {
      throw _driveError(
        'O backup excede o limite de tamanho permitido ({size} bytes).',
        {'size': maxBytes},
      );
    }
    for (var attempt = 0; ; attempt++) {
      final rawClient = await _auth.client();
      final client = _TimeoutHttpClient(rawClient, requestTimeout);
      final api = drive.DriveApi(client);
      var retryDelay = Duration.zero;
      var yielded = false;
      try {
        final media = await api.files.get(
          fileId,
          downloadOptions: drive.DownloadOptions.fullMedia,
        ) as drive.Media;
        var total = 0;
        final iterator = StreamIterator<List<int>>(media.stream);
        try {
          while (await iterator.moveNext()) {
            final chunk = iterator.current;
            total += chunk.length;
            if (total > maxBytes ||
                (expectedSize != null && total > expectedSize)) {
              throw _driveError(
                'O backup excede o limite de tamanho permitido ({size} bytes).',
                {'size': maxBytes},
              );
            }
            yielded = true;
            yield chunk;
          }
        } finally {
          await iterator.cancel();
        }
        if (expectedSize != null && total != expectedSize) {
          throw _driveError(
            'O download ficou incompleto ({received} de {expected} bytes). Nada foi aplicado.',
            {'received': total, 'expected': expectedSize},
          );
        }
        return;
      } on drive.DetailedApiRequestError catch (error) {
        if (error.status == 404) {
          _clearFolderCache();
        }
        if (error.status == 401) {
          throw _sessionExpired();
        }
        if (!yielded &&
            _isRetryableStatus(error.status) &&
            attempt < retryDelays.length) {
          retryDelay = retryDelays[attempt];
        } else {
          throw _driveError(_describe(error));
        }
      } on AccessDeniedException {
        throw _sessionExpired();
      } on GoogleAuthException {
        rethrow;
      } on DriveException {
        rethrow;
      } on Exception catch (error) {
        if (!yielded &&
            _isRetryableNetworkError(error) &&
            attempt < retryDelays.length) {
          retryDelay = retryDelays[attempt];
        } else {
          throw _driveError('Falha ao falar com o Google Drive: {error}', {
            'error': error,
          });
        }
      } finally {
        client.close();
      }
      await Future<void>.delayed(retryDelay);
    }
  }

  Future<Uint8List> downloadSnapshot(String fileId, {int? expectedSize}) async {
    if (expectedSize != null &&
        expectedSize > SnapshotFile.defaultMaxDecodedBytes) {
      throw _driveError(
        'O backup excede o limite de tamanho permitido ({size} bytes).',
        {'size': SnapshotFile.defaultMaxDecodedBytes},
      );
    }
    final builder = BytesBuilder(copy: false);
    await for (final chunk in downloadSnapshotStream(
      fileId,
      expectedSize: expectedSize,
    )) {
      builder.add(chunk);
    }
    return builder.takeBytes();
  }

  Future<void> deleteSnapshot(String fileId) async {
    await _withClient((api) async {
      await api.files.delete(fileId);
    });
  }

  /// Permanently deletes the ForeverNote folder and everything inside it.
  ///
  /// This removes full snapshots, sync deltas, and the public vault metadata.
  /// A missing folder is treated as already deleted.
  Future<void> deleteAllData() async {
    await _withClient((api) async {
      final folderName = _escapeDriveQuery(AppConfig.driveFolderName);
      final folders = await _listAllFiles(
        api,
        query:
            "name = '$folderName' and "
            "mimeType = 'application/vnd.google-apps.folder' and "
            'trashed = false',
      );
      final ids = <String>{
        ?_rootFolderId,
        for (final folder in folders) ?folder.id,
      };
      for (final rootId in ids) {
        try {
          await api.files.delete(rootId);
        } on drive.DetailedApiRequestError catch (error) {
          if (error.status != 404) {
            rethrow;
          }
        }
      }
      _clearFolderCache();
    });
  }

  /// Confirms that delete-all really removed the ForeverNote folder instead of
  /// recreating an empty one.
  Future<void> verifyAllDataDeleted() async {
    await _withClient((api) async {
      final rootId = await _findRootFolder(api);
      if (rootId != null) {
        throw _driveError(
          'A pasta do ForeverNote ainda existe no Google Drive após a exclusão.',
        );
      }
    });
  }

  /// Used only for diagnostics on the backup screen.
  Future<http.Client> rawClient() => _auth.client();
}

class _PreparedUploadStream {
  const _PreparedUploadStream({required this.stream, required this.cancel});

  final Stream<List<int>> stream;
  final Future<void> Function() cancel;
}

/// Bounds each HTTP request send so a half-open socket can never wedge a
/// Drive sync/backup operation indefinitely.
class _TimeoutHttpClient extends http.BaseClient {
  _TimeoutHttpClient(this._inner, this._timeout);

  final http.Client _inner;
  final Duration _timeout;

  @override
  Future<http.StreamedResponse> send(http.BaseRequest request) {
    return _inner.send(request).timeout(_timeout);
  }

  @override
  void close() {
    _inner.close();
  }
}
