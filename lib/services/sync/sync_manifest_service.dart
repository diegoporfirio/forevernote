import 'dart:convert';
import 'dart:typed_data';

import '../../core/non_fatal_errors.dart';
import '../../data/app_database.dart';
import '../../security/vault_controller.dart';
import '../../security/vault_models.dart';
import '../backup/google_drive_service.dart';
import '../backup/snapshot_document.dart';
import '../backup/snapshot_file.dart';
import '../backup/stream_digest.dart';
import '../maintenance/vault_operation_coordinator.dart';
import 'sync_integrity_policy.dart';
import 'sync_manifest.dart';

/// Claims an unlisted remote artifact as this device's own upload.
/// Implemented by the backup controller (needs its prepare pipeline).
typedef ClaimUnlistedArtifact = Future<SyncManifestArtifact?> Function({
  required VaultSession session,
  required String deviceId,
  required DriveBackupFile file,
  required SnapshotDocumentKind kind,
  required VaultOperationToken token,
  required String? lastOwnSnapshotId,
  required DateTime? lastCloudSnapshotAt,
  required AppliedDeltaIndex appliedDeltas,
});

/// Owns the authenticated sync-manifest packet: downloading and opening
/// it, guarding `vault.json` overwrites against credential rollback,
/// publishing new manifests after syncs, and republishing one after a
/// restore. Extracted from the backup controller, which keeps the
/// download/merge/restore orchestration and injects the one artifact
/// operation it owns (claiming unlisted artifacts).
class SyncManifestService {
  SyncManifestService(
    this._db,
    this._drive, {
    required this.claimUnlistedArtifact,
  });

  final AppDatabase _db;
  final GoogleDriveService _drive;
  final ClaimUnlistedArtifact claimUnlistedArtifact;

  static const String _pendingArtifactsKey = 'pendingManifestArtifacts';

  static String artifactKey(SnapshotDocumentKind kind, String id) =>
      '${kind.name}:$id';

  Stream<List<int>> downloadArtifactStream(
    DriveBackupFile file,
    SnapshotDocumentKind kind,
  ) {
    return kind == SnapshotDocumentKind.snapshot
        ? _drive.downloadSnapshotStream(file.id, expectedSize: file.size)
        : _drive.downloadDeltaStream(file.id, expectedSize: file.size);
  }

  Future<RemoteArtifactDownload> openRemoteArtifact({
    required DriveBackupFile file,
    required SnapshotDocumentKind kind,
    required SyncManifest? manifest,
    required VaultOperationToken token,
  }) async {
    token.throwIfCancelled();
    final verifiesManifest = manifest != null && manifest.enforcesArtifacts;
    final entry = verifiesManifest ? manifest.artifactFor(file.id, kind) : null;
    if (verifiesManifest && entry == null) {
      throw const SyncIntegrityException(
        'Um arquivo remoto não está listado no manifesto de sincronização. Nada foi aplicado.',
      );
    }
    final digest = StreamDigest();
    final input = downloadArtifactStream(
      file,
      kind,
    ).transform(digest.transformer());
    final opened = await SnapshotFile.openStream(input);
    return RemoteArtifactDownload(
      opened: opened,
      digest: digest,
      verifiesManifest: verifiesManifest,
      entry: entry,
    );
  }

