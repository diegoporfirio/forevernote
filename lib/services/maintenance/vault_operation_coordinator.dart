import 'dart:async';

import 'package:flutter/foundation.dart';

enum VaultOperationKind { sync, restore, backup, deleteAll }

/// Thrown when an in-flight operation is superseded by a delete-all request.
class VaultOperationCancelled implements Exception {
  const VaultOperationCancelled();

  @override
  String toString() => 'Operação cancelada.';
}

/// Thrown when a new operation is requested while another incompatible
/// operation (such as delete-all) is running.
class VaultOperationBlocked implements Exception {
  const VaultOperationBlocked([
    this.message =
        'A exclusão de dados está em andamento. Aguarde a conclusão.',
  ]);

  final String message;

  @override
  String toString() => message;
}

/// Cancellation token checked by long-running operations before mutating
/// local data or uploading anything.
class VaultOperationToken {
  bool _cancelled = false;

  bool get isCancelled => _cancelled;

  void cancel() {
    _cancelled = true;
  }

  void throwIfCancelled() {
    if (_cancelled) {
      throw const VaultOperationCancelled();
    }
  }
}

class _ActiveOperation {
  const _ActiveOperation(this.kind, this.token);

  final VaultOperationKind kind;
  final VaultOperationToken token;
}

/// Serializes sync, restore, backup and delete-all operations.
///
/// Delete-all gets priority: as soon as it is requested it flips the global
/// [isDeleting] flag (blocking new operations), cancels the active operation's
/// token, waits for it to unwind, and only then runs the deletion.
class VaultOperationCoordinator {
  final ValueNotifier<bool> _deleting = ValueNotifier<bool>(false);

  ValueListenable<bool> get deletionState => _deleting;

  bool get isDeleting => _deleting.value;

  bool _locked = false;
  Completer<void>? _lockReleased;
  _ActiveOperation? _active;

  VaultOperationKind? get activeOperation => _active?.kind;

  /// Runs [action] while holding the exclusive operation lock.
  ///
  /// Fails with [VaultOperationBlocked] if delete-all is pending or in progress.
  /// Waiting operations re-check that flag when the lock is released.
  Future<T> runExclusive<T>({
    required VaultOperationKind kind,
    required Future<T> Function(VaultOperationToken token) action,
  }) {
    if (_deleting.value) {
      return Future<T>.error(const VaultOperationBlocked());
    }
    if (!_locked) {
      final token = VaultOperationToken();
      _locked = true;
      _active = _ActiveOperation(kind, token);
      return _execute(action, token);
    }
    return _waitAndRun(kind, action);
  }

  Future<T> _waitAndRun<T>(
    VaultOperationKind kind,
    Future<T> Function(VaultOperationToken token) action,
  ) async {
    while (true) {
      if (_deleting.value) {
        throw const VaultOperationBlocked();
      }
      if (!_locked) {
        final token = VaultOperationToken();
        _locked = true;
        _active = _ActiveOperation(kind, token);
        return _execute(action, token);
      }
      _lockReleased ??= Completer<void>();
      await _lockReleased!.future;
    }
  }

  Future<T> _execute<T>(
    Future<T> Function(VaultOperationToken token) action,
    VaultOperationToken token,
  ) async {
    try {
      return await action(token);
    } finally {
      _release();
    }
  }

  /// Requests exclusive deletion. The global deleting state is set immediately
  /// and any active operation is asked to abort before [action] starts.
  Future<T> runDeleteAll<T>(Future<T> Function() action) {
    if (_deleting.value) {
      return Future<T>.error(const VaultOperationBlocked());
    }
    _deleting.value = true;
    _active?.token.cancel();
    return _runDeleteWhenUnlocked(action);
  }

  Future<T> _runDeleteWhenUnlocked<T>(Future<T> Function() action) async {
    try {
      while (_locked) {
        _lockReleased ??= Completer<void>();
        await _lockReleased!.future;
      }
      _locked = true;
      final token = VaultOperationToken();
      _active = _ActiveOperation(VaultOperationKind.deleteAll, token);
      try {
        return await action();
      } finally {
        _release();
      }
    } finally {
      _deleting.value = false;
    }
  }

  void _release() {
    _active = null;
    _locked = false;
    final released = _lockReleased;
    _lockReleased = null;
    released?.complete();
  }

  void dispose() {
    _deleting.dispose();
  }
}
