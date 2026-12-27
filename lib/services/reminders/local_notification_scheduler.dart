import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:flutter_local_notifications/flutter_local_notifications.dart';
import 'package:flutter_timezone/flutter_timezone.dart';
import 'package:timezone/data/latest_all.dart' as tz_data;
import 'package:timezone/timezone.dart' as tz;

import '../../core/habit_schedule.dart';
import '../../data/app_database.dart';
import '../../l10n/app_strings.dart';
import 'reminder_scheduler.dart';

/// Notification body for a reminder. Unless [showContent] was explicitly
/// enabled by the user, note content never reaches the lock screen.
String reminderNotificationBody({
  required String message,
  required String noteTitle,
  required bool showContent,
}) {
  if (!showContent) {
    return AppStrings.tr('Você tem um lembrete no ForeverNote.');
  }
  final trimmed = message.trim();
  return trimmed.isEmpty ? noteTitle : trimmed;
}

/// Notification body for a habit reminder. Habit names are only shown when
/// the user opted in to reminder content.
String habitNotificationBody({
  required String title,
  required bool showContent,
}) {
  final trimmed = title.trim();
  if (!showContent || trimmed.isEmpty) {
    return AppStrings.tr('Hora de registrar seus hábitos no ForeverNote.');
  }
  return AppStrings.tr('Hábito: {title}', args: {'title': trimmed});
}

/// Next local occurrence of [hour]:[minute], optionally restricted to an ISO
/// [weekday] (Monday=1 .. Sunday=7).
tz.TZDateTime nextHabitReminderTime({
  required tz.TZDateTime now,
  required int hour,
  required int minute,
  int? weekday,
}) {
  for (var offset = 0; offset <= 8; offset++) {
    final candidate = tz.TZDateTime(
      now.location,
      now.year,
      now.month,
      now.day + offset,
      hour,
      minute,
    );
    if (!candidate.isAfter(now)) {
      continue;
    }
    if (weekday != null && candidate.weekday != weekday) {
      continue;
    }
    return candidate;
  }
  return tz.TZDateTime(
    now.location,
    now.year,
    now.month,
    now.day + 1,
    hour,
    minute,
  );
}

