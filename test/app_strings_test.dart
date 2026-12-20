import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_localizations/flutter_localizations.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:forevernote/l10n/app_strings.dart';
import 'package:forevernote/l10n/app_strings_en.dart';

String _unescapeDartString(String raw) {
  final buffer = StringBuffer();
  for (var index = 0; index < raw.length; index++) {
    final char = raw[index];
    if (char != r'\' || index + 1 >= raw.length) {
      buffer.write(char);
      continue;
    }
    final next = raw[++index];
    switch (next) {
      case 'n':
        buffer.write('\n');
      case 'r':
        buffer.write('\r');
      case 't':
        buffer.write('\t');
      case "'":
        buffer.write("'");
      case '"':
        buffer.write('"');
      case r'\':
        buffer.write(r'\');
      default:
        buffer
          ..write(r'\')
          ..write(next);
    }
  }
  return buffer.toString();
}

Set<String> _translationKeysUsedInSource() {
  final callPattern = RegExp(r"\btr\(\s*((?:'(?:[^'\\]|\\.)*'\s*)+)");
  final literalPattern = RegExp(r"'(?:[^'\\]|\\.)*'");
  final keys = <String>{};
  for (final entity in Directory('lib').listSync(recursive: true)) {
    if (entity is! File || !entity.path.endsWith('.dart')) {
      continue;
    }
    if (entity.path.contains('/l10n/') || entity.path.endsWith('.g.dart')) {
      continue;
    }
    final source = entity.readAsStringSync();
    for (final match in callPattern.allMatches(source)) {
      final literals = literalPattern
          .allMatches(match.group(1)!)
          .map(
            (literal) => _unescapeDartString(
              literal.group(0)!.substring(1, literal.group(0)!.length - 1),
            ),
          )
          .toList();
      final key = literals.join();
      if (key.isNotEmpty) {
        keys.add(key);
      }
    }
  }
  return keys;
}

String _libSourceExcludingEnglishMap() {
  final entities = Directory('lib').listSync(recursive: true)
    ..sort((a, b) => a.path.compareTo(b.path));
  final buffer = StringBuffer();
  for (final entity in entities) {
    if (entity is! File ||
        !entity.path.endsWith('.dart') ||
        entity.path.endsWith('app_strings_en.dart')) {
      continue;
    }
    buffer
      ..write(entity.readAsStringSync())
      ..write('\n');
  }
  return buffer.toString();
}

/// The form [key] takes when written as an escaped Dart string literal,
/// so keys containing newlines or quotes still match their source text.
String _escapedForDartSource(String key) {
  return key
      .replaceAll(r'\', r'\\')
      .replaceAll('\n', r'\n')
      .replaceAll('\r', r'\r')
      .replaceAll('\t', r'\t')
      .replaceAll("'", r"\'")
      .replaceAll('"', r'\"');
}

void main() {
  tearDown(() => AppStrings.updateLocale(const Locale('en', 'US')));

  test('resolves Portuguese and English device locales', () {
    expect(
      resolveAppLocale(const [Locale('pt', 'PT')]),
      const Locale('pt', 'BR'),
    );
    expect(
      resolveAppLocale(const [Locale('en', 'GB')]),
      const Locale('en', 'US'),
    );
    expect(
      resolveAppLocale(const [Locale('fr', 'FR'), Locale('pt', 'BR')]),
      const Locale('pt', 'BR'),
    );
    expect(
      resolveAppLocale(const [Locale('fr', 'FR')]),
      const Locale('en', 'US'),
    );
    expect(resolveAppLocale(null), const Locale('en', 'US'));
  });

  localizationWidgetTests();

  test('translates source strings and interpolates arguments', () {
    AppStrings.updateLocale(const Locale('pt', 'BR'));
    expect(AppStrings.tr('Todas as notas'), 'Todas as notas');
    expect(AppStrings.tr('{count} nota(s)', args: {'count': 3}), '3 nota(s)');

    AppStrings.updateLocale(const Locale('en', 'US'));
    expect(AppStrings.tr('Todas as notas'), 'All notes');
    expect(AppStrings.tr('{count} nota(s)', args: {'count': 3}), '3 note(s)');
    expect(AppStrings.tr('Texto sem tradução'), 'Texto sem tradução');
    expect(AppStrings.tr('Antes de sincronizar'), 'Before syncing');
    expect(
      AppStrings.tr('Antes de restaurar um ponto de recuperação'),
      'Before restoring a recovery point',
    );
  });

  test('every literal UI string has an English translation', () {
    final missing =
        _translationKeysUsedInSource()
            .where((key) => !englishStrings.containsKey(key))
            .toList()
          ..sort();

    expect(missing, isEmpty, reason: 'Missing translations: $missing');
  });

  test('every English translation key is used in lib source', () {
    // A key counts as used when it is extracted from a `tr(...)` call
    // (which handles concatenated and escaped literals), or when its
    // exact text appears anywhere else in lib/ (plain literals, values
    // passed to helpers, and so on).
    final libSource = _libSourceExcludingEnglishMap();
    final usedKeys = _translationKeysUsedInSource();
    final unused =
        englishStrings.keys
            .where(
              (key) =>
                  !usedKeys.contains(key) &&
                  !libSource.contains(key) &&
                  !libSource.contains(_escapedForDartSource(key)),
            )
            .toList()
          ..sort();

    expect(unused, isEmpty, reason: 'Unused translations: $unused');
  });
}

void localizationWidgetTests() {
  testWidgets('widgets use the active locale', (tester) async {
    Future<void> pump(Locale locale) async {
      await tester.pumpWidget(
        MaterialApp(
          locale: locale,
          supportedLocales: const [Locale('en', 'US'), Locale('pt', 'BR')],
          localizationsDelegates: const [
            GlobalMaterialLocalizations.delegate,
            GlobalWidgetsLocalizations.delegate,
            GlobalCupertinoLocalizations.delegate,
          ],
          home: Builder(
            builder: (context) => Text(context.tr('Todas as notas')),
          ),
        ),
      );
      await tester.pumpAndSettle();
    }

    await pump(const Locale('en', 'US'));
    expect(find.text('All notes'), findsOneWidget);

    await pump(const Locale('pt', 'BR'));
    expect(find.text('Todas as notas'), findsOneWidget);
  });
}
