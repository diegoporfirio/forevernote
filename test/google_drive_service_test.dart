import 'dart:convert';
import 'dart:typed_data';

import 'package:crypto/crypto.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:forevernote/security/vault_crypto.dart';
import 'package:forevernote/services/backup/google_auth.dart';
import 'package:forevernote/services/backup/google_drive_service.dart';
import 'package:forevernote/services/backup/snapshot_document.dart';
import 'package:forevernote/services/backup/snapshot_file.dart';
import 'package:forevernote/services/sync/sync_manifest.dart';
import 'package:googleapis_auth/googleapis_auth.dart'
    show AccessDeniedException;
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';

class _FakeFile {
  _FakeFile({
    required this.id,
    required this.name,
    required this.mimeType,
    required this.parents,
    required this.bytes,
    required this.createdAt,
  });

  final String id;
  String name;
  final String mimeType;
  final List<String> parents;
  Uint8List bytes;
  final DateTime createdAt;
}

class _ResumableSession {
  _ResumableSession({required this.metadata, this.existingFileId});

  final Map<String, dynamic> metadata;
  final String? existingFileId;
  final BytesBuilder bytes = BytesBuilder(copy: false);
}

class _FakeAuth implements GoogleAuthService {
  _FakeAuth(this._client);

  final http.Client _client;
  bool signedOut = false;
  final List<bool> interactiveCalls = [];

  @override
  String? get accountEmail => 'teste@forevernote.local';

  @override
  bool get isConfigured => true;

  @override
  bool get requiresWebButton => false;

  @override
  Future<http.Client> client({bool interactive = false}) async {
    interactiveCalls.add(interactive);
    return _client;
  }

  @override
  Future<bool> hasSavedSession() async => true;

  @override
  Future<void> restoreSession() async {}

  @override
  Future<void> signOut() async {
    signedOut = true;
  }
}

class _FakeDriveServer {
  _FakeDriveServer({this.blockRootParentQueries = false});

  /// Emulates the `drive.file` limitation where the app cannot query the
  /// Drive root with `'root' in parents`.
  final bool blockRootParentQueries;

  /// When set, list responses are split into pages with this maximum size.
  int? maxPageSize;
  final List<_FakeFile> files = [];
  int _nextId = 1;
  int createCalls = 0;
  int requests = 0;
  int transientFailures = 0;
  int transientStatus = 503;
  int networkFailures = 0;
  final Map<String, _ResumableSession> _resumableSessions = {};
  int _nextSessionId = 1;
  int resumablePutCalls = 0;

  http.Client get client => MockClient(_handle);

