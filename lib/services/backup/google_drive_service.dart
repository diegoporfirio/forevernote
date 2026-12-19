import 'dart:async';
import 'dart:convert';
import 'dart:typed_data';

import 'package:googleapis/drive/v3.dart' as drive;
import 'package:http/http.dart' as http;

import '../../core/app_config.dart';
import '../../l10n/app_strings.dart';
import '../../security/vault_models.dart';
import 'google_auth.dart';
import 'snapshot_file.dart';
import '../sync/sync_manifest.dart';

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

class GoogleDriveService {
  GoogleDriveService(
    this._auth, {
    this.retryDelays = const [
      Duration(milliseconds: 300),
      Duration(milliseconds: 900),
    ],
  });

  final GoogleAuthService _auth;
  final List<Duration> retryDelays;
  String? _rootFolderId;
  String? _snapshotsFolderId;
  String? _deltasFolderId;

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
  }

  Future<T> _withClient<T>(
    Future<T> Function(drive.DriveApi api) action,
  ) async {
    for (var attempt = 0; ; attempt++) {
      final client = await _auth.client();
      var retryDelay = Duration.zero;
      try {
        final api = drive.DriveApi(client);
        return await action(api);
      } on drive.DetailedApiRequestError catch (error) {
        if (_isRetryableStatus(error.status) && attempt < retryDelays.length) {
          retryDelay = retryDelays[attempt];
        } else {
          throw _driveError(_describe(error));
        }
      } on GoogleAuthException {
        rethrow;
      } on Exception catch (error) {
        throw _driveError('Falha ao falar com o Google Drive: {error}', {
          'error': error,
        });
      } finally {
        client.close();
      }
      await Future<void>.delayed(retryDelay);
    }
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
      $fields: 'files(id,name)',
    );
    if (rootList.files == null || rootList.files!.isEmpty) {
      return null;
    }
    return rootList.files!.first.id;
  }

  Future<void> _ensureFolders(drive.DriveApi api) async {
    if (_rootFolderId != null &&
        _snapshotsFolderId != null &&
        _deltasFolderId != null) {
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

    final snapshotsQuery =
        "name = '${AppConfig.driveSnapshotsFolderName}' and "
        "'$rootId' in parents and "
        "mimeType = 'application/vnd.google-apps.folder' and trashed = false";
    final snapshotsList = await api.files.list(
      q: snapshotsQuery,
      spaces: 'drive',
      pageSize: 10,
      $fields: 'files(id,name)',
    );
    var snapshotsId =
        (snapshotsList.files != null && snapshotsList.files!.isNotEmpty)
        ? snapshotsList.files!.first.id
        : null;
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

    final deltasQuery =
        "name = '${AppConfig.driveDeltasFolderName}' and "
        "'$rootId' in parents and "
        "mimeType = 'application/vnd.google-apps.folder' and trashed = false";
    final deltasList = await api.files.list(
      q: deltasQuery,
      spaces: 'drive',
      pageSize: 10,
      $fields: 'files(id,name)',
    );
    var deltasId = (deltasList.files != null && deltasList.files!.isNotEmpty)
        ? deltasList.files!.first.id
        : null;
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
  }

  Future<void> uploadVaultMetadata(VaultMetadata metadata) async {
    final bytes = Uint8List.fromList(
      utf8.encode(jsonEncode(metadata.toJson())),
    );
    await _withClient((api) async {
      await _ensureFolders(api);
      final rootId = _rootFolderId!;
      final existing = await api.files.list(
        q:
            "name = '${AppConfig.driveVaultFileName}' and "
            "'$rootId' in parents and trashed = false",
        spaces: 'drive',
        pageSize: 10,
        $fields: 'files(id,name)',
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
    _assertSealed(bytes);
    return _withClient((api) async {
      await _ensureFolders(api);
      final media = drive.Media(
        Stream<List<int>>.value(bytes),
        bytes.length,
        contentType: 'application/octet-stream',
      );
      final created = await api.files.create(
        drive.File(name: fileName, parents: [_snapshotsFolderId!]),
        uploadMedia: media,
        $fields: 'id,name,size,createdTime',
      );
      final uploadedSize = int.tryParse(created.size ?? '') ?? bytes.length;
      if (uploadedSize != bytes.length) {
        throw _driveError(
          'O Google Drive recebeu {size} bytes, mas o backup tem {expected}. O arquivo foi mantido para diagnóstico.',
          {'size': uploadedSize, 'expected': bytes.length},
        );
      }
      return DriveBackupFile(
        id: created.id ?? '',
        name: created.name ?? fileName,
        size: uploadedSize,
        createdAt: created.createdTime,
      );
    });
  }

  Future<DriveBackupFile> uploadDelta({
    required String fileName,
    required Uint8List bytes,
  }) async {
    _assertSealed(bytes);
    return _withClient((api) async {
      await _ensureFolders(api);
      final media = drive.Media(
        Stream<List<int>>.value(bytes),
        bytes.length,
        contentType: 'application/octet-stream',
      );
      final created = await api.files.create(
        drive.File(name: fileName, parents: [_deltasFolderId!]),
        uploadMedia: media,
        $fields: 'id,name,size,createdTime',
      );
      final uploadedSize = int.tryParse(created.size ?? '') ?? bytes.length;
      if (uploadedSize != bytes.length) {
        throw _driveError(
          'O Google Drive recebeu {size} bytes, mas o delta tem {expected}. O arquivo foi mantido para diagnóstico.',
          {'size': uploadedSize, 'expected': bytes.length},
        );
      }
      return DriveBackupFile(
        id: created.id ?? '',
        name: created.name ?? fileName,
        size: uploadedSize,
        createdAt: created.createdTime,
      );
    });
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
        pageSize: 10,
        $fields: 'files(id,name)',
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
        pageSize: 10,
        $fields: 'files(id,name)',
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
      final builder = BytesBuilder(copy: false);
      await for (final chunk in media.stream) {
        builder.add(chunk);
      }
      final decoded = jsonDecode(utf8.decode(builder.toBytes()));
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
        pageSize: 10,
        $fields: 'files(id,name)',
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
      final builder = BytesBuilder(copy: false);
      await for (final chunk in media.stream) {
        builder.add(chunk);
      }
      return builder.toBytes();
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

  Future<Uint8List> downloadSnapshot(String fileId, {int? expectedSize}) async {
    if (expectedSize != null &&
        expectedSize > SnapshotFile.defaultMaxDecodedBytes) {
      throw _driveError(
        'O backup excede o limite de tamanho permitido ({size} bytes).',
        {'size': SnapshotFile.defaultMaxDecodedBytes},
      );
    }
    return _withClient((api) async {
      final media = await api.files.get(
        fileId,
        downloadOptions: drive.DownloadOptions.fullMedia,
      ) as drive.Media;
      final builder = BytesBuilder(copy: false);
      var total = 0;
      await for (final chunk in media.stream) {
        total += chunk.length;
        if (total > SnapshotFile.defaultMaxDecodedBytes ||
            (expectedSize != null && total > expectedSize)) {
          throw _driveError(
            'O backup excede o limite de tamanho permitido ({size} bytes).',
            {'size': SnapshotFile.defaultMaxDecodedBytes},
          );
        }
        builder.add(chunk);
      }
      final bytes = builder.toBytes();
      if (expectedSize != null && bytes.length != expectedSize) {
        throw _driveError(
          'O download ficou incompleto ({received} de {expected} bytes). Nada foi aplicado.',
          {'received': bytes.length, 'expected': expectedSize},
        );
      }
      return bytes;
    });
  }

  Future<void> deleteSnapshot(String fileId) async {
    await _withClient((api) async {
      await api.files.delete(fileId);
    });
  }

  /// Rejects any upload that is not an already sealed `.fnec` file.
  ///
  /// This guarantees that no plaintext JSON reaches Google Drive by
  /// mistake, even in a future call.
  void _assertSealed(Uint8List bytes) {
    try {
      SnapshotFile.parse(bytes);
    } on FormatException catch (error) {
      throw _driveError(
        'O upload foi bloqueado porque o conteúdo não é um backup criptografado válido: {error}',
        {'error': error.message},
      );
    }
  }

  /// Permanently deletes the ForeverNote folder and everything inside it.
  ///
  /// This removes full snapshots, sync deltas, and the public vault metadata.
  /// A missing folder is treated as already deleted.
  Future<void> deleteAllData() async {
    await _withClient((api) async {
      final rootId = _rootFolderId ?? await _findRootFolder(api);
      if (rootId != null) {
        try {
          await api.files.delete(rootId);
        } on drive.DetailedApiRequestError catch (error) {
          if (error.status != 404) {
            rethrow;
          }
        }
      }
      _rootFolderId = null;
      _snapshotsFolderId = null;
      _deltasFolderId = null;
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
