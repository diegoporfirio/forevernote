import 'package:flutter/foundation.dart';

/// Single funnel for best-effort failures that are intentionally swallowed
/// (optional FTS indexing, OCR, reminder scheduling, cache cleanup...).
///
/// Swallowing is often correct for derived data, but it must not be silent:
/// every report increments [suppressedCount] so Settings can surface that
/// something degraded during this session. Only the context label and the
/// error type are logged in release builds; the error payload (which may
/// contain note titles or paths) is printed in debug builds only.
class NonFatalErrors {
  NonFatalErrors._();

  static int _suppressedCount = 0;
  static String? _lastContext;

  /// Number of non-fatal failures reported since the process started.
  static int get suppressedCount => _suppressedCount;

  /// Context label of the most recent report, if any.
  static String? get lastContext => _lastContext;

  static void report(
    Object error, {
    String context = '',
    StackTrace? stackTrace,
  }) {
    _suppressedCount++;
    if (context.isNotEmpty) {
      _lastContext = context;
    }
    debugPrint(
      '[forevernote] non-fatal error suppressed'
      '${context.isEmpty ? '' : ' ($context)'}: ${error.runtimeType}',
    );
    if (kDebugMode) {
      debugPrint('$error');
      if (stackTrace != null) {
        debugPrint('$stackTrace');
      }
    }
  }

  static void resetForTest() {
    _suppressedCount = 0;
    _lastContext = null;
  }
}