  /// Hashes a remote artifact *and* proves it belongs to this vault
  /// before it is blessed into a freshly written manifest: the sealed
  /// header must name this vault and the payload must authenticate
  /// under the vault key while streaming. Hashing alone would bless a
  /// planted foreign-vault or tampered file into the authenticated
  /// manifest. Returns null for files that must not be blessed.
  Future<String?> _verifiedArtifactDigest({
    required DriveBackupFile file,
    required SnapshotDocumentKind kind,
    required VaultOperationToken token,
    required VaultSession session,
  }) async {
    final digest = StreamDigest();
    final input = downloadArtifactStream(
      file,
      kind,
    ).transform(digest.transformer());
    final SnapshotFileStream opened;
    try {
      opened = await SnapshotFile.openStream(input);
    } catch (_) {
      // Not a readable sealed file at all: never bless it.
      return null;
    }
    if (opened.file.metadata.vaultId != session.metadata.vaultId) {
      await opened.cancel();
      return null;
    }
    try {
      if (opened.file.formatVersion == SnapshotFile.legacyVersion) {
        // decryptStream is v2-only; the legacy path authenticates the
        // single sealed box while reading it.
        await opened.decrypt(session.masterKey, expectedKind: kind);
      } else {
        await for (final _ in opened.decryptStream(
          session.masterKey,
          expectedKind: kind,
        )) {
          token.throwIfCancelled();
        }
      }
    } on VaultOperationCancelled {
      await opened.cancel();
      rethrow;
    } catch (_) {
      await opened.cancel();
      return null;
    }
    token.throwIfCancelled();
    return digest.sha256Hex;
  }

  Future<void> _clearPendingArtifacts() async {
    await _db.setSetting(_pendingArtifactsKey, '[]');
  }

  Future<({Uint8List bytes, SyncManifest manifest})?> downloadManifest(
    VaultSession session,
  ) async {
    final bytes = await _drive.downloadSyncManifest();
    if (bytes == null) {
      return null;
    }
    final file = SyncManifestFile.parse(bytes);
    final manifest = await file.open(session.masterKey);
    if (manifest.vaultId != session.metadata.vaultId) {
      throw const DriveException(
        'O manifesto de sincronização pertence a outro cofre.',
      );
    }
    return (bytes: bytes, manifest: manifest);
  }

  Future<SyncManifest?> readManifest(VaultSession session) async {
    final downloaded = await downloadManifest(session);
    return downloaded?.manifest;
  }

  /// Refuses to overwrite Drive pointers when the remote vault.json belongs
  /// to a different vault (two vaults sharing one Google account). The
  /// manifest carries the same check; this guards the unguarded
  /// vault.json upload path.
  ///
  /// Credential-revocation guard: the sealed manifest records the SHA-256
  /// and counter version of the vault metadata it was published with.
  /// Restoring an older `vault.json` copy (e.g. from before a password
  /// change) would silently re-enable the revoked credentials on every
  /// device, so a remote metadata that is older than this session's, or
  /// older than / different from the manifest's record, refuses the sync
  /// instead of being overwritten or accepted. A fresh device that only
  /// has a consistently rolled-back vault.json+manifest pair cannot
  /// detect this before the first unlock; the first sync after unlock
  /// still refuses to overwrite anything newer recorded remotely.
  Future<void> assertRemoteVaultMatches(VaultSession session) async {
    final remote = await _drive.downloadVaultMetadata();
    if (remote == null) {
      return;
    }
    if (remote.vaultId != session.metadata.vaultId) {
      throw const DriveException(
        'O Google Drive contém backups de outro cofre. Nada foi enviado.',
      );
    }
    if (remote.metadataVersion > session.metadata.metadataVersion) {
      throw const DriveException(
        'Os metadados do cofre no Google Drive são mais recentes que os deste aparelho. Feche e abra o app para recarregar os metadados atuais antes de sincronizar.',
      );
    }
    SyncManifest? manifest;
    try {
      manifest = await readManifest(session);
    } catch (error) {
      if (error is! FormatException && error is! VaultUnlockException) {
        rethrow;
      }
      // Fail closed: corrupting the manifest must not be an easier way
      // around the credential-rollback check below than rolling the
      // manifest back itself. The only tolerated case is a
      // *structurally* corrupt file (not even a manifest) while the
      // remote metadata is exactly this session's metadata — no
      // credential change is involved, and a backup may rewrite the
      // file. A well-formed manifest that fails to open belongs to
      // another vault/key or was tampered with.
      final bytes = await _drive.downloadSyncManifest();
      if (bytes == null) {
        manifest = null;
      } else {
        var structurallyCorrupt = false;
        try {
          SyncManifestFile.parse(bytes);
        } on FormatException {
          structurallyCorrupt = true;
        }
        if (!structurallyCorrupt) {
          throw const DriveException(
            'O manifesto de sincronização remoto não pôde ser aberto com a chave deste cofre. Nada foi enviado.',
          );
        }
        if (remote.metadataVersion != session.metadata.metadataVersion ||
            vaultMetadataSha256(remote) !=
                vaultMetadataSha256(session.metadata)) {
          throw const DriveException(
            'O manifesto de sincronização remoto está corrompido e o vault.json remoto não corresponde aos metadados deste aparelho. Nada foi enviado.',
          );
        }
        manifest = null;
      }
    }
    final recordedSha = manifest?.vaultMetadataSha256;
    final recordedVersion = manifest?.vaultMetadataVersion;
    if (recordedSha != null && recordedVersion != null) {
      if (remote.metadataVersion < recordedVersion) {
        throw const DriveException(
          'O vault.json remoto é uma cópia antiga dos metadados do cofre (anterior à última troca de credenciais registrada no manifesto). Nada foi enviado.',
        );
      }
      if (remote.metadataVersion == recordedVersion &&
          vaultMetadataSha256(remote) != recordedSha) {
        throw const DriveException(
          'O vault.json remoto não corresponde ao manifesto de sincronização. Nada foi enviado.',
        );
      }
    }
  }

