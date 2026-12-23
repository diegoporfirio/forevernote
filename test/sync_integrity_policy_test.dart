import 'package:flutter_test/flutter_test.dart';
import 'package:forevernote/services/sync/sync_integrity_policy.dart';

void main() {
  test('detects rollbacks only for positive lower remote sequences', () {
    expect(
      SyncIntegrityPolicy.isRollback(remoteSequence: 4, localSequence: 5),
      isTrue,
    );
    expect(
      SyncIntegrityPolicy.isRollback(remoteSequence: 5, localSequence: 5),
      isFalse,
    );
    expect(
      SyncIntegrityPolicy.isRollback(remoteSequence: 6, localSequence: 5),
      isFalse,
    );
    // Sequence 0 means a fresh/missing manifest, not a rollback.
    expect(
      SyncIntegrityPolicy.isRollback(remoteSequence: 0, localSequence: 5),
      isFalse,
    );
    expect(
      SyncIntegrityPolicy.isRollback(remoteSequence: 0, localSequence: 0),
      isFalse,
    );
  });

  test('nextSequence is monotonic over both remote and local sequences', () {
    expect(
      SyncIntegrityPolicy.nextSequence(remoteSequence: 0, localSequence: 0),
      1,
    );
    expect(
      SyncIntegrityPolicy.nextSequence(remoteSequence: 10, localSequence: 3),
      11,
    );
    expect(
      SyncIntegrityPolicy.nextSequence(remoteSequence: 2, localSequence: 9),
      10,
    );
    // Legacy timestamp-based sequences stay monotonic without using the clock.
    expect(
      SyncIntegrityPolicy.nextSequence(
        remoteSequence: 1700000000000,
        localSequence: 0,
      ),
      1700000000001,
    );
  });

  test('SyncIntegrityException exposes its message', () {
    const error = SyncIntegrityException('rollback');
    expect(error.toString(), 'rollback');
    expect(error.message, 'rollback');
  });
}