  Future<http.Response> _handle(http.Request request) async {
    requests++;
    if (networkFailures > 0) {
      networkFailures--;
      throw http.ClientException('connection refused', request.url);
    }
    if (transientFailures > 0) {
      transientFailures--;
      return http.Response(
        '{"error":{"code":$transientStatus,"message":"transient"}}',
        transientStatus,
        headers: {'content-type': 'application/json'},
      );
    }
    final url = request.url;
    final query = Uri.decodeComponent(url.queryParameters['q'] ?? '');
    final method = request.method;

    if ((method == 'POST' &&
            (url.path.startsWith('/resumable/upload/drive/v3/files') ||
                url.path.startsWith('/upload/drive/v3/files/'))) ||
        (method == 'PATCH' &&
            url.path.startsWith('/resumable/upload/drive/v3/files/'))) {
      final metadata = _metadata(request);
      if (method == 'PATCH' && metadata.containsKey('parents')) {
        return http.Response(
          '{"error":{"code":403,"message":"The parents field is not directly writable in update requests."}}',
          403,
          headers: {'content-type': 'application/json'},
        );
      }
      final sessionId = 'session-${_nextSessionId++}';
      final lastSegment = url.pathSegments.last;
      final existing = lastSegment == 'files'
          ? null
          : files.where((file) => file.id == lastSegment).firstOrNull;
      _resumableSessions[sessionId] = _ResumableSession(
        metadata: metadata,
        existingFileId: existing?.id,
      );
      return http.Response(
        '',
        200,
        headers: {
          'location': '${request.url.origin}/resumable-upload/$sessionId',
        },
      );
    }
    if (method == 'PUT' && url.path.startsWith('/resumable-upload/')) {
      resumablePutCalls++;
      final sessionId = url.pathSegments.last;
      final session = _resumableSessions[sessionId];
      if (session == null) {
        return _notFound();
      }
      final range = request.headers['content-range'] ?? '';
      final match = RegExp(r'bytes (\d+)-(\d+)/(\*|\d+)').firstMatch(range);
      if (match == null) {
        return http.Response('invalid content-range', 400);
      }
      final start = int.parse(match.group(1)!);
      final end = int.parse(match.group(2)!);
      final totalText = match.group(3)!;
      if (start != session.bytes.length) {
        return http.Response('offset mismatch', 400);
      }
      session.bytes.add(request.bodyBytes);
      if (totalText != '*') {
        final total = int.parse(totalText);
        if (end + 1 != total) {
          return http.Response('invalid final range', 400);
        }
        final bytes = session.bytes.takeBytes();
        _resumableSessions.remove(sessionId);
        final existingId = session.existingFileId;
        if (existingId != null) {
          final existing = files
              .where((file) => file.id == existingId)
              .firstOrNull;
          if (existing == null) {
            return _notFound();
          }
          existing.bytes = bytes;
          if (session.metadata['name'] is String) {
            existing.name = session.metadata['name'] as String;
          }
          return _json(_fileJson(existing));
        }
        final file = _create(session.metadata, bytes);
        return _json(_fileJson(file));
      }
      return http.Response(
        '',
        308,
        headers: {'range': 'bytes=0-${session.bytes.length - 1}'},
      );
    }

    if (method == 'GET' && url.path == '/drive/v3/files') {
      final matched = _list(query);
      final limit = maxPageSize;
      if (limit == null) {
        return _json({'files': matched.map(_fileJson).toList()});
      }
      final start = int.tryParse(url.queryParameters['pageToken'] ?? '') ?? 0;
      final pageSize =
          int.tryParse(url.queryParameters['pageSize'] ?? '') ?? 100;
      final take = pageSize < limit ? pageSize : limit;
      final page = matched.skip(start).take(take).toList();
      final next = start + page.length < matched.length
          ? '${start + page.length}'
          : null;
      final payload = <String, dynamic>{'files': page.map(_fileJson).toList()};
      if (next != null) {
        payload['nextPageToken'] = next;
      }
      return _json(payload);
    }
    if (method == 'POST' && url.path == '/drive/v3/files') {
      final metadata = _metadata(request);
      final file = _create(metadata, _media(request));
      return _json(_fileJson(file));
    }
    if (method == 'POST' && url.path == '/upload/drive/v3/files') {
      final metadata = _metadata(request);
      final file = _create(metadata, _media(request));
      return _json(_fileJson(file));
    }
    if ((method == 'PATCH' || method == 'PUT') &&
        (url.path.startsWith('/drive/v3/files/') ||
            url.path.startsWith('/upload/drive/v3/files/'))) {
      final id = url.pathSegments.last;
      final existing = files.where((file) => file.id == id).firstOrNull;
      if (existing == null) {
        return _notFound();
      }
      final metadata = _metadata(request);
      final media = _media(request);
      if (metadata['name'] is String) {
        existing.name = metadata['name'] as String;
      }
      if (media != null) {
        existing.bytes = media;
      }
      return _json(_fileJson(existing));
    }
    if (method == 'GET' && url.path.startsWith('/drive/v3/files/')) {
      final id = url.pathSegments.last;
      final file = files.where((item) => item.id == id).firstOrNull;
      if (file == null) {
        return _notFound();
      }
      if (url.queryParameters['alt'] == 'media') {
        return http.Response.bytes(
          file.bytes,
          200,
          headers: {'content-type': 'application/octet-stream'},
        );
      }
      return _json(_fileJson(file));
    }
    if (method == 'DELETE' && url.path.startsWith('/drive/v3/files/')) {
      final id = url.pathSegments.last;
      final toDelete = <String>{id};
      var changed = true;
      while (changed) {
        changed = false;
        for (final file in files) {
          if (toDelete.contains(file.id)) {
            continue;
          }
          if (file.parents.any(toDelete.contains)) {
            toDelete.add(file.id);
            changed = true;
          }
        }
      }
      files.removeWhere((file) => toDelete.contains(file.id));
      return http.Response('', 204);
    }
    return http.Response('{"error":"rota não simulada"}', 404);
  }

