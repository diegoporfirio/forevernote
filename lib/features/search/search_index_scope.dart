import 'dart:async';

import 'package:drift/drift.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../core/non_fatal_errors.dart';
import '../../data/app_database.dart';
import '../../providers.dart';
import '../../services/maintenance/vault_operation_coordinator.dart';

/// Automatically keeps attachment and inline-image search indexes up to date
/// without requiring the user to trigger a manual reindex.
///
/// Reacts to:
/// - Vault unlock (initial reconciliation and pending drain)
/// - Writes to source content tables (`notes`, `attachments`, `media_blobs`),
///   including on-demand blob downloads (`cacheAttachmentBytes` /
///   `cacheMediaBlobBytes`), debounced so bursts trigger one lightweight sweep
/// - App resume (retrying eligible transient failures with cooldown)
/// - Starting a search query (flushing any debounced sweep immediately)
class SearchIndexScope extends ConsumerStatefulWidget {
  const SearchIndexScope({
    super.key,
    required this.child,
    this.debounce = const Duration(seconds: 2),
    this.retryCooldown = const Duration(minutes: 5),
  });

  final Widget child;
  final Duration debounce;
  final Duration retryCooldown;

  @override
  ConsumerState<SearchIndexScope> createState() => _SearchIndexScopeState();
}

class _SearchIndexScopeState extends ConsumerState<SearchIndexScope> {
  late final AppLifecycleListener _lifecycle;
  VaultOperationCoordinator? _coordinator;
  StreamSubscription<Set<TableUpdate>>? _updates;
  AppDatabase? _listeningDatabase;
  Timer? _debounce;
  bool _pendingAfterOperation = false;
  bool _pendingRetryAfterOperation = false;

  @override
  void initState() {
    super.initState();
    _lifecycle = AppLifecycleListener(onStateChange: _onLifecycleChanged);
    _coordinator = ref.read(vaultOperationCoordinatorProvider);
    _coordinator!.deletionState.addListener(_onDeletionStateChanged);
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted) {
        _syncListenerWithState();
        if (ref.read(vaultControllerProvider).isUnlocked) {
          _triggerSync();
        }
      }
    });
  }

  @override
  void dispose() {
    _coordinator?.deletionState.removeListener(_onDeletionStateChanged);
    _debounce?.cancel();
    _updates?.cancel();
    _lifecycle.dispose();
    super.dispose();
  }

  void _onDeletionStateChanged() {
    if (!mounted) {
      return;
    }
    if (ref.read(vaultOperationCoordinatorProvider).isDeleting) {
      _debounce?.cancel();
      return;
    }
    if (ref.read(vaultControllerProvider).isUnlocked) {
      _syncListenerWithState();
      if (_pendingAfterOperation) {
        final retry = _pendingRetryAfterOperation;
        _pendingAfterOperation = false;
        _pendingRetryAfterOperation = false;
        _triggerSync(retryFailed: retry);
      }
    }
  }

  void _onLifecycleChanged(AppLifecycleState state) {
    if (state == AppLifecycleState.resumed &&
        mounted &&
        ref.read(vaultControllerProvider).isUnlocked) {
      _triggerSync(retryFailed: true);
    }
  }

  void _syncListenerWithState() {
    final unlocked = ref.read(vaultControllerProvider).isUnlocked;
    if (!unlocked) {
      _stopDatabaseListener();
      return;
    }
    final database = ref.read(databaseProvider);
    if (identical(_listeningDatabase, database) && _updates != null) {
      return;
    }
    _stopDatabaseListener();
    if (database.isClosed) {
      return;
    }
    _listeningDatabase = database;
    // Listen only to source content tables so writes from SearchIndexService
    // to attachment_texts/note_image_texts never trigger a feedback loop.
    _updates = database
        .tableUpdates(
          TableUpdateQuery.onAllTables([
            database.notes,
            database.attachments,
            database.mediaBlobs,
          ]),
        )
        .listen((_) => _onSourceContentChanged());
  }

  void _stopDatabaseListener() {
    _updates?.cancel();
    _updates = null;
    _listeningDatabase = null;
  }

  void _onSourceContentChanged() {
    if (!mounted || !ref.read(vaultControllerProvider).isUnlocked) {
      return;
    }
    if (_isDeferred) {
      _pendingAfterOperation = true;
      return;
    }
    _debounce?.cancel();
    _debounce = Timer(widget.debounce, _triggerSync);
  }

  bool get _isDeferred =>
      ref.read(vaultOperationCoordinatorProvider).isDeleting ||
      ref.read(operationInProgressProvider);

  void _triggerSync({bool retryFailed = false}) {
    if (!mounted || !ref.read(vaultControllerProvider).isUnlocked) {
      return;
    }
    if (_isDeferred) {
      _pendingAfterOperation = true;
      if (retryFailed) {
        _pendingRetryAfterOperation = true;
      }
      return;
    }
    _debounce?.cancel();
    final service = ref.read(searchIndexServiceProvider);
    unawaited(
      service
          .syncIndex(
            retryFailed: retryFailed,
            retryCooldown: widget.retryCooldown,
          )
          .catchError((Object error, StackTrace stackTrace) {
            NonFatalErrors.report(
              error,
              context: 'search-index:scope',
              stackTrace: stackTrace,
            );
          }),
    );
  }

  @override
  Widget build(BuildContext context) {
    ref.listen<bool>(
      vaultControllerProvider.select((state) => state.isUnlocked),
      (previous, next) {
        if (next) {
          _syncListenerWithState();
          _triggerSync();
        } else {
          _debounce?.cancel();
          _pendingAfterOperation = false;
          _pendingRetryAfterOperation = false;
          _stopDatabaseListener();
        }
      },
    );
    ref.listen<AppDatabase>(databaseProvider, (previous, next) {
      if (ref.read(vaultControllerProvider).isUnlocked) {
        _syncListenerWithState();
        _triggerSync();
      }
    });
    ref.listen<bool>(operationInProgressProvider, (previous, next) {
      if (previous == true && !next && _pendingAfterOperation) {
        final retry = _pendingRetryAfterOperation;
        _pendingAfterOperation = false;
        _pendingRetryAfterOperation = false;
        _triggerSync(retryFailed: retry);
      }
    });
    ref.listen<bool>(
      notesFilterProvider.select((filter) => filter.query.trim().isNotEmpty),
      (previous, next) {
        if (next && previous != true) {
          _triggerSync();
        }
      },
    );
    return widget.child;
  }
}