  static bool _sameBytes(Uint8List a, Uint8List b) {
    if (identical(a, b)) {
      return true;
    }
    if (a.length != b.length) {
      return false;
    }
    for (var index = 0; index < a.length; index++) {
      if (a[index] != b[index]) {
        return false;
      }
    }
    return true;
  }

  Future<SyncManifest> writeManifest({
    required VaultSession session,
    required String deviceId,
    required int remoteSequence,
    required int localSequence,
    required DateTime now,
    required VaultOperationToken token,
    required SyncManifest? previousManifest,
    required Map<String, SyncManifestArtifact> knownArtifacts,
    required AppliedDeltaIndex appliedDeltas,
  }) async {
    token.throwIfCancelled();
    final carried = <String, SyncManifestArtifact>{...knownArtifacts};
    final lastOwnSnapshotId = await _db.getSetting('lastOwnSnapshotId');
    final lastCloudSnapshotAt = DateTime.tryParse(
      await _db.getSetting('lastCloudSnapshotAt') ?? '',
    );
    var remoteSequenceBaseline = remoteSequence;
    final previousSequence = previousManifest?.sequence ?? 0;
    if (previousSequence > remoteSequenceBaseline) {
      remoteSequenceBaseline = previousSequence;
    }
    const maxAttempts = 4;
    for (var attempt = 0; attempt < maxAttempts; attempt++) {
      token.throwIfCancelled();
      // Re-read the current manifest immediately before writing so artifacts
      // committed by another device while this sync was running are preserved.
      ({Uint8List bytes, SyncManifest manifest})? downloaded;
      try {
        downloaded = await downloadManifest(session);
      } catch (error) {
        if (error is! FormatException && error is! VaultUnlockException) {
          rethrow;
        }
        if (previousManifest != null) {
          rethrow;
        }
        // A backup with no prior manifest may repair a *structurally*
        // corrupt file. A well-formed manifest that fails to open
        // belongs to another vault/key (or was tampered with) and must
        // never be overwritten.
        final existing = await _drive.downloadSyncManifest();
        if (existing != null) {
          var structurallyCorrupt = false;
          try {
            SyncManifestFile.parse(existing);
          } on FormatException {
            structurallyCorrupt = true;
          }
          if (!structurallyCorrupt) {
            rethrow;
          }
        }
        downloaded = null;
      }
      token.throwIfCancelled();
      final baseline = downloaded?.manifest ?? previousManifest;
      final observedSequence = downloaded?.manifest.sequence ?? 0;
      if (observedSequence > remoteSequenceBaseline) {
        remoteSequenceBaseline = observedSequence;
      }
      final sequence = SyncIntegrityPolicy.nextSequence(
        remoteSequence: remoteSequenceBaseline,
        localSequence: localSequence,
      );
      final snapshots = await _drive.listSnapshots();
      token.throwIfCancelled();
      final deltas = await _drive.listDeltas();
      token.throwIfCancelled();
      final artifacts = <SyncManifestArtifact>[];
      Future<void> collect(
        DriveBackupFile file,
        SnapshotDocumentKind kind,
      ) async {
        token.throwIfCancelled();
        final key = artifactKey(kind, file.id);
        final known = carried[key];
        if (known != null) {
          final artifact = known.copyWith(name: file.name, sequence: sequence);
          carried[key] = artifact;
          artifacts.add(artifact);
          return;
        }
        final previous = baseline?.artifactFor(file.id, kind);
        if (previous != null) {
          final artifact = previous.copyWith(name: file.name);
          carried[key] = artifact;
          artifacts.add(artifact);
          return;
        }
        if (baseline != null && baseline.enforcesArtifacts) {
          final claimed = await claimUnlistedArtifact(
            session: session,
            deviceId: deviceId,
            file: file,
            kind: kind,
            token: token,
            lastOwnSnapshotId: lastOwnSnapshotId,
            lastCloudSnapshotAt: lastCloudSnapshotAt,
            appliedDeltas: appliedDeltas,
          );
          if (claimed != null) {
            final artifact = claimed.copyWith(
              name: file.name,
              sequence: sequence,
            );
            carried[key] = artifact;
            artifacts.add(artifact);
          }
          // A file that is not listed in the current authenticated manifest
          // and cannot be proven as this device's own upload is unexpected;
          // never bless it into a new manifest.
          return;
        }
        final digest = await _verifiedArtifactDigest(
          file: file,
          kind: kind,
          token: token,
          session: session,
        );
        token.throwIfCancelled();
        if (digest == null) {
          // Foreign-vault or unverifiable file: never bless it into
          // the authenticated manifest.
          return;
        }
        final artifact = SyncManifestArtifact(
          id: file.id,
          name: file.name,
          kind: kind,
          sha256: digest,
          sequence: sequence,
        );
        carried[key] = artifact;
        artifacts.add(artifact);
      }

      for (final file in snapshots) {
        await collect(file, SnapshotDocumentKind.snapshot);
      }
      for (final file in deltas) {
        await collect(file, SnapshotDocumentKind.delta);
      }
      final consolidated = _consolidateCoverage(
        artifacts,
        newestSnapshotId: snapshots.isEmpty ? null : snapshots.first.id,
      );
      final deltaTimes = <String, DateTime>{
        for (final file in deltas)
          file.id: file.createdAt ?? DateTime.fromMillisecondsSinceEpoch(0),
      };
      SyncManifest buildManifest(List<SyncManifestArtifact> list) {
        return SyncManifest(
          vaultId: session.metadata.vaultId,
          sequence: sequence,
          updatedAt: now,
          deviceId: deviceId,
          snapshotCount: snapshots.length,
          deltaCount: deltas.length,
          latestSnapshotAt: snapshots.isEmpty
              ? null
              : snapshots.first.createdAt,
          formatVersion: SyncManifest.currentFormatVersion,
          artifacts: list,
          vaultMetadataSha256: vaultMetadataSha256(session.metadata),
          vaultMetadataVersion: session.metadata.metadataVersion,
        );
      }

      final fitted = await _sealManifestWithinLimit(
        artifacts: consolidated,
        deltaTimes: deltaTimes,
        buildManifest: buildManifest,
        masterKey: session.masterKey,
      );
      final manifest = fitted.manifest;
      final bytes = fitted.bytes;
      token.throwIfCancelled();
      await _drive.uploadSyncManifest(bytes);
      token.throwIfCancelled();
      final verified = await _drive.downloadSyncManifest();
      if (verified != null && _sameBytes(verified, bytes)) {
        await _db.setSetting('syncManifestSequence', '$sequence');
        await _clearPendingArtifacts();
        return manifest;
      }
      // Another device replaced the manifest concurrently. Keep every artifact
      // we accepted or uploaded and merge it with the latest remote manifest.
      for (final artifact in artifacts) {
        carried[artifactKey(artifact.kind, artifact.id)] = artifact;
      }
      remoteSequenceBaseline = sequence;
    }
    throw const SyncIntegrityException(
      'Outro aparelho atualizou o manifesto de sincronização ao mesmo tempo. Tente sincronizar novamente.',
    );
  }

