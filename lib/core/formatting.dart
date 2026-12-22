import 'package:intl/intl.dart';

import '../l10n/app_strings.dart';
import 'text_truncation.dart';

final Map<String, DateFormat> _dateFormatCache = {};

DateFormat _formatter(String pattern, String locale) {
  final key = '$locale|$pattern';
  return _dateFormatCache.putIfAbsent(key, () => DateFormat(pattern, locale));
}

String _dateLocale() => AppStrings.isPortuguese ? 'pt_BR' : 'en_US';

String formatNoteTimestamp(DateTime date, {DateTime? now}) {
  final reference = now ?? DateTime.now();
  final local = date.toLocal();
  final sameDay =
      local.year == reference.year &&
      local.month == reference.month &&
      local.day == reference.day;
  final locale = _dateLocale();

  if (sameDay) {
    return _formatter('Hm', locale).format(local);
  }
  if (local.year == reference.year) {
    final pattern = AppStrings.isPortuguese ? 'd MMM' : 'MMM d';
    return _formatter(pattern, locale).format(local);
  }
  final pattern = AppStrings.isPortuguese ? 'dd/MM/yyyy' : 'MM/dd/yyyy';
  return _formatter(pattern, locale).format(local);
}

String formatFullDate(DateTime date) {
  final locale = _dateLocale();
  final pattern = AppStrings.isPortuguese
      ? "d 'de' MMMM 'de' y, HH:mm"
      : 'MMM d, y, h:mm a';
  return _formatter(pattern, locale).format(date.toLocal());
}

String formatBytes(int bytes) {
  if (bytes < 1024) {
    return '$bytes B';
  }
  if (bytes < 1024 * 1024) {
    return '${(bytes / 1024).toStringAsFixed(0)} KB';
  }
  if (bytes < 1024 * 1024 * 1024) {
    return '${(bytes / (1024 * 1024)).toStringAsFixed(1)} MB';
  }
  return '${(bytes / (1024 * 1024 * 1024)).toStringAsFixed(1)} GB';
}

String notePreview(String plainText, {int maxLength = 140}) {
  // Bound the input before running the regex so large notes do not scan their
  // entire text on every list item rebuild.
  final prefixLength = maxLength * 4;
  final source = truncateText(plainText, prefixLength);
  final normalized = source.replaceAll(RegExp(r'\s+'), ' ').trim();
  if (normalized.length <= maxLength) {
    return normalized;
  }
  return '${truncateText(normalized, maxLength).trimRight()}…';
}

String fileStem(String path) {
  final name = path.split(RegExp(r'[\\/]')).last;
  final dot = name.lastIndexOf('.');
  return dot > 0 ? name.substring(0, dot) : name;
}

String timestampForFile(DateTime date) {
  final local = date.toLocal();
  String two(int value) => value.toString().padLeft(2, '0');
  return '${local.year}${two(local.month)}${two(local.day)}-'
      '${two(local.hour)}${two(local.minute)}${two(local.second)}';
}
