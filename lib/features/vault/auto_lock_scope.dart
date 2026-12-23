import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../providers.dart';

/// Locks the vault after a period of inactivity and when the app goes to
/// the background/minimized.
class AutoLockScope extends ConsumerStatefulWidget {
  const AutoLockScope({super.key, required this.child, this.now});

  final Widget child;

  /// Clock used to measure inactivity; injectable for tests.
  final DateTime Function()? now;

  @override
  ConsumerState<AutoLockScope> createState() => _AutoLockScopeState();
}

class _AutoLockScopeState extends ConsumerState<AutoLockScope> {
  /// Hard cap for the operation-in-progress background bypass: an app left
  /// in the background during a long operation still locks eventually.
  static const Duration _maxBackgroundOperationDelay = Duration(minutes: 5);

  Timer? _timer;
  Timer? _backgroundTimer;
  AppLifecycleState? _lastLifecycleState;
  late final AppLifecycleListener _lifecycle;
  int _minutes = AutoLockSettingsController.defaultMinutes;
  bool _lockOnBackground = true;
  bool _unlocked = false;
  bool _operationRunning = false;
  DateTime? _lastActivityAt;

  DateTime get _now => widget.now?.call() ?? DateTime.now();

  @override
  void initState() {
    super.initState();
    HardwareKeyboard.instance.addHandler(_onKeyEvent);
    _lifecycle = AppLifecycleListener(onStateChange: _onLifecycleChanged);
    _unlocked = ref.read(vaultControllerProvider).isUnlocked;
    _operationRunning = ref.read(operationInProgressProvider);
    final settings = ref.read(autoLockSettingsProvider).value;
    if (settings != null) {
      _minutes = settings.minutes;
      _lockOnBackground = settings.lockOnBackground;
    }
    if (_unlocked) {
      _lastActivityAt = _now;
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted) {
          _scheduleTimer();
        }
      });
    }
  }

  @override
  void dispose() {
    HardwareKeyboard.instance.removeHandler(_onKeyEvent);
    _timer?.cancel();
    _backgroundTimer?.cancel();
    _lifecycle.dispose();
    super.dispose();
  }

  bool _onKeyEvent(KeyEvent event) {
    _recordActivity();
    return false;
  }

  void _recordActivity() {
    if (!_unlocked) {
      return;
    }
    _lastActivityAt = _now;
    _scheduleTimer();
  }

  void _scheduleTimer() {
    _timer?.cancel();
    _timer = null;
    if (!_unlocked || _minutes <= 0 || _operationRunning) {
      return;
    }
    final now = _now;
    final lastActivity = _lastActivityAt ?? now;
    _lastActivityAt ??= now;
    final remaining =
        Duration(minutes: _minutes) - now.difference(lastActivity);
    if (remaining <= Duration.zero) {
      _lockNow();
      return;
    }
    _timer = Timer(remaining, _lockNow);
  }

  void _lockNow() {
    _timer?.cancel();
    _timer = null;
    _backgroundTimer?.cancel();
    _backgroundTimer = null;
    if (!_unlocked) {
      return;
    }
    if (ref.read(operationInProgressProvider)) {
      // Never close the database while sync/backup/restore/delete is
      // writing: a suspend in the middle of a transaction leaves the
      // operation failing with "connection was closed". If the app is in the
      // background, re-check shortly; the operation-finished listener locks
      // as soon as the operation actually ends.
      final lifecycle = _lastLifecycleState;
      if (lifecycle == AppLifecycleState.hidden ||
          lifecycle == AppLifecycleState.paused) {
        _backgroundTimer = Timer(const Duration(minutes: 1), _lockNow);
      }
      return;
    }
    _unlocked = false;
    ref.read(vaultControllerProvider.notifier).lock();
  }

  void _onLifecycleChanged(AppLifecycleState state) {
    _lastLifecycleState = state;
    if (!_unlocked) {
      return;
    }
    switch (state) {
      case AppLifecycleState.hidden:
      case AppLifecycleState.paused:
        _backgroundTimer?.cancel();
        if (!_lockOnBackground) {
          break;
        }
        final operationRunning = ref.read(operationInProgressProvider);
        if (operationRunning) {
          // Do not interrupt the operation immediately, but never leave the
          // vault unlocked in the background indefinitely either.
          _backgroundTimer = Timer(_maxBackgroundOperationDelay, _lockNow);
        } else {
          _lockNow();
        }
        break;
      case AppLifecycleState.resumed:
        _backgroundTimer?.cancel();
        _scheduleTimer();
        break;
      case AppLifecycleState.inactive:
      case AppLifecycleState.detached:
        break;
    }
  }

  @override
  Widget build(BuildContext context) {
    ref.listen<bool>(
      vaultControllerProvider.select((state) => state.isUnlocked),
      (previous, next) {
        _unlocked = next;
        if (next) {
          _lastActivityAt = _now;
          _scheduleTimer();
        } else {
          _timer?.cancel();
          _backgroundTimer?.cancel();
        }
      },
    );
    ref.listen<bool>(operationInProgressProvider, (previous, next) {
      _operationRunning = next;
      if (next) {
        // Pause the inactivity timer for the duration of the operation so a
        // long restore/sync is never interrupted by closing the database.
        _timer?.cancel();
        _timer = null;
        return;
      }
      if (!_unlocked) {
        return;
      }
      // The background grace exists only so a long operation is not
      // interrupted. The moment it finishes while the app is still in the
      // background, lock right away instead of leaving the vault
      // unlocked until the hard-cap timer fires.
      if (previous == true && _lockOnBackground) {
        final lifecycle = _lastLifecycleState;
        if (lifecycle == AppLifecycleState.hidden ||
            lifecycle == AppLifecycleState.paused) {
          _lockNow();
          return;
        }
      }
      // Foreground operation ended: restart the idle countdown instead of
      // locking immediately after a long restore/backup.
      _lastActivityAt = _now;
      _scheduleTimer();
    });
    ref.listen<AsyncValue<AutoLockSettings>>(autoLockSettingsProvider, (
      previous,
      next,
    ) {
      final settings = next.value;
      if (settings == null) {
        return;
      }
      _minutes = settings.minutes;
      _lockOnBackground = settings.lockOnBackground;
      if (_unlocked) {
        _scheduleTimer();
      }
    });

    return Listener(
      behavior: HitTestBehavior.translucent,
      onPointerDown: (_) => _recordActivity(),
      child: widget.child,
    );
  }
}