  Future<void> publishAfterRestore({
    required Uint8List masterKey,
    required String vaultId,
    required VaultOperationToken token,
  }) async {
    try {
      final localSequence = await _localManifestSequence();
      // A restore is an explicit user action; accept the remote manifest on
      // the next sync even if it has a lower sequence.
      await _db.setSetting('syncManifestSequence', '0');
      token.throwIfCancelled();
      if (!_drive.isConfigured || !await _drive.hasSavedSession()) {
        return;
      }
      token.throwIfCancelled();
      final remoteManifestBytes = await _drive.downloadSyncManifest();
      token.throwIfCancelled();
      var remoteSequence = 0;
      SyncManifest? remoteManifest;
      if (remoteManifestBytes != null) {
        try {
          remoteManifest = await SyncManifestFile.parse(remoteManifestBytes)
              .open(masterKey);
          if (remoteManifest.vaultId != vaultId) {
            return;
          }
          remoteSequence = remoteManifest.sequence;
        } catch (_) {
          // A manifest that cannot be opened with this vault's key belongs to
          // another vault or was tampered with. Never overwrite it.
          return;
        }
      }
      final remoteMetadata = await _drive.downloadVaultMetadata();
      token.throwIfCancelled();
      if (remoteMetadata != null && remoteMetadata.vaultId != vaultId) {
        return;
      }
      final snapshots = await _drive.listSnapshots();
      token.throwIfCancelled();
      final deltas = await _drive.listDeltas();
      token.throwIfCancelled();
      final sequence = SyncIntegrityPolicy.nextSequence(
        remoteSequence: remoteSequence,
        localSequence: localSequence,
      );
      final existingByKey = <String, SyncManifestArtifact>{
        if (remoteManifest != null)
          for (final entry in remoteManifest.artifacts)
            artifactKey(entry.kind, entry.id): entry,
      };
      final artifacts = <SyncManifestArtifact>[];
      var foreignVault = false;
      Future<void> inspect(
        DriveBackupFile file,
        SnapshotDocumentKind kind,
      ) async {
        if (foreignVault) {
          return;
        }
        final cached = existingByKey[artifactKey(kind, file.id)];
        if (cached != null) {
          // Already authenticated in the remote manifest under this vault's
          // master key: reuse its digest and coversDeltaIds without
          // re-downloading every full backup from Drive.
          artifacts.add(cached);
          return;
        }
        token.throwIfCancelled();
        final artifact = await openRemoteArtifact(
          file: file,
          kind: kind,
          manifest: null,
          token: token,
        );
        token.throwIfCancelled();
        final parsed = artifact.opened.file;
        if (parsed.metadata.vaultId != vaultId) {
          await artifact.opened.cancel();
          foreignVault = true;
          return;
        }
        // Authenticate the payload while draining it: merely
        // discarding ciphertext bytes would bless a tampered file
        // whose header names this vault but whose frames do not
        // decrypt under its key.
        try {
          if (parsed.formatVersion == SnapshotFile.legacyVersion) {
            await artifact.opened.decrypt(masterKey, expectedKind: kind);
          } else {
            await for (final _ in artifact.opened.decryptStream(
              masterKey,
              expectedKind: kind,
            )) {
              token.throwIfCancelled();
            }
          }
        } on VaultOperationCancelled {
          await artifact.opened.cancel();
          rethrow;
        } catch (_) {
          await artifact.opened.cancel();
          // Unverifiable artifacts block publishing, same as foreign
          // ones: the next sync rewrites the manifest.
          foreignVault = true;
          return;
        }
        final digest = artifact.verifyDigest();
        artifacts.add(
          SyncManifestArtifact(
            id: file.id,
            name: file.name,
            kind: kind,
            sha256: digest,
            sequence: sequence,
          ),
        );
      }

      for (final snapshot in snapshots) {
        await inspect(snapshot, SnapshotDocumentKind.snapshot);
      }
      for (final delta in deltas) {
        await inspect(delta, SnapshotDocumentKind.delta);
      }
      if (foreignVault) {
        return;
      }
      final consolidated = _consolidateCoverage(
        artifacts,
        newestSnapshotId: snapshots.isEmpty ? null : snapshots.first.id,
      );
      final deltaTimes = <String, DateTime>{
        for (final file in deltas)
          file.id: file.createdAt ?? DateTime.fromMillisecondsSinceEpoch(0),
      };

      final deviceId = await _db.getOrCreateDeviceId();
      final fitted = await _sealManifestWithinLimit(
        artifacts: consolidated,
        deltaTimes: deltaTimes,
        buildManifest: (list) => SyncManifest(
          vaultId: vaultId,
          sequence: sequence,
          updatedAt: DateTime.now(),
          deviceId: deviceId,
          snapshotCount: snapshots.length,
          deltaCount: deltas.length,
          latestSnapshotAt: snapshots.isEmpty
              ? null
              : snapshots.first.createdAt,
          formatVersion: SyncManifest.currentFormatVersion,
          artifacts: list,
          vaultMetadataSha256: remoteMetadata == null
              ? null
              : vaultMetadataSha256(remoteMetadata),
          vaultMetadataVersion: remoteMetadata?.metadataVersion,
        ),
        masterKey: masterKey,
      );
      final bytes = fitted.bytes;
      token.throwIfCancelled();
      await _drive.uploadSyncManifest(bytes);
      token.throwIfCancelled();
      await _db.setSetting('syncManifestSequence', '$sequence');
    } on VaultOperationCancelled {
      rethrow;
    } catch (error) {
      // A restore already succeeded; the next sync will refresh the manifest.
      NonFatalErrors.report(error, context: 'backup:publish-manifest');
    }
  }

