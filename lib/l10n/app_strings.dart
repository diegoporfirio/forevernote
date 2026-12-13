import 'package:flutter/widgets.dart';

import 'app_strings_en.dart';

/// Lightweight localization layer for user-facing text.
///
/// The Portuguese string is the source key. The English map provides the
/// translation. Keeping the source text as the key makes it easy to review the
/// UI in Portuguese and avoids duplicating long strings in the code.
class AppStrings {
  const AppStrings._();

  static Locale _locale = const Locale('en', 'US');

  static void updateLocale(Locale locale) {
    _locale = locale;
  }

  static Locale get locale => _locale;

  static bool get isPortuguese => _locale.languageCode == 'pt';

  static String tr(
    String source, {
    Map<String, Object?> args = const <String, Object?>{},
  }) {
    final template = isPortuguese ? source : (englishStrings[source] ?? source);
    return interpolate(template, args);
  }

  static String interpolate(String template, Map<String, Object?> args) {
    if (args.isEmpty) {
      return template;
    }
    var result = template;
    for (final entry in args.entries) {
      result = result.replaceAll('{${entry.key}}', '${entry.value}');
    }
    return result;
  }
}

/// Resolves the device locale to one of the supported app locales.
///
/// English is the default; any Portuguese variant maps to Brazilian
/// Portuguese. Unsupported languages fall back to English.
Locale resolveAppLocale(List<Locale>? preferredLocales) {
  for (final locale in preferredLocales ?? const <Locale>[]) {
    if (locale.languageCode == 'pt') {
      return const Locale('pt', 'BR');
    }
    if (locale.languageCode == 'en') {
      return const Locale('en', 'US');
    }
  }
  return const Locale('en', 'US');
}

extension AppStringsContext on BuildContext {
  String tr(
    String source, {
    Map<String, Object?> args = const <String, Object?>{},
  }) {
    final locale = Localizations.maybeLocaleOf(this) ?? AppStrings.locale;
    if (locale.languageCode == 'pt') {
      return AppStrings.interpolate(source, args);
    }
    return AppStrings.interpolate(englishStrings[source] ?? source, args);
  }

  bool get isPortuguese =>
      Localizations.maybeLocaleOf(this)?.languageCode == 'pt';
}
