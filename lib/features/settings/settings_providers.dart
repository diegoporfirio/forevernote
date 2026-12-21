import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../core/app_providers.dart';

// -----------------------------------------------------------------------------
// Theme
// -----------------------------------------------------------------------------

class ThemeModeController extends Notifier<ThemeMode> {
  bool _loaded = false;

  ThemeMode _current = ThemeMode.system;

  @override
  ThemeMode build() {
    // Rebuild (and retry loading) when the bootstrap swaps in a fresh
    // database instance after unlock; a one-shot read that raced the
    // lock-time close would otherwise stick on the system theme.
    ref.watch(databaseProvider);
    if (!_loaded) {
      Future<void>.microtask(_load);
    }
    return _current;
  }

  Future<void> _load() async {
    if (_loaded) {
      return;
    }
    try {
      final raw = await ref.read(databaseProvider).getSetting('themeMode');
      _loaded = true;
      _current = switch (raw) {
        'light' => ThemeMode.light,
        'dark' => ThemeMode.dark,
        _ => ThemeMode.system,
      };
      state = _current;
    } catch (_) {
      // Keep the current theme instead of surfacing an unhandled async
      // error; the next database swap rebuild retries the load.
    }
  }

  Future<void> setMode(ThemeMode mode) async {
    _loaded = true;
    _current = mode;
    state = mode;
    await ref.read(databaseProvider).setSetting('themeMode', mode.name);
  }
}

final themeModeProvider = NotifierProvider<ThemeModeController, ThemeMode>(
  ThemeModeController.new,
);

// -----------------------------------------------------------------------------
// Language
// -----------------------------------------------------------------------------

enum AppLocaleMode { system, en, pt }

class LocaleModeController extends AsyncNotifier<AppLocaleMode> {
  @override
  Future<AppLocaleMode> build() async {
    // Watch so the mode reloads when the bootstrap swaps in a fresh
    // database instance after unlock (a one-shot read that raced the
    // lock-time close would otherwise stick on the fallback forever).
    final raw = await ref.watch(databaseProvider).getSetting('localeMode');
    return switch (raw) {
      'en' => AppLocaleMode.en,
      'pt' => AppLocaleMode.pt,
      _ => AppLocaleMode.system,
    };
  }

  Future<void> setMode(AppLocaleMode mode) async {
    state = AsyncData(mode);
    await ref.read(databaseProvider).setSetting('localeMode', mode.name);
  }
}

final localeModeProvider =
    AsyncNotifierProvider<LocaleModeController, AppLocaleMode>(
      LocaleModeController.new,
    );

// -----------------------------------------------------------------------------
// Auto-lock
// -----------------------------------------------------------------------------

class AutoLockSettings {
  const AutoLockSettings({this.minutes = 10, this.lockOnBackground = true});

  final int minutes;
  final bool lockOnBackground;

  AutoLockSettings copyWith({int? minutes, bool? lockOnBackground}) {
    return AutoLockSettings(
      minutes: minutes ?? this.minutes,
      lockOnBackground: lockOnBackground ?? this.lockOnBackground,
    );
  }
}

class AutoLockSettingsController extends AsyncNotifier<AutoLockSettings> {
  static const int defaultMinutes = 10;

  @override
  Future<AutoLockSettings> build() async {
    final database = ref.watch(databaseProvider);
    final minutes =
        int.tryParse(await database.getSetting('autoLockMinutes') ?? '') ??
        defaultMinutes;
    final lockOnBackground =
        (await database.getSetting('autoLockOnBackground') ?? 'true') == 'true';
    return AutoLockSettings(
      minutes: minutes.clamp(0, 240).toInt(),
      lockOnBackground: lockOnBackground,
    );
  }

  Future<void> setMinutes(int minutes) async {
    final current = state.value ?? const AutoLockSettings();
    final normalized = minutes.clamp(0, 240).toInt();
    state = AsyncData(current.copyWith(minutes: normalized));
    await ref
        .read(databaseProvider)
        .setSetting('autoLockMinutes', '$normalized');
  }

  Future<void> setLockOnBackground(bool value) async {
    final current = state.value ?? const AutoLockSettings();
    state = AsyncData(current.copyWith(lockOnBackground: value));
    await ref
        .read(databaseProvider)
        .setSetting('autoLockOnBackground', value ? 'true' : 'false');
  }
}

final autoLockSettingsProvider =
    AsyncNotifierProvider<AutoLockSettingsController, AutoLockSettings>(
      AutoLockSettingsController.new,
    );

// -----------------------------------------------------------------------------
// Privacy
// -----------------------------------------------------------------------------

class PrivacySettings {
  const PrivacySettings({
    this.blockScreenshots = true,
    this.showReminderContent = false,
  });

  final bool blockScreenshots;

  /// Whether reminder notifications may show the note title/reminder text.
  /// Defaults to false: notifications show a generic body so content does
  /// not leak to the lock screen.
  final bool showReminderContent;

  PrivacySettings copyWith({
    bool? blockScreenshots,
    bool? showReminderContent,
  }) {
    return PrivacySettings(
      blockScreenshots: blockScreenshots ?? this.blockScreenshots,
      showReminderContent: showReminderContent ?? this.showReminderContent,
    );
  }
}

class PrivacySettingsController extends AsyncNotifier<PrivacySettings> {
  static const String blockScreenshotsKey = 'privacyBlockScreenshots';
  static const String reminderShowContentKey = 'reminderShowContent';

  @override
  Future<PrivacySettings> build() async {
    final database = ref.watch(databaseProvider);
    final raw = await database.getSetting(blockScreenshotsKey);
    final showReminder =
        await database.getSetting(reminderShowContentKey) == 'true';
    return PrivacySettings(
      blockScreenshots: (raw ?? 'true') != 'false',
      showReminderContent: showReminder,
    );
  }

