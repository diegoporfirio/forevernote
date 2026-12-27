import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';

import '../../providers.dart';
import '../../services/reminders/local_notification_scheduler.dart';

/// Reconciles habit notifications after unlock/resume and opens the home
/// dashboard when a habit reminder notification is tapped.
class HabitReminderScope extends ConsumerStatefulWidget {
  const HabitReminderScope({super.key, required this.child});

  final Widget child;

  @override
  ConsumerState<HabitReminderScope> createState() => _HabitReminderScopeState();
}

class _HabitReminderScopeState extends ConsumerState<HabitReminderScope> {
  late final AppLifecycleListener _lifecycle;
  StreamSubscription<String>? _habitTaps;
  bool _initializing = false;

  @override
  void initState() {
    super.initState();
    _lifecycle = AppLifecycleListener(
      onStateChange: (state) {
        if (state == AppLifecycleState.resumed) {
          _reschedule();
        }
      },
    );
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted) {
        _initialize();
      }
    });
  }

  @override
  void dispose() {
    _habitTaps?.cancel();
    _habitTaps = null;
    _lifecycle.dispose();
    super.dispose();
  }

  void _subscribeTaps() {
    final scheduler = ref.read(habitReminderSchedulerProvider);
    _habitTaps ??= scheduler.habitTapHabitIds.listen(_handleHabitTap);
    if (scheduler is LocalNotificationReminderScheduler) {
      final pending = scheduler.takePendingHabitTap();
      if (pending != null) {
        WidgetsBinding.instance.addPostFrameCallback((_) {
          if (mounted) {
            _handleHabitTap(pending);
          }
        });
      }
    }
  }

  Future<void> _initialize() async {
    if (_initializing || !ref.read(vaultControllerProvider).isUnlocked) {
      return;
    }
    _initializing = true;
    _subscribeTaps();
    ref.invalidate(habitsTodayProvider);
    try {
      await ref.read(habitServiceProvider).rescheduleReminders();
    } finally {
      _initializing = false;
    }
  }

  Future<void> _reschedule() async {
    if (!mounted || !ref.read(vaultControllerProvider).isUnlocked) {
      return;
    }
    ref.invalidate(habitsTodayProvider);
    await ref.read(habitServiceProvider).rescheduleReminders();
  }

  void _handleHabitTap(String habitId) {
    if (!mounted || !ref.read(vaultControllerProvider).isUnlocked) {
      return;
    }
    ref.read(homeVisibleProvider.notifier).showHome();
    context.go('/');
  }

  @override
  Widget build(BuildContext context) {
    ref.listen<bool>(
      vaultControllerProvider.select((state) => state.isUnlocked),
      (previous, next) {
        if (next) {
          _initialize();
        }
      },
    );
    return widget.child;
  }
}
