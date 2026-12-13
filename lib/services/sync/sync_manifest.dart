import 'dart:convert';
import 'dart:typed_data';

import '../../security/vault_crypto.dart';

/// Authenticated metadata about the latest remote sync state.
///
/// The sequence is monotonic and is used to detect a remote rollback (for
/// example, an older backup restored over the current Drive folder).
class SyncManifest {
  const SyncManifest({
    required this.vaultId,
    required this.sequence,
    required this.updatedAt,
    required this.deviceId,
    required this.snapshotCount,
    required this.deltaCount,
    this.latestSnapshotAt,
  });

  final String vaultId;
  final int sequence;
  final DateTime updatedAt;
  final String deviceId;
  final int snapshotCount;
  final int deltaCount;
  final DateTime? latestSnapshotAt;

  Map<String, dynamic> toJson() => {
    'vaultId': vaultId,
    'sequence': sequence,
    'updatedAt': updatedAt.toUtc().toIso8601String(),
    'deviceId': deviceId,
    'snapshotCount': snapshotCount,
    'deltaCount': deltaCount,
    'latestSnapshotAt': latestSnapshotAt?.toUtc().toIso8601String(),
  };

  factory SyncManifest.fromJson(Map<String, dynamic> json) {
    final sequence = json['sequence'];
    final vaultId = json['vaultId'];
    if (sequence is! int || sequence <= 0 || vaultId is! String) {
      throw const FormatException('Invalid sync manifest.');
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
