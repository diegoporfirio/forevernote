import 'dart:math' as math;

class SyncIntegrityException implements Exception {
  const SyncIntegrityException(this.message);

  final String message;

  @override
  String toString() => message;
}

/// Pure rules used to detect remote rollbacks.
class SyncIntegrityPolicy {
  const SyncIntegrityPolicy._();

  static bool isRollback({
    required int remoteSequence,
    required int localSequence,
  }) {
    return remoteSequence > 0 && remoteSequence < localSequence;
  }

  static int nextSequence({
    required int remoteSequence,
    required int localSequence,
    DateTime? now,
  }) {
    final timestamp = (now ?? DateTime.now()).millisecondsSinceEpoch;
    return math.max(remoteSequence, math.max(localSequence, timestamp)) + 1;
  }
}
