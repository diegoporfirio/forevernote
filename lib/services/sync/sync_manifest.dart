import 'dart:convert';
import 'dart:typed_data';

import '../../l10n/app_strings.dart';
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
      throw FormatException(
        AppStrings.tr('Artefato do manifesto de sincronização inválido.'),
      );
    }
    final parsedKind = switch (kind) {
      'snapshot' => SnapshotDocumentKind.snapshot,
      'delta' => SnapshotDocumentKind.delta,
      _ => throw FormatException(
        AppStrings.tr(
          'Tipo de artefato do manifesto de sincronização inválido.',
        ),
      ),
    };
    final rawCovers = json['coversDeltaIds'];
    final covers = <String>[
      if (rawCovers is List)
        for (final entry in rawCovers)
          if (entry is String) entry,
    ];
    if (rawCovers != null && rawCovers is! List) {
      throw FormatException(
        AppStrings.tr('Artefato do manifesto de sincronização inválido.'),
      );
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
    this.vaultMetadataSha256,
    this.vaultMetadataVersion,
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

  /// SHA-256 (hex) of the canonical `vault.json` bytes this manifest was
  /// published with, and the metadata counter (`VaultMetadata.metadataVersion`)
  /// at that moment. Together they let other devices refuse a rolled-back
  /// `vault.json`, which would otherwise silently re-enable revoked
  /// credentials (old password / old recovery key). Null on manifests
  /// written before this binding existed; enforcement then falls back to
  /// the metadata-version comparison alone.
  final String? vaultMetadataSha256;
  final int? vaultMetadataVersion;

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
    if (vaultMetadataSha256 != null) 'vaultMetadataSha256': vaultMetadataSha256,
    if (vaultMetadataVersion != null)
      'vaultMetadataVersion': vaultMetadataVersion,
  };

  factory SyncManifest.fromJson(Map<String, dynamic> json) {
    final sequence = json['sequence'];
    final vaultId = json['vaultId'];
    if (sequence is! int ||
        sequence <= 0 ||
        vaultId is! String ||
        vaultId.isEmpty) {
      throw FormatException(
        AppStrings.tr('Manifesto de sincronização inválido.'),
      );
    }
    final rawFormat = json['formatVersion'];
    if (rawFormat != null && rawFormat is! int) {
      throw FormatException(
        AppStrings.tr('Formato do manifesto de sincronização não suportado.'),
      );
    }
    final formatVersion = rawFormat as int? ?? 1;
    if (formatVersion < 1 || formatVersion > currentFormatVersion) {
      throw FormatException(
        AppStrings.tr('Formato do manifesto de sincronização não suportado.'),
      );
    }
    final rawArtifacts = json['artifacts'];
    final artifacts = <SyncManifestArtifact>[];
    if (rawArtifacts is List) {
      for (final row in rawArtifacts) {
        if (row is! Map) {
          throw FormatException(
            AppStrings.tr('Artefato do manifesto de sincronização inválido.'),
          );
        }
        artifacts.add(
          SyncManifestArtifact.fromJson(row.cast<String, dynamic>()),
        );
      }
    } else if (rawArtifacts != null) {
      throw FormatException(
        AppStrings.tr('Artefatos do manifesto de sincronização inválidos.'),
      );
    }
    final vaultMetadataSha256 = json['vaultMetadataSha256'];
    if (vaultMetadataSha256 != null &&
        (vaultMetadataSha256 is! String ||
            !RegExp(r'^[0-9a-f]{64}$').hasMatch(vaultMetadataSha256))) {
      throw FormatException(
        AppStrings.tr('Manifesto de sincronização inválido.'),
      );
    }
    final vaultMetadataVersion = json['vaultMetadataVersion'];
    if (vaultMetadataVersion != null &&
        (vaultMetadataVersion is! int || vaultMetadataVersion < 1)) {
      throw FormatException(
        AppStrings.tr('Manifesto de sincronização inválido.'),
      );
    }
    final rawUpdatedAt = json['updatedAt'];
    final rawDeviceId = json['deviceId'];
    final rawSnapshotCount = json['snapshotCount'];
    final rawDeltaCount = json['deltaCount'];
    final rawLatestSnapshotAt = json['latestSnapshotAt'];
    if ((rawUpdatedAt != null && rawUpdatedAt is! String) ||
        (rawDeviceId != null && rawDeviceId is! String) ||
        (rawSnapshotCount != null && rawSnapshotCount is! int) ||
        (rawDeltaCount != null && rawDeltaCount is! int) ||
        (rawLatestSnapshotAt != null && rawLatestSnapshotAt is! String)) {
      throw FormatException(
        AppStrings.tr('Manifesto de sincronização inválido.'),
      );
    }
    return SyncManifest(
      vaultId: vaultId,
      sequence: sequence,
      vaultMetadataSha256: vaultMetadataSha256 as String?,
      vaultMetadataVersion: vaultMetadataVersion as int?,
      updatedAt:
          DateTime.tryParse(rawUpdatedAt as String? ?? '') ?? DateTime.now(),
      deviceId: rawDeviceId as String? ?? '',
      snapshotCount: rawSnapshotCount as int? ?? 0,
      deltaCount: rawDeltaCount as int? ?? 0,
      latestSnapshotAt: DateTime.tryParse(rawLatestSnapshotAt as String? ?? ''),
      formatVersion: formatVersion,
      artifacts: artifacts,
    );
  }
}