  Future<int> _localManifestSequence() async {
    return int.tryParse(await _db.getSetting('syncManifestSequence') ?? '') ??
        0;
  }

  /// Keeps the manifest under the sealed-size limit every device can read.
  ///
  /// Coverage lists only live on the newest snapshot (the union of all
  /// snapshots' coverage, capped), and if the artifact list itself is still
  /// too large the oldest delta entries are dropped from the manifest (never
  /// snapshots). Unlisted old deltas are simply skipped by readers instead of
  /// making every device reject the manifest forever.
  List<SyncManifestArtifact> _consolidateCoverage(
    List<SyncManifestArtifact> artifacts, {
    required String? newestSnapshotId,
    int maxCoverageIds = 512,
  }) {
    final coverage = <String>{};
    for (final artifact in artifacts) {
      if (artifact.kind == SnapshotDocumentKind.snapshot) {
        coverage.addAll(artifact.coversDeltaIds);
      }
    }
    final sortedCoverage = coverage.toList()..sort();
    final keptCoverage = sortedCoverage.length > maxCoverageIds
        ? sortedCoverage.sublist(sortedCoverage.length - maxCoverageIds)
        : sortedCoverage;
    var attached = false;
    final result = <SyncManifestArtifact>[];
    for (final artifact in artifacts) {
      final isNewest =
          artifact.kind == SnapshotDocumentKind.snapshot &&
          artifact.id == newestSnapshotId;
      if (isNewest && !attached) {
        attached = true;
        result.add(artifact.copyWith(coversDeltaIds: keptCoverage));
      } else if (artifact.coversDeltaIds.isNotEmpty) {
        result.add(artifact.copyWith(coversDeltaIds: const []));
      } else {
        result.add(artifact);
      }
    }
    if (!attached && keptCoverage.isNotEmpty) {
      final index = result.indexWhere(
        (artifact) => artifact.kind == SnapshotDocumentKind.snapshot,
      );
      if (index >= 0) {
        result[index] = result[index].copyWith(coversDeltaIds: keptCoverage);
      }
    }
    return result;
  }

