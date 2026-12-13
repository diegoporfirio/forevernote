import 'package:intl/intl.dart';

String formatNoteTimestamp(DateTime date, {DateTime? now}) {
  final reference = now ?? DateTime.now();
  final local = date.toLocal();
  final sameDay =
      local.year == reference.year &&
      local.month == reference.month &&
      local.day == reference.day;

  if (sameDay) {
    return DateFormat.Hm('pt_BR').format(local);
  }
  if (local.year == reference.year) {
    return DateFormat('d MMM', 'pt_BR').format(local);
  }
  return DateFormat('dd/MM/yyyy', 'pt_BR').format(local);
}

String formatFullDate(DateTime date) {
  return DateFormat(
    "d 'de' MMMM 'de' y, HH:mm",
    'pt_BR',
  ).format(date.toLocal());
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
  final normalized = plainText.replaceAll(RegExp(r'\s+'), ' ').trim();
  if (normalized.length <= maxLength) {
    return normalized;
  }
  return '${normalized.substring(0, maxLength).trimRight()}…';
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
