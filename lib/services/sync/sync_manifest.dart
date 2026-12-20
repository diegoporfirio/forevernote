import 'dart:convert';
import 'dart:typed_data';

import '../../security/vault_crypto.dart';
import '../backup/snapshot_document.dart';

/// Authenticated description of one snapshot or delta accepted by the
/// manifest. Storing the ID and SHA-256 of every artifact prevents a provider
/// from swapping a valid old ciphertext while keeping the current manifest.
class SyncManifestArtifact {
  const SyncManifestArtifact({
    required this.id,
    required this.name,
    required this.kind,
    required this.sha256,
    required this.sequence,
    this.coversDeltaIds = const [],
  });

  final String id;
  final String name;
  final SnapshotDocumentKind kind;
  final String sha256;
  final int sequence;

  /// For snapshots: Drive IDs of deltas the capturing device had applied
  /// before the snapshot. A delta may be pruned only when a listed snapshot
  /// covers it. Empty for deltas and for snapshots written before this
  /// field existed (treated as covering nothing).
  final List<String> coversDeltaIds;

  Map<String, dynamic> toJson() => {
    'id': id,
    'name': name,
    'kind': kind.name,
    'sha256': sha256,
    'sequence': sequence,
    if (coversDeltaIds.isNotEmpty) 'coversDeltaIds': coversDeltaIds,
  };

  factory SyncManifestArtifact.fromJson(Map<String, dynamic> json) {
    final id = json['id'];
    final name = json['name'];
    final kind = json['kind'];
    final sha256 = json['sha256'];
    final sequence = json['sequence'];
    if (id is! String ||
        id.isEmpty ||
        name is! String ||
        sha256 is! String ||
        !RegExp(r'^[0-9a-f]{64}$').hasMatch(sha256) ||
        sequence is! int ||
        sequence < 0) {
      throw const FormatException('Invalid sync manifest artifact.');
    }
    final parsedKind = switch (kind) {
      'snapshot' => SnapshotDocumentKind.snapshot,
      'delta' => SnapshotDocumentKind.delta,
      _ => throw const FormatException('Invalid sync manifest artifact kind.'),
    };
    final rawCovers = json['coversDeltaIds'];
    final covers = <String>[
      if (rawCovers is List)
        for (final entry in rawCovers)
          if (entry is String) entry,
    ];
    if (rawCovers != null && rawCovers is! List) {
      throw const FormatException('Invalid sync manifest artifact.');
    }
    return SyncManifestArtifact(
      id: id,
      name: name,
      kind: parsedKind,
      sha256: sha256,
      sequence: sequence,
      coversDeltaIds: covers,
    );
  }

  SyncManifestArtifact copyWith({
    String? name,
    int? sequence,
    List<String>? coversDeltaIds,
  }) {
    return SyncManifestArtifact(
      id: id,
      name: name ?? this.name,
      kind: kind,
      sha256: sha256,
      sequence: sequence ?? this.sequence,
      coversDeltaIds: coversDeltaIds ?? this.coversDeltaIds,
    );
  }
}

/// Authenticated metadata about the latest remote sync state.
///
/// The sequence is monotonic and is used to detect a remote rollback (for
/// example, an older backup restored over the current Drive folder). Format
/// version 2 also binds every accepted snapshot/delta by ID, kind and SHA-256.
class SyncManifest {
  const SyncManifest({
    required this.vaultId,
    required this.sequence,
    required this.updatedAt,
    required this.deviceId,
    required this.snapshotCount,
    required this.deltaCount,
    this.latestSnapshotAt,
    this.formatVersion = currentFormatVersion,
    this.artifacts = const [],
  });

  static const int currentFormatVersion = 2;

  final String vaultId;
  final int sequence;
  final DateTime updatedAt;
  final String deviceId;
  final int snapshotCount;
  final int deltaCount;
  final DateTime? latestSnapshotAt;
  final int formatVersion;
  final List<SyncManifestArtifact> artifacts;

  bool get enforcesArtifacts => formatVersion >= 2;

  SyncManifestArtifact? artifactFor(String id, SnapshotDocumentKind kind) {
    for (final artifact in artifacts) {
      if (artifact.id == id && artifact.kind == kind) {
        return artifact;
      }
    }
    return null;
  }