  Future<({Uint8List bytes, SyncManifest manifest})> _sealManifestWithinLimit({
    required List<SyncManifestArtifact> artifacts,
    required Map<String, DateTime> deltaTimes,
    required SyncManifest Function(List<SyncManifestArtifact> artifacts)
    buildManifest,
    required Uint8List masterKey,
  }) async {
    var current = artifacts;
    while (true) {
      final candidate = buildManifest(current);
      // Exact-size check before sealing: AES-GCM/VaultCrypto adds a small
      // constant overhead plus the header length.
      final clearBytes = utf8.encode(jsonEncode(candidate.toJson())).length;
      final allowedClear =
          SyncManifestFile.maxSealedPayloadBytes -
          utf8.encode(candidate.vaultId).length -
          64;
      if (clearBytes > allowedClear) {
        final removable = current
            .where((artifact) => artifact.kind == SnapshotDocumentKind.delta)
            .toList();
        if (removable.isEmpty) {
          throw FormatException(SyncManifestFile.tooLargeMessage);
        }
        removable.sort(
          (a, b) => (deltaTimes[a.id] ?? DateTime.fromMillisecondsSinceEpoch(0))
              .compareTo(
                deltaTimes[b.id] ?? DateTime.fromMillisecondsSinceEpoch(0),
              ),
        );
        // Drop the oldest deltas in a proportional batch (average entry is
        // ~200 bytes) instead of retrying one artifact at a time.
        final estimatedDrop = ((clearBytes - allowedClear) / 180).ceil();
        final dropCount = estimatedDrop < 1
            ? 1
            : (estimatedDrop > removable.length
                  ? removable.length
                  : estimatedDrop);
        final dropIds = removable
            .take(dropCount)
            .map((artifact) => artifact.id)
            .toSet();
        current = current
            .where(
              (artifact) =>
                  !(artifact.kind == SnapshotDocumentKind.delta &&
                      dropIds.contains(artifact.id)),
            )
            .toList();
        continue;
      }
      final bytes = await SyncManifestFile.seal(
        manifest: candidate,
        masterKey: masterKey,
      );
      return (bytes: bytes, manifest: candidate);
    }
  }
}

