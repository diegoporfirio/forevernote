import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:flutter_local_notifications/flutter_local_notifications.dart';
import 'package:timezone/data/latest_all.dart' as tz_data;
import 'package:timezone/timezone.dart' as tz;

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

/// Schedules reminders with the native notification system.
class LocalNotificationReminderScheduler implements ReminderScheduler {
  LocalNotificationReminderScheduler({FlutterLocalNotificationsPlugin? plugin})
    : _plugin = plugin ?? FlutterLocalNotificationsPlugin();

  static const String _channelId = 'forevernote_reminders';
  static const String _channelName = 'Reminders';
  static const String _channelDescription =
      'Note reminders created in ForeverNote.';

  final FlutterLocalNotificationsPlugin _plugin;
  final StreamController<int> _noteTapController =
      StreamController<int>.broadcast();
  bool _initialized = false;
  int? _pendingLaunchNoteId;

  @override
  bool get supportsBackgroundScheduling => !kIsWeb;

  @override
  Stream<int> get noteTapNoteIds => _noteTapController.stream;

  /// Consumes a notification tap captured while the vault was locked (before
  /// [ReminderScope] subscribed to [noteTapNoteIds]).
  int? takePendingNoteTap() {
    final pending = _pendingLaunchNoteId;
    _pendingLaunchNoteId = null;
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
    }
  }

  @override
  Future<void> initialize() async {
    if (_initialized) {
      return;
    }
    tz_data.initializeTimeZones();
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
        final noteId = reminderNoteIdFromPayload(
          launchDetails.notificationResponse?.payload,
        );
        if (noteId != null) {
          _pendingLaunchNoteId = noteId;
        }
      }
      final pending = _pendingLaunchNoteId;
      if (pending != null && _noteTapController.hasListener) {
        _pendingLaunchNoteId = null;
        _noteTapController.add(pending);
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
  Future<void> cancel(int reminderId) async {
    try {
      await _plugin.cancel(id: reminderId);
    } on Object {
      // Ignore missing notifications.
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
