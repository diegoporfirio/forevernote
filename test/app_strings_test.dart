import 'package:flutter/material.dart';
import 'package:flutter_localizations/flutter_localizations.dart';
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

  localizationWidgetTests();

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
