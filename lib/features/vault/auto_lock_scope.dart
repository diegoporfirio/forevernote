import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../providers.dart';
import '../../security/vault_controller.dart';

/// Locks the vault after a period of inactivity and when the app goes to
/// the background/minimized.
class AutoLockScope extends ConsumerStatefulWidget {
  const AutoLockScope({super.key, required this.child});

  final Widget child;

  @override
  ConsumerState<AutoLockScope> createState() => _AutoLockScopeState();
}

class _AutoLockScopeState extends ConsumerState<AutoLockScope> {
  Timer? _timer;
  late final AppLifecycleListener _lifecycle;
  int _minutes = AutoLockSettingsController.defaultMinutes;
  bool _lockOnBackground = true;
  bool _unlocked = false;

  @override
  void initState() {
    super.initState();
    HardwareKeyboard.instance.addHandler(_onKeyEvent);
    _lifecycle = AppLifecycleListener(onStateChange: _onLifecycleChanged);
    _unlocked = ref.read(vaultControllerProvider).isUnlocked;
    final settings = ref.read(autoLockSettingsProvider).value;
    if (settings != null) {
      _minutes = settings.minutes;
      _lockOnBackground = settings.lockOnBackground;
    }
    if (_unlocked) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted) {
          _restartTimer();
        }
      });
    }
  }

  @override
  void dispose() {
    HardwareKeyboard.instance.removeHandler(_onKeyEvent);
    _timer?.cancel();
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
    _restartTimer();
  }

  void _restartTimer() {
    _timer?.cancel();
    if (!_unlocked || _minutes <= 0) {
      return;
    }
    _timer = Timer(Duration(minutes: _minutes), _lockNow);
  }

  void _lockNow() {
    _timer?.cancel();
    if (!_unlocked) {
      return;
    }
    ref.read(vaultControllerProvider.notifier).lock();
  }

  void _onLifecycleChanged(AppLifecycleState state) {
    if (!_unlocked) {
      return;
    }
    switch (state) {
      case AppLifecycleState.hidden:
      case AppLifecycleState.paused:
        final operationRunning = ref.read(operationInProgressProvider);
        if (_lockOnBackground && !operationRunning) {
          _lockNow();
        }
        break;
      case AppLifecycleState.resumed:
        _restartTimer();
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
          _restartTimer();
        } else {
          _timer?.cancel();
        }
      },
    );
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
      _restartTimer();
    });

    return Listener(
      behavior: HitTestBehavior.translucent,
      onPointerDown: (_) => _recordActivity(),
      child: widget.child,
    );
  }
}