/// Sealed `.fnmn` file containing a [SyncManifest].
///
/// Version 2 writes the vaultId in a plaintext header (2-byte big-endian
/// length + UTF-8 bytes) and binds it into the AAD, so a sealed manifest
/// cannot be replayed against a different vault even if two vaults somehow
/// shared a master key. Version 1 files (fixed AAD, no header) remain
/// readable for manifests written by older app versions.
class SyncManifestFile {
  const SyncManifestFile({
    required this.sealedPayload,
    this.formatVersion = legacyVersion,
    this.vaultId,
  });

  static const List<int> magic = [0x46, 0x4E, 0x4D, 0x4E]; // FNMN
  static const int legacyVersion = 1;
  static const int currentVersion = 2;
  static const int maxSealedPayloadBytes = 256 * 1024;

  /// Message used when a sealed manifest would exceed the readable limit.
  static String get tooLargeMessage =>
      AppStrings.tr('Manifesto de sincronização muito grande.');
  static final List<int> _aadV1 = utf8.encode('forevernote:sync-manifest:v1');

  final Uint8List sealedPayload;
  final int formatVersion;

  /// Vault this manifest belongs to, from the plaintext v2 header. Null
  /// for legacy v1 files, whose vaultId only exists inside the payload.
  final String? vaultId;

  static List<int> _aad(String vaultId) =>
      utf8.encode('forevernote:sync-manifest:v2:$vaultId');

  static FormatException _invalidFile() => FormatException(
    AppStrings.tr('Arquivo de manifesto de sincronização inválido.'),
  );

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
      aad: _aad(manifest.vaultId),
    );
    if (sealed.length > maxSealedPayloadBytes) {
      throw FormatException(tooLargeMessage);
    }
    final vaultIdBytes = utf8.encode(manifest.vaultId);
    if (vaultIdBytes.isEmpty || vaultIdBytes.length > 0xFFFF) {
      throw FormatException(
        AppStrings.tr('Manifesto de sincronização inválido.'),
      );
    }
    final lengthBytes = ByteData(2)
      ..setUint16(0, vaultIdBytes.length, Endian.big);
    final builder = BytesBuilder(copy: false)
      ..add(magic)
      ..addByte(currentVersion)
      ..add(lengthBytes.buffer.asUint8List())
      ..add(vaultIdBytes)
      ..add(sealed);
    return builder.toBytes();
  }

  static SyncManifestFile parse(Uint8List bytes) {
    if (bytes.length < magic.length + 1 + 12 + 16) {
      throw _invalidFile();
    }
    for (var index = 0; index < magic.length; index++) {
      if (bytes[index] != magic[index]) {
        throw _invalidFile();
      }
    }
    final version = bytes[4];
    if (version == legacyVersion) {
      return SyncManifestFile(
        sealedPayload: Uint8List.sublistView(bytes, magic.length + 1),
      );
    }
    if (version != currentVersion) {
      throw FormatException(
        AppStrings.tr('Versão do manifesto de sincronização não suportada.'),
      );
    }
    if (bytes.length < magic.length + 1 + 2) {
      throw _invalidFile();
    }
    final vaultIdLength = ByteData.sublistView(
      bytes,
      5,
      7,
    ).getUint16(0, Endian.big);
    final vaultIdStart = magic.length + 1 + 2;
    final payloadStart = vaultIdStart + vaultIdLength;
    if (vaultIdLength == 0 || payloadStart >= bytes.length) {
      throw _invalidFile();
    }
    final vaultId = utf8.decode(
      Uint8List.sublistView(bytes, vaultIdStart, payloadStart),
    );
    return SyncManifestFile(
      sealedPayload: Uint8List.sublistView(bytes, payloadStart),
      formatVersion: currentVersion,
      vaultId: vaultId,
    );
  }

  Future<SyncManifest> open(Uint8List masterKey) async {
    if (sealedPayload.length > maxSealedPayloadBytes) {
      throw FormatException(tooLargeMessage);
    }
    final headerVaultId = vaultId;
    final aad = formatVersion >= currentVersion && headerVaultId != null
        ? _aad(headerVaultId)
        : _aadV1;
    final clear = await VaultCrypto.open(
      keyBytes: masterKey,
      sealedBytes: sealedPayload,
      aad: aad,
    );
    final decoded = jsonDecode(utf8.decode(clear));
    if (decoded is! Map) {
      throw FormatException(
        AppStrings.tr('Manifesto de sincronização inválido.'),
      );
    }
    final manifest = SyncManifest.fromJson(decoded.cast<String, dynamic>());
    // The plaintext header is only a hint for the AAD; the authenticated
    // payload must agree with it.
    if (headerVaultId != null && manifest.vaultId != headerVaultId) {
      throw FormatException(
        AppStrings.tr('Manifesto de sincronização inválido.'),
      );
    }
    return manifest;
  }
}