/// Schedules note and habit reminders with the native notification system.
class LocalNotificationReminderScheduler
    implements ReminderScheduler, HabitReminderScheduler, NoteReminderCanceler {
  LocalNotificationReminderScheduler({FlutterLocalNotificationsPlugin? plugin})
    : _plugin = plugin ?? FlutterLocalNotificationsPlugin();

  static const String _channelId = 'forevernote_reminders';
  static const String _channelName = 'Reminders';
  static const String _channelDescription =
      'Note reminders created in ForeverNote.';
  static const String _habitChannelId = 'forevernote_habits';
  static const String _habitChannelName = 'Habits';
  static const String _habitChannelDescription =
      'Habit reminders created in ForeverNote.';

  final FlutterLocalNotificationsPlugin _plugin;
  final StreamController<int> _noteTapController =
      StreamController<int>.broadcast();
  final StreamController<String> _habitTapController =
      StreamController<String>.broadcast();
  bool _initialized = false;
  int? _pendingLaunchNoteId;
  String? _pendingLaunchHabitId;

  @override
  bool get supportsBackgroundScheduling => !kIsWeb;

  @override
  Stream<int> get noteTapNoteIds => _noteTapController.stream;

  @override
  Stream<String> get habitTapHabitIds => _habitTapController.stream;

  /// Consumes a note tap captured while the vault was locked (before
  /// [ReminderScope] subscribed to [noteTapNoteIds]).
  int? takePendingNoteTap() {
    final pending = _pendingLaunchNoteId;
    _pendingLaunchNoteId = null;
    return pending;
  }

  /// Consumes a habit notification tap captured while the vault was locked.
  String? takePendingHabitTap() {
    final pending = _pendingLaunchHabitId;
    _pendingLaunchHabitId = null;
    return pending;
  }

  void _handleNotificationResponse(NotificationResponse response) {
    final noteId = reminderNoteIdFromPayload(response.payload);
    if (noteId != null) {
      if (_noteTapController.hasListener) {
        _noteTapController.add(noteId);
      } else {
        _pendingLaunchNoteId = noteId;
      }
      return;
    }
    final habitId = habitIdFromPayload(response.payload);
    if (habitId != null) {
      if (_habitTapController.hasListener) {
        _habitTapController.add(habitId);
      } else {
        _pendingLaunchHabitId = habitId;
      }
    }
  }

  Future<void> _setupTimezone() async {
    tz_data.initializeTimeZones();
    try {
      final info = await FlutterTimezone.getLocalTimezone();
      tz.setLocalLocation(tz.getLocation(info.identifier));
    } on Object {
      // Fall back to the default location when the platform cannot report it.
    }
  }

  @override
  Future<void> initialize() async {
    if (_initialized) {
      return;
    }
    await _setupTimezone();
    const settings = InitializationSettings(
      android: AndroidInitializationSettings('ic_notification'),
      iOS: DarwinInitializationSettings(
        requestAlertPermission: false,
        requestBadgePermission: false,
        requestSoundPermission: false,
      ),
      macOS: DarwinInitializationSettings(
        requestAlertPermission: false,
        requestBadgePermission: false,
        requestSoundPermission: false,
      ),
      linux: LinuxInitializationSettings(defaultActionName: 'Open'),
      windows: WindowsInitializationSettings(
        appName: 'ForeverNote',
        appUserModelId: 'com.forevernote',
        guid: 'e7a4c9b0-2b5d-4a6c-9e1f-3c8d7a6b5e4f',
      ),
      web: WebInitializationSettings(),
    );
    try {
      await _plugin.initialize(
        settings: settings,
        onDidReceiveNotificationResponse: _handleNotificationResponse,
      );
      _initialized = true;
      final launchDetails = await _plugin.getNotificationAppLaunchDetails();
      if (launchDetails != null && launchDetails.didNotificationLaunchApp) {
        final payload = launchDetails.notificationResponse?.payload;
        final noteId = reminderNoteIdFromPayload(payload);
        if (noteId != null) {
          _pendingLaunchNoteId = noteId;
        }
        final habitId = habitIdFromPayload(payload);
        if (habitId != null) {
          _pendingLaunchHabitId = habitId;
        }
      }
      final pendingNote = _pendingLaunchNoteId;
      if (pendingNote != null && _noteTapController.hasListener) {
        _pendingLaunchNoteId = null;
        _noteTapController.add(pendingNote);
      }
      final pendingHabit = _pendingLaunchHabitId;
      if (pendingHabit != null && _habitTapController.hasListener) {
        _pendingLaunchHabitId = null;
        _habitTapController.add(pendingHabit);
      }
    } on Object {
      // Reminders remain available in-app even if notifications are denied.
    }
  }

  @override
  Future<void> requestPermissions() async {
    try {
      await _plugin
          .resolvePlatformSpecificImplementation<
            AndroidFlutterLocalNotificationsPlugin
          >()
          ?.requestNotificationsPermission();
      await _plugin
          .resolvePlatformSpecificImplementation<
            IOSFlutterLocalNotificationsPlugin
          >()
          ?.requestPermissions(alert: true, badge: true, sound: true);
      await _plugin
          .resolvePlatformSpecificImplementation<
            MacOSFlutterLocalNotificationsPlugin
          >()
          ?.requestPermissions(alert: true, badge: true, sound: true);
      await _plugin
          .resolvePlatformSpecificImplementation<
            WebFlutterLocalNotificationsPlugin
          >()
          ?.requestNotificationsPermission();
    } on Object {
      // Permission can be requested again from the reminder dialog.
    }
  }

  @override
  Future<void> schedule(
    Reminder reminder,
    String noteTitle, {
    bool showContent = false,
  }) async {
    // The web plugin does not support zonedSchedule; reminders stay visible
    // in-app only and the UI explains that capability difference.
    if (!supportsBackgroundScheduling) {
      return;
    }
    await initialize();
    final body = reminderNotificationBody(
      message: reminder.message,
      noteTitle: noteTitle,
      showContent: showContent,
    );
    final when = reminder.remindAt.isAfter(DateTime.now())
        ? reminder.remindAt
        : DateTime.now().add(const Duration(seconds: 1));
    try {
      await _plugin.zonedSchedule(
        id: reminder.id,
        title: AppStrings.tr('Lembrete'),
        body: body,
        scheduledDate: tz.TZDateTime.from(when.toUtc(), tz.UTC),
        notificationDetails: const NotificationDetails(
          android: AndroidNotificationDetails(
            _channelId,
            _channelName,
            channelDescription: _channelDescription,
            importance: Importance.high,
            priority: Priority.high,
            visibility: NotificationVisibility.private,
          ),
          iOS: DarwinNotificationDetails(),
          macOS: DarwinNotificationDetails(),
          linux: LinuxNotificationDetails(),
          windows: WindowsNotificationDetails(),
          web: WebNotificationDetails(requireInteraction: true),
        ),
        androidScheduleMode: AndroidScheduleMode.inexactAllowWhileIdle,
        payload: 'note:${reminder.noteId}',
      );
    } on Object catch (error) {
      throw reminderScheduleError(error);
    }
  }

  @override
  Future<void> scheduleHabit(Habit habit, {bool showContent = false}) async {
    if (!supportsBackgroundScheduling) {
      return;
    }
    final minutes = habit.reminderMinutes;
    if (minutes == null || minutes < 0 || minutes >= 24 * 60) {
      return;
    }
    await initialize();
    final hour = minutes ~/ 60;
    final minute = minutes % 60;
    final mask = habit.weekdays == 0 ? allWeekdaysMask : habit.weekdays;
    final now = tz.TZDateTime.now(tz.local);
    final body = habitNotificationBody(
      title: habit.title,
      showContent: showContent,
    );
    const details = NotificationDetails(
      android: AndroidNotificationDetails(
        _habitChannelId,
        _habitChannelName,
        channelDescription: _habitChannelDescription,
        importance: Importance.high,
        priority: Priority.high,
        visibility: NotificationVisibility.private,
      ),
      iOS: DarwinNotificationDetails(),
      macOS: DarwinNotificationDetails(),
      linux: LinuxNotificationDetails(),
      windows: WindowsNotificationDetails(),
    );
    try {
      if (mask == allWeekdaysMask) {
        final next = nextHabitReminderTime(
          now: now,
          hour: hour,
          minute: minute,
        );
        await _plugin.zonedSchedule(
          id: habitNotificationId(habit.id, 0),
          title: AppStrings.tr('Hábitos'),
          body: body,
          scheduledDate: next,
          notificationDetails: details,
          androidScheduleMode: AndroidScheduleMode.inexactAllowWhileIdle,
          matchDateTimeComponents: DateTimeComponents.time,
          payload: 'habit:${habit.id}',
        );
        return;
      }
      for (final weekday in habitWeekdaysFromMask(mask)) {
        final next = nextHabitReminderTime(
          now: now,
          hour: hour,
          minute: minute,
          weekday: weekday,
        );
        await _plugin.zonedSchedule(
          id: habitNotificationId(habit.id, weekday),
          title: AppStrings.tr('Hábitos'),
          body: body,
          scheduledDate: next,
          notificationDetails: details,
          androidScheduleMode: AndroidScheduleMode.inexactAllowWhileIdle,
          matchDateTimeComponents: DateTimeComponents.dayOfWeekAndTime,
          payload: 'habit:${habit.id}',
        );
      }
    } on Object catch (error) {
      throw reminderScheduleError(error);
    }
  }

  @override
  Future<void> cancel(int reminderId) async {
    try {
      await _plugin.cancel(id: reminderId);
    } on Object {
      // Ignore missing notifications.
    }
  }

  @override
  Future<void> cancelHabit(String habitId) async {
    for (var slot = 0; slot <= 7; slot++) {
      try {
        await _plugin.cancel(id: habitNotificationId(habitId, slot));
      } on Object {
        // Ignore missing notifications.
      }
    }
  }

  /// Cancels only note reminders, leaving habit reminders scheduled.
  @override
  Future<void> cancelAllNoteReminders() async {
    try {
      final pending = await _plugin.pendingNotificationRequests();
      for (final request in pending) {
        if (request.payload?.startsWith('note:') ?? false) {
          await _plugin.cancel(id: request.id);
        }
      }
    } on Object {
      // Ignore missing notifications/unsupported platforms.
    }
  }

  @override
  Future<void> cancelAllHabitReminders() async {
    try {
      final pending = await _plugin.pendingNotificationRequests();
      for (final request in pending) {
        if (request.payload?.startsWith('habit:') ?? false) {
          await _plugin.cancel(id: request.id);
        }
      }
    } on Object {
      // Ignore missing notifications/unsupported platforms.
    }
  }

  @override
  Future<void> cancelAll() async {
    try {
      await _plugin.cancelAll();
    } on Object {
      // Ignore missing notifications.
    }
  }
}