  Map<String, dynamic> toJson() => {
    'formatVersion': formatVersion,
    'vaultId': vaultId,
    'sequence': sequence,
    'updatedAt': updatedAt.toUtc().toIso8601String(),
    'deviceId': deviceId,
    'snapshotCount': snapshotCount,
    'deltaCount': deltaCount,
    'latestSnapshotAt': latestSnapshotAt?.toUtc().toIso8601String(),
    'artifacts': artifacts.map((artifact) => artifact.toJson()).toList(),
  };

  factory SyncManifest.fromJson(Map<String, dynamic> json) {
    final sequence = json['sequence'];
    final vaultId = json['vaultId'];
    if (sequence is! int || sequence <= 0 || vaultId is! String) {
      throw const FormatException('Invalid sync manifest.');
    }
    final formatVersion = json['formatVersion'] as int? ?? 1;
    if (formatVersion < 1 || formatVersion > currentFormatVersion) {
      throw const FormatException('Unsupported sync manifest format.');
    }
    final rawArtifacts = json['artifacts'];
    final artifacts = <SyncManifestArtifact>[];
    if (rawArtifacts is List) {
      for (final row in rawArtifacts) {
        if (row is! Map) {
          throw const FormatException('Invalid sync manifest artifact.');
        }
        artifacts.add(
          SyncManifestArtifact.fromJson(row.cast<String, dynamic>()),
        );
      }
    } else if (rawArtifacts != null) {
      throw const FormatException('Invalid sync manifest artifacts.');
    }
    return SyncManifest(
      vaultId: vaultId,
      sequence: sequence,
      updatedAt:
          DateTime.tryParse(json['updatedAt'] as String? ?? '') ??
          DateTime.now(),
      deviceId: json['deviceId'] as String? ?? '',
      snapshotCount: json['snapshotCount'] as int? ?? 0,
      deltaCount: json['deltaCount'] as int? ?? 0,
      latestSnapshotAt: DateTime.tryParse(
        json['latestSnapshotAt'] as String? ?? '',
      ),
      formatVersion: formatVersion,
      artifacts: artifacts,
    );
  }
}

/// Sealed `.fnmn` file containing a [SyncManifest].
class SyncManifestFile {
  const SyncManifestFile({required this.sealedPayload});

  static const List<int> magic = [0x46, 0x4E, 0x4D, 0x4E]; // FNMN
  static const int currentVersion = 1;
  static const int _maxBytes = 256 * 1024;
  static final List<int> _aad = utf8.encode('forevernote:sync-manifest:v1');

  final Uint8List sealedPayload;

  static Future<Uint8List> seal({
    required SyncManifest manifest,
    required Uint8List masterKey,
  }) async {
    final clear = Uint8List.fromList(
      utf8.encode(jsonEncode(manifest.toJson())),
    );
    final sealed = await VaultCrypto.seal(
      keyBytes: masterKey,
      clearBytes: clear,
      aad: _aad,
    );
    final builder = BytesBuilder(copy: false)
      ..add(magic)
      ..addByte(currentVersion)
      ..add(sealed);
    return builder.toBytes();
  }

  static SyncManifestFile parse(Uint8List bytes) {
    if (bytes.length < magic.length + 1 + 12 + 16) {
      throw const FormatException('Invalid sync manifest file.');
    }
    for (var index = 0; index < magic.length; index++) {
      if (bytes[index] != magic[index]) {
        throw const FormatException('Invalid sync manifest file.');
      }
    }
    if (bytes[4] != currentVersion) {
      throw const FormatException('Unsupported sync manifest version.');
    }
    return SyncManifestFile(
      sealedPayload: Uint8List.sublistView(bytes, magic.length + 1),
    );
  }

  Future<SyncManifest> open(Uint8List masterKey) async {
    if (sealedPayload.length > _maxBytes) {
      throw const FormatException('Sync manifest is too large.');
    }
    final clear = await VaultCrypto.open(
      keyBytes: masterKey,
      sealedBytes: sealedPayload,
      aad: _aad,
    );
    final decoded = jsonDecode(utf8.decode(clear));
    if (decoded is! Map) {
      throw const FormatException('Invalid sync manifest.');
    }
    return SyncManifest.fromJson(decoded.cast<String, dynamic>());
  }
}
