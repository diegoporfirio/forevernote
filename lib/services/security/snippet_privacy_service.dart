import 'dart:convert';

import 'package:archive/archive.dart';

import '../../core/delta_utils.dart';
import '../../data/app_database.dart';

/// Atomically persists an editor change that encrypts a text snippet and
/// removes plaintext copies from local history and recovery points.
class SnippetPrivacyService {
  SnippetPrivacyService(this._database);

  static const int maxDecodedBytes = 512 * 1024 * 1024;

  final AppDatabase _database;

  Future<void> persistEncryptedSnippet({
    required int noteId,
    required String title,
    required String content,
    required Iterable<String> encryptedTexts,
  }) async {
    final secrets = encryptedTexts
        .where((text) => text.isNotEmpty)
        .toSet()
        .toList();
    await _database.transaction(() async {
      await _database.updateNoteFields(
        noteId,
        title: title,
        content: content,
        recordVersion: false,
      );
      if (secrets.isEmpty) {
        return;
      }

      final versions = await _database.allNoteVersions();
      final affectedVersionIds = versions
          .where(
            (version) =>
                version.noteId == noteId &&
                secrets.any(
                  (secret) =>
                      _containsSecret(version.plainText, secret) ||
                      _containsSecret(version.content, secret) ||
                      _containsSecret(
                        plainTextFromDeltaJson(version.content),
                        secret,
                      ),
                ),
          )
          .map((version) => version.id)
          .toList();
      await _database.deleteNoteVersions(affectedVersionIds);

      final points = await _database.allRecoveryPoints();
      for (final point in points) {
        if (_recoveryPointContainsSecret(point.data, secrets)) {
          await _database.deleteRecoveryPoint(point.id);
        }
      }
    });
  }

  bool _recoveryPointContainsSecret(
    List<int> compressed,
    List<String> secrets,
  ) {
    String decoded;
    try {
      final bytes = GZipDecoder().decodeBytes(
        compressed,
        verify: true,
        maxOutputSize: maxDecodedBytes,
      );
      decoded = utf8.decode(bytes, allowMalformed: true);
    } catch (_) {
      // A point that cannot be decoded cannot be restored either.
      return false;
    }
    return secrets.any((secret) => _containsSecret(decoded, secret));
  }

  bool _containsSecret(String haystack, String secret) {
    if (secret.isEmpty || haystack.isEmpty) {
      return false;
    }
    if (haystack.contains(secret)) {
      return true;
    }
    final encoded = jsonEncode(secret);
    if (encoded.length < 2) {
      return false;
    }
    final escaped = encoded.substring(1, encoded.length - 1);
    return escaped != secret && haystack.contains(escaped);
  }
}
