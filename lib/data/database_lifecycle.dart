import 'dart:async';

/// Coordinates closing and reopening the local database with vault lock
/// state, so "locked" also means the database connection (and the key
/// material held by the SQLCipher/SQLite3MultipleCiphers codec) is gone
/// from the process — not just hidden behind the unlock UI.
///
/// The bootstrap registers close/reopen callbacks once the database is
/// open. Transitions are serialized through [_queue] so a lock racing an
/// unlock can never interleave a close with a reopen. Suspend/resume are
/// idempotent: suspending an already-suspended database (or resuming an
/// open one) is a no-op, which matters because several flows lock,
/// delete or adopt vaults through different paths.
class DatabaseLifecycle {
  DatabaseLifecycle._();

  static final DatabaseLifecycle instance = DatabaseLifecycle._();

  Future<void> Function()? _close;
  Future<void> Function()? _reopen;
  bool _suspended = false;
  Future<void> _queue = Future<void>.value();

  /// Upper bound for a single close or reopen callback so a hung background
  /// isolate or platform channel can never wedge [_queue] forever.
  Duration operationTimeout = const Duration(seconds: 15);

  /// Whether the database is currently closed because the vault locked.
  bool get isSuspended => _suspended;

  void register({
    required Future<void> Function() close,
    required Future<void> Function() reopen,
  }) {
    _close = close;
    _reopen = reopen;
  }

  void unregister({
    required Future<void> Function() close,
    required Future<void> Function() reopen,
  }) {
    if (identical(_close, close) && identical(_reopen, reopen)) {
      _close = null;
      _reopen = null;
      _suspended = false;
    }
  }

  /// Closes the database (vault locked). No-op when not registered or
  /// already suspended.
  ///
  /// Always transitions [_suspended] to `true` even if the close callback
  /// fails or times out so the next [resume] opens a clean instance instead of
  /// silently reusing a closed or half-closed database.
  Future<void> suspend() {
    return _enqueue(() async {
      final close = _close;
      if (close == null || _suspended) {
        return;
      }
      try {
        await close().timeout(operationTimeout);
      } finally {
        _suspended = true;
      }
    });
  }

  /// Reopens the database (vault unlocked). No-op when not registered or
  /// not suspended. Errors from the reopen callback propagate to the
  /// caller (the unlock attempt should fail visibly) without poisoning
  /// the queue for later transitions.
  Future<void> resume() {
    return _enqueue(() async {
      final reopen = _reopen;
      if (reopen == null || !_suspended) {
        return;
      }
      await reopen().timeout(operationTimeout);
      _suspended = false;
    });
  }

  Future<void> _enqueue(Future<void> Function() operation) {
    final completer = Completer<void>();
    _queue = _queue.then((_) async {
      try {
        await operation();
        completer.complete();
      } catch (error, stackTrace) {
        completer.completeError(error, stackTrace);
      }
    });
    return completer.future;
  }

  /// Test hook: drops registration and queue state.
  void resetForTest() {
    _close = null;
    _reopen = null;
    _suspended = false;
    _queue = Future<void>.value();
    operationTimeout = const Duration(seconds: 15);
  }
}