  List<_FakeFile> _list(String query) {
    final name = RegExp(r"name = '([^']+)'").firstMatch(query)?.group(1);
    final parent = RegExp(r"'([^']+)' in parents").firstMatch(query)?.group(1);
    final mimeType = RegExp(r"mimeType = '([^']+)'")
        .firstMatch(query)
        ?.group(1);
    if (blockRootParentQueries && parent == 'root') {
      return [];
    }
    return files
        .where(
          (file) =>
              (name == null || file.name == name) &&
              (parent == null || file.parents.contains(parent)) &&
              (mimeType == null || file.mimeType == mimeType),
        )
        .toList();
  }

  _FakeFile _create(Map<String, dynamic> metadata, Uint8List? bytes) {
    createCalls++;
    final parents = (metadata['parents'] as List<dynamic>? ?? const [])
        .cast<String>()
        .toList();
    final file = _FakeFile(
      id: 'file-${_nextId++}',
      name: metadata['name'] as String? ?? 'arquivo',
      mimeType: metadata['mimeType'] as String? ?? 'application/octet-stream',
      parents: parents.isEmpty ? const ['root'] : parents,
      bytes: bytes ?? Uint8List(0),
      createdAt: DateTime.now(),
    );
    files.add(file);
    return file;
  }

  Map<String, dynamic> _metadata(http.Request request) {
    final body = request.body.replaceAll('\r\n', '\n');
    if ((request.headers['content-type'] ?? '').startsWith(
      'application/json',
    )) {
      return jsonDecode(body) as Map<String, dynamic>;
    }
    final marker = 'Content-Type: application/json; charset=utf-8';
    final start = body.indexOf(marker);
    if (start < 0) {
      return {};
    }
    final jsonStart = body.indexOf('{', start);
    if (jsonStart < 0) {
      return {};
    }
    var depth = 0;
    for (var index = jsonStart; index < body.length; index++) {
      final char = body[index];
      if (char == '{') {
        depth++;
      } else if (char == '}') {
        depth--;
        if (depth == 0) {
          return jsonDecode(body.substring(jsonStart, index + 1))
              as Map<String, dynamic>;
        }
      }
    }
    return {};
  }

  Uint8List? _media(http.Request request) {
    final body = request.body.replaceAll('\r\n', '\n');
    final marker = 'Content-Transfer-Encoding: base64';
    final start = body.indexOf(marker);
    if (start < 0) {
      return null;
    }
    final dataStart = body.indexOf('\n\n', start);
    if (dataStart < 0) {
      return null;
    }
    final end = body.indexOf('\n--', dataStart);
    final encoded = body
        .substring(dataStart + 2, end < 0 ? body.length : end)
        .replaceAll(RegExp(r'\s'), '');
    return base64Decode(encoded);
  }

  Map<String, dynamic> _fileJson(_FakeFile file) {
    return {
      'id': file.id,
      'name': file.name,
      'mimeType': file.mimeType,
      'parents': file.parents,
      'size': '${file.bytes.length}',
      'createdTime': file.createdAt.toUtc().toIso8601String(),
    };
  }

  http.Response _json(Map<String, dynamic> body) {
    return http.Response(
      jsonEncode(body),
      200,
      headers: {'content-type': 'application/json'},
    );
  }

  http.Response _notFound() {
    return http.Response(
      '{"error":{"code":404,"message":"not found"}}',
      404,
      headers: {'content-type': 'application/json'},
    );
  }
}