  Future<void> setBlockScreenshots(bool value) async {
    final current = state.value ?? const PrivacySettings();
    state = AsyncData(current.copyWith(blockScreenshots: value));
    await ref
        .read(databaseProvider)
        .setSetting(blockScreenshotsKey, value ? 'true' : 'false');
  }

  Future<void> setShowReminderContent(bool value) async {
    final current = state.value ?? const PrivacySettings();
    state = AsyncData(current.copyWith(showReminderContent: value));
    await ref
        .read(databaseProvider)
        .setSetting(reminderShowContentKey, value ? 'true' : 'false');
  }
}

final privacySettingsProvider =
    AsyncNotifierProvider<PrivacySettingsController, PrivacySettings>(
      PrivacySettingsController.new,
    );

class SyncSettings {
  const SyncSettings({
    this.autoSyncOnOpen = true,
    this.autoSyncOnChange = true,
    this.autoSyncIntervalMinutes = 5,
    this.backupRetention = 20,
    this.deltaRetentionDays = 30,
    this.syncIntegrityCheck = true,
  });

  final bool autoSyncOnOpen;
  final bool autoSyncOnChange;
  final int autoSyncIntervalMinutes;
  final int backupRetention;
  final int deltaRetentionDays;
  final bool syncIntegrityCheck;

  SyncSettings copyWith({
    bool? autoSyncOnOpen,
    bool? autoSyncOnChange,
    int? autoSyncIntervalMinutes,
    int? backupRetention,
    int? deltaRetentionDays,
    bool? syncIntegrityCheck,
  }) {
    return SyncSettings(
      autoSyncOnOpen: autoSyncOnOpen ?? this.autoSyncOnOpen,
      autoSyncOnChange: autoSyncOnChange ?? this.autoSyncOnChange,
      autoSyncIntervalMinutes:
          autoSyncIntervalMinutes ?? this.autoSyncIntervalMinutes,
      backupRetention: backupRetention ?? this.backupRetention,
      deltaRetentionDays: deltaRetentionDays ?? this.deltaRetentionDays,
      syncIntegrityCheck: syncIntegrityCheck ?? this.syncIntegrityCheck,
    );
  }
}

class SyncSettingsController extends AsyncNotifier<SyncSettings> {
  @override
  Future<SyncSettings> build() async {
    final database = ref.watch(databaseProvider);
    final auto =
        (await database.getSetting('autoSyncOnOpen') ?? 'true') != 'false';
    final autoOnChange =
        (await database.getSetting('autoSyncOnChange') ?? 'true') != 'false';
    final interval =
        int.tryParse(
          await database.getSetting('autoSyncIntervalMinutes') ?? '',
        ) ??
        5;
    final retention =
        int.tryParse(await database.getSetting('backupRetentionCount') ?? '') ??
        20;
    final deltaRetention =
        int.tryParse(await database.getSetting('deltaRetentionDays') ?? '') ??
        30;
    final integrity =
        (await database.getSetting('syncIntegrityCheck') ?? 'true') != 'false';
    return SyncSettings(
      autoSyncOnOpen: auto,
      autoSyncOnChange: autoOnChange,
      autoSyncIntervalMinutes: interval.clamp(0, 120).toInt(),
      backupRetention: retention.clamp(0, 500).toInt(),
      deltaRetentionDays: deltaRetention.clamp(0, 3650).toInt(),
      syncIntegrityCheck: integrity,
    );
  }

  Future<void> setAutoSyncOnOpen(bool value) async {
    final current = state.value ?? const SyncSettings();
    state = AsyncData(current.copyWith(autoSyncOnOpen: value));
    await ref
        .read(databaseProvider)
        .setSetting('autoSyncOnOpen', value ? 'true' : 'false');
  }

  Future<void> setAutoSyncOnChange(bool value) async {
    final current = state.value ?? const SyncSettings();
    state = AsyncData(current.copyWith(autoSyncOnChange: value));
    await ref
        .read(databaseProvider)
        .setSetting('autoSyncOnChange', value ? 'true' : 'false');
  }

  Future<void> setAutoSyncInterval(int minutes) async {
    final current = state.value ?? const SyncSettings();
    final normalized = minutes.clamp(0, 120).toInt();
    state = AsyncData(current.copyWith(autoSyncIntervalMinutes: normalized));
    await ref
        .read(databaseProvider)
        .setSetting('autoSyncIntervalMinutes', '$normalized');
  }

  Future<void> setSyncIntegrityCheck(bool value) async {
    final current = state.value ?? const SyncSettings();
    state = AsyncData(current.copyWith(syncIntegrityCheck: value));
    await ref
        .read(databaseProvider)
        .setSetting('syncIntegrityCheck', value ? 'true' : 'false');
  }

  Future<void> setDeltaRetention(int days) async {
    final current = state.value ?? const SyncSettings();
    final normalized = days.clamp(0, 3650).toInt();
    state = AsyncData(current.copyWith(deltaRetentionDays: normalized));
    await ref
        .read(databaseProvider)
        .setSetting('deltaRetentionDays', '$normalized');
  }

  Future<void> setBackupRetention(int value) async {
    final current = state.value ?? const SyncSettings();
    final normalized = value.clamp(0, 500).toInt();
    state = AsyncData(current.copyWith(backupRetention: normalized));
    await ref
        .read(databaseProvider)
        .setSetting('backupRetentionCount', '$normalized');
  }
}

final syncSettingsProvider =
    AsyncNotifierProvider<SyncSettingsController, SyncSettings>(
      SyncSettingsController.new,
    );
