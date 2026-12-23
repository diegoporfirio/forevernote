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

      final versions = await _database.noteVersionsForNotes([noteId]);
      final affectedVersionIds = versions
          .where(
            (version) => secrets.any(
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

      final conflicts = await _database.allNoteConflicts();
      for (final conflict in conflicts) {
        final text = [
          conflict.localTitle,
          conflict.localContent,
          plainTextFromDeltaJson(conflict.localContent),
          conflict.remoteTitle,
          conflict.remoteContent,
          plainTextFromDeltaJson(conflict.remoteContent),
        ].join('\n');
        if (secrets.any((secret) => _containsSecret(text, secret))) {
          await _database.deleteNoteConflict(conflict.id);
        }
      }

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
    try {
      final parsed = jsonDecode(decoded);
      return _jsonContainsSecret(parsed, secrets);
    } catch (_) {
      return secrets.any((secret) => _containsSecret(decoded, secret));
    }
  }

  bool _jsonContainsSecret(Object? node, List<String> secrets) {
    if (node is String) {
      return secrets.any((secret) => _containsSecret(node, secret));
    }
    if (node is List) {
      for (final item in node) {
        if (_jsonContainsSecret(item, secrets)) {
          return true;
        }
      }
      return false;
    }
    if (node is Map) {
      for (final entry in node.entries) {
        final key = entry.key;
        if (key is String &&
            secrets.any((secret) => _containsSecret(key, secret))) {
          return true;
        }
        if (_jsonContainsSecret(entry.value, secrets)) {
          return true;
        }
      }
    }
    return false;
  }

  bool _containsSecret(String haystack, String secret) {
    if (secret.isEmpty || haystack.isEmpty) {
      return false;
    }
    if (haystack.contains(secret)) {
      return true;
    }
    // Snapshot JSON nests note content as an escaped JSON string, and delta
    // content may escape quotes/backslashes as well; check single and double
    // JSON-escaped forms so those secrets cannot slip through.
    var escaped = _stripOuterQuotes(jsonEncode(secret));
    if (escaped != secret && haystack.contains(escaped)) {
      return true;
    }
    final doubleEscaped = _stripOuterQuotes(jsonEncode(escaped));
    return doubleEscaped != escaped && haystack.contains(doubleEscaped);
  }

  String _stripOuterQuotes(String encoded) {
    if (encoded.length < 2) {
      return encoded;
    }
    return encoded.substring(1, encoded.length - 1);
  }
}
