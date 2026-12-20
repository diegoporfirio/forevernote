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

  /// Next monotonic sequence: a pure counter over the highest sequence
  /// this vault has ever observed.
  ///
  /// The wall clock is deliberately not an input: a device with its clock
  /// set far in the future would otherwise inflate the sequence and make
  /// every legitimate remote manifest look like a rollback. Legacy
  /// sequences were timestamp-based; `max + 1` stays monotonic over those
  /// large values and stops the clock from moving the sequence any further.
  static int nextSequence({
    required int remoteSequence,
    required int localSequence,
  }) {
    return math.max(remoteSequence, localSequence) + 1;
  }
}