void main() {
  group('readCapped', () {
    test('returns the bytes when the stream is within the cap', () async {
      final bytes = await GoogleDriveService.readCapped(
        Stream.fromIterable([
          Uint8List.fromList([1, 2, 3]),
          Uint8List.fromList([4, 5]),
        ]),
        5,
      );
      expect(bytes, [1, 2, 3, 4, 5]);
    });

    test('fails as soon as the stream exceeds the cap', () async {
      await expectLater(
        GoogleDriveService.readCapped(
          Stream.fromIterable([Uint8List(600 * 1024), Uint8List(600 * 1024)]),
          GoogleDriveService.maxMetadataDownloadBytes,
        ),
        throwsA(isA<DriveException>()),
      );
    });
  });

  test(
    'creates folders, uploads, lists, downloads, and deletes backups',
    () async {
      final server = _FakeDriveServer();
      final auth = _FakeAuth(server.client);
      final service = GoogleDriveService(auth);
      final sealed = await _sealedBackup();

      expect(await service.listSnapshots(), isEmpty);
      expect(
        server.files.where((file) => file.name == 'ForeverNote'),
        hasLength(1),
      );
      expect(
        server.files.where((file) => file.name == 'snapshots'),
        hasLength(1),
      );

      final uploaded = await service.uploadSnapshot(
        fileName: 'backup.fnec',
        bytes: sealed,
      );
      expect(uploaded.name, 'backup.fnec');
      final listed = await service.listSnapshots();
      expect(listed.single.name, 'backup.fnec');
      expect(listed.single.size, sealed.length);

      final downloaded = await service.downloadSnapshot(
        uploaded.id,
        expectedSize: sealed.length,
      );
      expect(downloaded, sealed);

      await service.deleteSnapshot(uploaded.id);
      expect(await service.listSnapshots(), isEmpty);

      final delta = await service.uploadDelta(
        fileName: 'device_1.fnec',
        bytes: sealed,
      );
      final deltas = await service.listDeltas();
      expect(deltas.single.name, 'device_1.fnec');
      expect(await service.downloadDelta(delta.id), sealed);
      await service.deleteDelta(delta.id);
      expect(await service.listDeltas(), isEmpty);
    },
  );

  test('retries transient Drive failures with backoff', () async {
    final server = _FakeDriveServer()..transientFailures = 2;
    final service = GoogleDriveService(
      _FakeAuth(server.client),
      retryDelays: const [Duration.zero, Duration.zero],
    );

    expect(await service.listSnapshots(), isEmpty);
    expect(server.transientFailures, 0);
    expect(server.requests, greaterThanOrEqualTo(3));
  });

  test('retries transient network exceptions with backoff', () async {
    final server = _FakeDriveServer()..networkFailures = 2;
    final service = GoogleDriveService(
      _FakeAuth(server.client),
      retryDelays: const [Duration.zero, Duration.zero],
    );

    expect(await service.listSnapshots(), isEmpty);
    expect(server.networkFailures, 0);
    expect(server.requests, greaterThanOrEqualTo(3));
  });

  test('does not retry permanent Drive errors', () async {
    final server = _FakeDriveServer()
      ..transientFailures = 5
      ..transientStatus = 403;
    final service = GoogleDriveService(
      _FakeAuth(server.client),
      retryDelays: const [Duration.zero, Duration.zero],
    );

    await expectLater(service.listSnapshots(), throwsA(isA<DriveException>()));
    expect(server.transientFailures, 4);
  });

  test('maps a 401 Drive response to an expired Google session', () async {
    final auth = _FakeAuth(
      MockClient((request) async {
        return http.Response(
          '{"error":{"code":401,"message":"invalid_token"}}',
          401,
          headers: {'content-type': 'application/json'},
        );
      }),
    );
    final service = GoogleDriveService(
      auth,
      retryDelays: const [Duration.zero, Duration.zero],
    );

    await expectLater(
      service.listSnapshots(),
      throwsA(
        isA<GoogleAuthException>().having(
          (error) => error.message,
          'message',
          anyOf(contains('expirou'), contains('expired')),
        ),
      ),
    );
  });

  test('maps an AccessDeniedException to an expired Google session', () async {
    final auth = _FakeAuth(
      MockClient((request) async {
        throw AccessDeniedException(
          'Access was denied (www-authenticate header was: '
          'Bearer realm="https://accounts.google.com/", '
          'error="invalid_token").',
        );
      }),
    );
    final service = GoogleDriveService(
      auth,
      retryDelays: const [Duration.zero, Duration.zero],
    );

    await expectLater(
      service.listSnapshots(),
      throwsA(isA<GoogleAuthException>()),
    );
  });

  test('paginates through all snapshots and deltas', () async {
    final server = _FakeDriveServer()..maxPageSize = 2;
    final service = GoogleDriveService(_FakeAuth(server.client));
    final sealed = await _sealedBackup();

    for (var index = 0; index < 5; index++) {
      await service.uploadSnapshot(
        fileName: 'backup-$index.fnec',
        bytes: sealed,
      );
    }
    for (var index = 0; index < 5; index++) {
      await service.uploadDelta(fileName: 'delta-$index.fnec', bytes: sealed);
    }

    final snapshots = await service.listSnapshots();
    expect(snapshots.map((file) => file.name).toSet(), {
      for (var index = 0; index < 5; index++) 'backup-$index.fnec',
    });
    final deltas = await service.listDeltas();
    expect(deltas.map((file) => file.name).toSet(), {
      for (var index = 0; index < 5; index++) 'delta-$index.fnec',
    });
  });

  test('rejects uploading plaintext content', () async {
    final server = _FakeDriveServer();
    final service = GoogleDriveService(_FakeAuth(server.client));

    await expectLater(
      service.uploadSnapshot(
        fileName: 'backup.fnec',
        bytes: Uint8List.fromList(utf8.encode('{"notes": []}')),
      ),
      throwsA(isA<DriveException>()),
    );
    expect(server.files.where((file) => file.name == 'backup.fnec'), isEmpty);
  });

  test('deletes the ForeverNote folder and all cloud content', () async {
    final server = _FakeDriveServer();
    final service = GoogleDriveService(_FakeAuth(server.client));
    final sealed = await _sealedBackup();
    final creation = await VaultCrypto(
      memoryKib: 16 * 1024,
      iterations: 2,
      parallelism: 1,
    ).createVault(password: 'senha-delete');

    await service.uploadVaultMetadata(creation.metadata);
    await service.uploadSnapshot(fileName: 'backup.fnec', bytes: sealed);
    await service.uploadDelta(fileName: 'device_1.fnec', bytes: sealed);
    expect(await service.listSnapshots(), isNotEmpty);
    expect(await service.listDeltas(), isNotEmpty);

    await service.deleteAllData();

    expect(
      server.files.where(
        (file) => file.name.endsWith('.fnec') || file.name == 'vault.json',
      ),
      isEmpty,
    );
    expect(server.files.where((file) => file.name == 'ForeverNote'), isEmpty);
    expect(await service.listSnapshots(), isEmpty);
    expect(await service.listDeltas(), isEmpty);
  });

  test('uploads and updates vault.json without duplicating it', () async {
    final server = _FakeDriveServer();
    final service = GoogleDriveService(_FakeAuth(server.client));
    final creation = await VaultCrypto(
      memoryKib: 16 * 1024,
      iterations: 2,
      parallelism: 1,
    ).createVault(password: 'senha-drive');

    await service.listSnapshots();
    await service.uploadVaultMetadata(creation.metadata);
    final vaultFiles = server.files
        .where((file) => file.name == 'vault.json')
        .toList();
    expect(vaultFiles, hasLength(1));
    final decoded = jsonDecode(utf8.decode(vaultFiles.single.bytes));
    expect(decoded['vaultId'], creation.metadata.vaultId);

    await service.uploadVaultMetadata(creation.metadata);
    expect(
      server.files.where((file) => file.name == 'vault.json'),
      hasLength(1),
    );
  });

  test('disconnects the account', () async {
    final server = _FakeDriveServer();
    final auth = _FakeAuth(server.client);
    final service = GoogleDriveService(auth);
    await service.disconnect();
    expect(auth.signedOut, isTrue);
  });

  test('prompts for authorization only on explicit connect', () async {
    final server = _FakeDriveServer();
    final auth = _FakeAuth(server.client);
    final service = GoogleDriveService(auth);

    await service.connect();
    expect(auth.interactiveCalls, [true]);

    await service.listSnapshots();
    expect(auth.interactiveCalls, [true, false]);
  });

  test('creates the ForeverNote folder at My Drive root and keeps every file inside it', () async {
    final server = _FakeDriveServer();
    final service = GoogleDriveService(_FakeAuth(server.client));
    final sealed = await _sealedBackup();
    final creation = await VaultCrypto(
      memoryKib: 16 * 1024,
      iterations: 2,
      parallelism: 1,
    ).createVault(password: 'senha-pastas');

    await service.listSnapshots();

    final root = server.files.singleWhere((file) => file.name == 'ForeverNote');
    expect(root.mimeType, 'application/vnd.google-apps.folder');
    expect(root.parents, ['root']);
    final snapshotsFolder = server.files.singleWhere(
      (file) => file.name == 'snapshots',
    );
    expect(snapshotsFolder.parents, [root.id]);
    final deltasFolder = server.files.singleWhere(
      (file) => file.name == 'deltas',
    );
    expect(deltasFolder.parents, [root.id]);

    await service.uploadVaultMetadata(creation.metadata);
    final manifest = await SyncManifestFile.seal(
      manifest: SyncManifest(
        vaultId: creation.metadata.vaultId,
        sequence: 1,
        updatedAt: DateTime.now(),
        deviceId: 'device-test',
        snapshotCount: 1,
        deltaCount: 1,
      ),
      masterKey: creation.masterKey,
    );
    await service.uploadSyncManifest(manifest);
    await service.uploadSnapshot(fileName: 'backup.fnec', bytes: sealed);
    await service.uploadDelta(fileName: 'device_1.fnec', bytes: sealed);

    expect(
      server.files.singleWhere((file) => file.name == 'vault.json').parents,
      [root.id],
    );
    expect(
      server.files
          .singleWhere((file) => file.name == 'sync-manifest.fnmn')
          .parents,
      [root.id],
    );
    expect(
      server.files.singleWhere((file) => file.name == 'backup.fnec').parents,
      [snapshotsFolder.id],
    );
    expect(
      server.files.singleWhere((file) => file.name == 'device_1.fnec').parents,
      [deltasFolder.id],
    );
    final fileIdsInsideRoot = {
      root.id,
      snapshotsFolder.id,
      deltasFolder.id,
      ...server.files
          .where((file) => file.parents.contains(root.id))
          .map((file) => file.id),
      ...server.files
          .where((file) => file.parents.contains(snapshotsFolder.id))
          .map((file) => file.id),
      ...server.files
          .where((file) => file.parents.contains(deltasFolder.id))
          .map((file) => file.id),
    };
    expect(server.files.map((file) => file.id).toSet(), fileIdsInsideRoot);
  });

  test(
    'reuses the ForeverNote folder without querying the Drive root',
    () async {
      final server = _FakeDriveServer(blockRootParentQueries: true);
      final sealed = await _sealedBackup();
      final first = GoogleDriveService(_FakeAuth(server.client));

      await first.listSnapshots();
      await first.uploadSnapshot(fileName: 'backup.fnec', bytes: sealed);
      final root = server.files.singleWhere(
        (file) => file.name == 'ForeverNote',
      );
      expect(root.parents, ['root']);

      // A new service instance simulates the next app launch.
      final second = GoogleDriveService(_FakeAuth(server.client));
      final backups = await second.listSnapshots();

      expect(
        server.files.where((file) => file.name == 'ForeverNote'),
        hasLength(1),
      );
      expect(
        server.files.where((file) => file.name == 'snapshots').single.parents,
        [root.id],
      );
      expect(backups.single.name, 'backup.fnec');
    },
  );

  test('duplicate root folders converge on the oldest', () async {
    final server = _FakeDriveServer();
    final service = GoogleDriveService(_FakeAuth(server.client));
    final now = DateTime.now();
    // Insertion order mirrors Drive's createdTime ordering: oldest first.
    server.files.addAll([
      _FakeFile(
        id: 'root-old',
        name: 'ForeverNote',
        mimeType: 'application/vnd.google-apps.folder',
        parents: const ['root'],
        bytes: Uint8List(0),
        createdAt: now.subtract(const Duration(days: 2)),
      ),
      _FakeFile(
        id: 'root-new',
        name: 'ForeverNote',
        mimeType: 'application/vnd.google-apps.folder',
        parents: const ['root'],
        bytes: Uint8List(0),
        createdAt: now,
      ),
    ]);

    await service.listSnapshots();

    expect(service.hasDuplicateFolders, isTrue);
    expect(
      server.files.where((file) => file.name == 'ForeverNote'),
      hasLength(2),
    );
    expect(
      server.files.singleWhere((file) => file.name == 'snapshots').parents,
      ['root-old'],
    );
    expect(server.files.singleWhere((file) => file.name == 'deltas').parents, [
      'root-old',
    ]);
  });

  test(
    'uploading the same file name twice updates instead of duplicating',
    () async {
      final server = _FakeDriveServer();
      final service = GoogleDriveService(_FakeAuth(server.client));
      final first = await _sealedBackup();
      final second = await _sealedBackup();

      final result1 = await service.uploadSnapshotStream(
        fileName: 'backup.fnec',
        bytes: () => Stream<List<int>>.value(first),
      );
      final result2 = await service.uploadSnapshotStream(
        fileName: 'backup.fnec',
        bytes: () => Stream<List<int>>.value(second),
      );

      expect(result2.file.id, result1.file.id);
      expect(
        server.files.where((file) => file.name == 'backup.fnec'),
        hasLength(1),
      );
      expect(
        server.files.singleWhere((file) => file.name == 'backup.fnec').bytes,
        second,
      );
      expect(result2.sha256, sha256.convert(second).toString());
    },
  );

  test(
    'streams snapshot and delta uploads with resumable chunks and digest',
    () async {
      final server = _FakeDriveServer();
      final service = GoogleDriveService(
        _FakeAuth(server.client),
        retryDelays: const [Duration.zero, Duration.zero],
      );
      final sealed = await _sealedBackup();
      final expectedDigest = sha256.convert(sealed).toString();

      final uploaded = await service.uploadSnapshotStream(
        fileName: 'stream.fnec',
        bytes: () => Stream.fromIterable([
          for (var offset = 0; offset < sealed.length; offset += 17)
            Uint8List.sublistView(
              sealed,
              offset,
              offset + 17 < sealed.length ? offset + 17 : sealed.length,
            ),
        ]),
      );
      expect(uploaded.file.name, 'stream.fnec');
      expect(uploaded.file.size, sealed.length);
      expect(uploaded.sha256, expectedDigest);
      expect(server.resumablePutCalls, 1);

      final downloaded = BytesBuilder(copy: false);
      await for (final chunk in service.downloadSnapshotStream(
        uploaded.file.id,
        expectedSize: sealed.length,
      )) {
        downloaded.add(chunk);
      }
      expect(downloaded.takeBytes(), sealed);

      final delta = await service.uploadDeltaStream(
        fileName: 'stream-delta.fnec',
        bytes: () => Stream<List<int>>.value(sealed),
      );
      expect(delta.sha256, expectedDigest);
      expect(await service.downloadDelta(delta.file.id), sealed);
    },
  );

  test(
    'retries streaming uploads and preserves the final stream digest',
    () async {
      final server = _FakeDriveServer();
      final service = GoogleDriveService(
        _FakeAuth(server.client),
        retryDelays: const [Duration.zero, Duration.zero],
      );
      await service.listSnapshots();
      server.transientFailures = 1;
      final calls = <int>[];
      final sealed = await _sealedBackup();
      final uploaded = await service.uploadSnapshotStream(
        fileName: 'retry.fnec',
        bytes: () {
          calls.add(1);
          return Stream<List<int>>.value(sealed);
        },
      );
      expect(calls, hasLength(2));
      expect(uploaded.sha256, sha256.convert(sealed).toString());
    },
  );

  test('streams multi-chunk resumable uploads larger than one chunk', () async {
    final server = _FakeDriveServer();
    final service = GoogleDriveService(
      _FakeAuth(server.client),
      retryDelays: const [Duration.zero, Duration.zero],
    );
    final sealed = await _sealedBackup(
      attachmentBytes: _incompressibleBytes(300 * 1024),
    );
    final uploaded = await service.uploadSnapshotStream(
      fileName: 'large.fnec',
      bytes: () => Stream<List<int>>.value(sealed),
    );
    expect(uploaded.file.size, sealed.length);
    expect(uploaded.sha256, sha256.convert(sealed).toString());
    expect(server.resumablePutCalls, greaterThanOrEqualTo(2));
    expect(
      await service.downloadSnapshot(
        uploaded.file.id,
        expectedSize: sealed.length,
      ),
      sealed,
    );
  });

  test('rejects plaintext streaming uploads before touching Drive', () async {
    final server = _FakeDriveServer();
    final service = GoogleDriveService(_FakeAuth(server.client));
    await expectLater(
      service.uploadSnapshotStream(
        fileName: 'plain.fnec',
        bytes: () => Stream<List<int>>.value(
          Uint8List.fromList(utf8.encode('{"notes": []}')),
        ),
      ),
      throwsA(isA<DriveException>()),
    );
    expect(server.files.where((file) => file.name == 'plain.fnec'), isEmpty);
  });

  test(
    'deleting all data does not create folders when they are absent',
    () async {
      final server = _FakeDriveServer();
      final service = GoogleDriveService(_FakeAuth(server.client));

      await service.deleteAllData();

      expect(server.createCalls, 0);
      expect(server.files, isEmpty);
    },
  );

  test('uploads and finds per-note sync files in the notes folder', () async {
    final server = _FakeDriveServer();
    final service = GoogleDriveService(_FakeAuth(server.client));
    final sealed = await _sealedBackup();

    final uploaded = await service.uploadNoteSyncFile(
      syncId: 'note-sync-1',
      bytes: sealed,
    );
    expect(uploaded.file.name, 'note_note-sync-1.fns');
    final root = server.files.singleWhere((file) => file.name == 'ForeverNote');
    final notesFolder = server.files.singleWhere(
      (file) => file.name == 'notes',
    );
    expect(notesFolder.parents, [root.id]);
    expect(
      server.files
          .singleWhere((file) => file.name == 'note_note-sync-1.fns')
          .parents,
      [notesFolder.id],
    );
    final found = await service.findNoteSyncFile('note-sync-1');
    expect(found?.id, uploaded.file.id);
    expect(
      await service.downloadSnapshot(
        uploaded.file.id,
        expectedSize: sealed.length,
      ),
      sealed,
    );

    // Uploading again updates the same file instead of duplicating it.
    final again = await service.uploadNoteSyncFile(
      syncId: 'note-sync-1',
      bytes: sealed,
    );
    expect(again.file.id, uploaded.file.id);
    expect(
      server.files.where((file) => file.name == 'note_note-sync-1.fns'),
      hasLength(1),
    );
  });
}