/// A remote artifact opened for verification: the sealed stream, the
/// running digest over its ciphertext, and the manifest entry it must
/// match (when the manifest enforces artifacts).
class RemoteArtifactDownload {
  const RemoteArtifactDownload({
    required this.opened,
    required this.digest,
    required this.verifiesManifest,
    required this.entry,
  });

  final SnapshotFileStream opened;
  final StreamDigest digest;
  final bool verifiesManifest;
  final SyncManifestArtifact? entry;

  String verifyDigest() {
    final actual = digest.sha256Hex;
    if (verifiesManifest && entry != null && entry!.sha256 != actual) {
      throw const SyncIntegrityException(
        'O conteúdo de um arquivo remoto não corresponde ao manifesto de sincronização. Nada foi aplicado.',
      );
    }
    return actual;
  }
}

/// Deltas already applied by this device. [ids] holds Drive file IDs (the
/// stable identity); [legacyNames] holds not-yet-migrated names from the
/// pre-table `appliedDeltaFiles` setting, matched by name until the sync
/// listing resolves them to IDs.
class AppliedDeltaIndex {
  AppliedDeltaIndex({Set<String>? ids, Set<String>? legacyNames})
    : ids = ids ?? <String>{},
      legacyNames = legacyNames ?? <String>{};

  final Set<String> ids;
  final Set<String> legacyNames;

  bool isApplied(DriveBackupFile file) =>
      ids.contains(file.id) || legacyNames.contains(file.name);

  void record(String id, String name) {
    ids.add(id);
    legacyNames.remove(name);
  }
}
