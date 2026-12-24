import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:forevernote/core/formatting.dart';
import 'package:forevernote/l10n/app_strings.dart';
import 'package:intl/date_symbol_data_local.dart';

void main() {
  setUpAll(() async {
    await initializeDateFormatting();
  });

  tearDown(() => AppStrings.updateLocale(const Locale('en', 'US')));

  test('formats dates using the active app locale', () {
    final date = DateTime(2026, 12, 18, 14, 5);
    final now = DateTime(2026, 12, 18, 20);

    AppStrings.updateLocale(const Locale('pt', 'BR'));
    expect(formatNoteTimestamp(date, now: now), '14:05');
    expect(
      formatNoteTimestamp(DateTime(2026, 11, 2, 9), now: now),
      contains('nov'),
    );
    expect(
      formatNoteTimestamp(DateTime(2025, 12, 18, 9), now: now),
      '18/12/2025',
    );
    final ptFull = formatFullDate(date);
    expect(ptFull, contains('dezembro'));
    expect(ptFull, contains('14:05'));

    AppStrings.updateLocale(const Locale('en', 'US'));
    expect(formatNoteTimestamp(date, now: now), '14:05');
    expect(
      formatNoteTimestamp(DateTime(2026, 11, 2, 9), now: now),
      contains('Nov'),
    );
    expect(
      formatNoteTimestamp(DateTime(2025, 12, 18, 9), now: now),
      '12/18/2025',
    );
    final enFull = formatFullDate(date);
    expect(enFull, contains('Dec'));
    expect(enFull, contains('2:05 PM'));
  });

  test('home dates format by locale and capitalize the weekday', () {
    AppStrings.updateLocale(const Locale('pt', 'BR'));
    expect(
      formatHomeDate(DateTime(2026, 12, 24)),
      'Quinta-feira, 24 de dezembro',
    );
    AppStrings.updateLocale(const Locale('en', 'US'));
    expect(formatHomeDate(DateTime(2026, 12, 24)), 'Thursday, December 24');
  });

  test('reminder due labels use today/tomorrow and short dates', () {
    final now = DateTime(2026, 12, 24, 10);
    AppStrings.updateLocale(const Locale('pt', 'BR'));
    expect(
      formatReminderDue(DateTime(2026, 12, 24, 18, 5), now: now),
      'Hoje, 18:05',
    );
    expect(
      formatReminderDue(DateTime(2026, 12, 25, 9), now: now),
      'Amanhã, 09:00',
    );
    expect(
      formatReminderDue(DateTime(2026, 12, 30, 8, 30), now: now),
      contains('30'),
    );

    AppStrings.updateLocale(const Locale('en', 'US'));
    expect(
      formatReminderDue(DateTime(2026, 12, 24, 18, 5), now: now),
      'Today, 6:05 PM',
    );
    expect(
      formatReminderDue(DateTime(2026, 12, 25, 9), now: now),
      'Tomorrow, 9:00 AM',
    );
  });

  test('notePreview normalizes whitespace and truncates safely', () {
    expect(notePreview('  hello \n  world  '), 'hello world');
    final long = List.filled(200, 'a').join();
    final preview = notePreview(long);
    expect(preview, endsWith('…'));
    expect(preview.length, lessThanOrEqualTo(141));
    // Emojis occupy two UTF-16 code units; truncation must not split them.
    final emojis = List.filled(100, '😀').join();
    expect(notePreview(emojis), '${List.filled(70, '😀').join()}…');
  });
}
