import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:forevernote/l10n/app_strings.dart';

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

  test('translates source strings and interpolates arguments', () {
    AppStrings.updateLocale(const Locale('pt', 'BR'));
    expect(AppStrings.tr('Todas as notas'), 'Todas as notas');
    expect(AppStrings.tr('{count} nota(s)', args: {'count': 3}), '3 nota(s)');

    AppStrings.updateLocale(const Locale('en', 'US'));
    expect(AppStrings.tr('Todas as notas'), 'All notes');
    expect(AppStrings.tr('{count} nota(s)', args: {'count': 3}), '3 note(s)');
    expect(AppStrings.tr('Texto sem tradução'), 'Texto sem tradução');
  });
}