Uint8List _incompressibleBytes(int length) {
  final bytes = Uint8List(length);
  var state = 0x12345678;
  for (var index = 0; index < length; index++) {
    state = (state * 1664525 + 1013904223) & 0xFFFFFFFF;
    bytes[index] = (state >> 16) & 0xFF;
  }
  return bytes;
}

Future<Uint8List> _sealedBackup({Uint8List? attachmentBytes}) async {
  final creation = await VaultCrypto(
    memoryKib: 16 * 1024,
    iterations: 2,
    parallelism: 1,
  ).createVault(password: 'senha-drive');
  return SnapshotFile.seal(
    document: SnapshotDocument(
      schemaVersion: SnapshotDocument.currentSchemaVersion,
      createdAt: DateTime.now(),
      deviceId: 'test-device',
      appVersion: 'test',
      notebooks: const [],
      notes: const [],
      tags: const [],
      noteTags: const [],
      attachments: [
        if (attachmentBytes != null)
          {
            'id': 'att-large',
            'noteId': 1,
            'name': 'large.bin',
            'mimeType': 'application/octet-stream',
            'size': attachmentBytes.length,
            'sha256': 'hash',
            'bytes': attachmentBytes,
            'createdAt': '2026-12-19T00:00:00.000Z',
          },
      ],
      settings: const [],
      syncIds: const [],
      tombstones: const [],
    ),
    metadata: creation.metadata,
    masterKey: creation.masterKey,
  );
}
