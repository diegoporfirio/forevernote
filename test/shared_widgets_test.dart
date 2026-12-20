import 'package:flutter/material.dart';
import 'package:flutter_localizations/flutter_localizations.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:forevernote/core/app_theme.dart';
import 'package:forevernote/l10n/app_strings.dart';
import 'package:forevernote/widgets/app_logo.dart';
import 'package:forevernote/widgets/dialogs.dart';
import 'package:forevernote/widgets/empty_state.dart';

Future<void> _pumpScaffold(
  WidgetTester tester,
  WidgetBuilder bodyBuilder,
) async {
  await tester.pumpWidget(
    MaterialApp(
      theme: AppTheme.light(),
      locale: const Locale('pt', 'BR'),
      supportedLocales: const [Locale('pt', 'BR'), Locale('en', 'US')],
      localizationsDelegates: const [
        GlobalMaterialLocalizations.delegate,
        GlobalCupertinoLocalizations.delegate,
        GlobalWidgetsLocalizations.delegate,
      ],
      home: Scaffold(body: Builder(builder: bodyBuilder)),
    ),
  );
  await tester.pump();
}

Future<void> _finish(WidgetTester tester) async {
  await tester.pumpWidget(const SizedBox.shrink());
  await tester.pump(const Duration(milliseconds: 100));
}

void main() {
  setUp(() => AppStrings.updateLocale(const Locale('pt', 'BR')));
  tearDown(() => AppStrings.updateLocale(const Locale('en', 'US')));

  testWidgets('AppLogo renders the mark, wordmark, and tagline', (
    tester,
  ) async {
    await _pumpScaffold(tester, (context) => const AppLogo(showTagline: true));
    await tester.pumpAndSettle();

    expect(find.byType(AppLogo), findsOneWidget);
    expect(find.byType(AppMark), findsOneWidget);
    expect(find.text('F'), findsOneWidget);
    expect(
      find.byWidgetPredicate(
        (widget) =>
            widget is RichText && widget.text.toPlainText() == 'ForeverNote',
      ),
      findsOneWidget,
    );
    expect(find.text('Suas notas, para sempre.'), findsOneWidget);

    await _finish(tester);
  });

  testWidgets('AppLogo honours a custom mark size and hides the tagline', (
    tester,
  ) async {
    await _pumpScaffold(tester, (context) => const AppLogo(markSize: 48));
    await tester.pumpAndSettle();

    final mark = tester.widget<AppMark>(find.byType(AppMark));
    expect(mark.size, 48);
    expect(mark.radius, 11);
    expect(find.text('Suas notas, para sempre.'), findsNothing);

    await _finish(tester);
  });

  testWidgets('EmptyState renders icon, texts, and a working action', (
    tester,
  ) async {
    var taps = 0;
    await _pumpScaffold(
      tester,
      (context) => EmptyState(
        icon: Icons.inbox_outlined,
        title: 'Nada aqui ainda',
        message: 'Crie a primeira nota para começar.',
        action: FilledButton(
          onPressed: () => taps++,
          child: const Text('Criar nota'),
        ),
      ),
    );
    await tester.pumpAndSettle();

    expect(find.byType(EmptyState), findsOneWidget);
    expect(find.byIcon(Icons.inbox_outlined), findsOneWidget);
    expect(find.text('Nada aqui ainda'), findsOneWidget);
    expect(find.text('Crie a primeira nota para começar.'), findsOneWidget);

    await tester.tap(find.text('Criar nota'));
    await tester.pump();
    expect(taps, 1);

    await _finish(tester);
  });

  testWidgets('EmptyState renders without an action', (tester) async {
    await _pumpScaffold(
      tester,
      (context) => const EmptyState(
        icon: Icons.search_off,
        title: 'Sem resultados',
        message: 'Nenhuma nota corresponde à busca.',
      ),
    );
    await tester.pumpAndSettle();

    expect(find.text('Sem resultados'), findsOneWidget);
    expect(find.text('Nenhuma nota corresponde à busca.'), findsOneWidget);
    expect(find.byType(FilledButton), findsNothing);

    await _finish(tester);
  });

  testWidgets('showConfirmDialog returns true on confirm', (tester) async {
    bool? result;
    var completed = false;
    await _pumpScaffold(tester, (context) {
      return TextButton(
        onPressed: () async {
          result = await showConfirmDialog(
            context,
            title: 'Apagar a nota?',
            message: 'Esta ação não pode ser desfeita.',
          );
          completed = true;
        },
        child: const Text('abrir'),
      );
    });

    await tester.tap(find.text('abrir'));
    await tester.pumpAndSettle();

    expect(find.text('Apagar a nota?'), findsOneWidget);
    expect(find.text('Esta ação não pode ser desfeita.'), findsOneWidget);
    expect(find.text('Cancelar'), findsOneWidget);
    expect(find.text('Confirmar'), findsOneWidget);

    await tester.tap(find.text('Confirmar'));
    await tester.pumpAndSettle();

    expect(completed, isTrue);
    expect(result, isTrue);
    expect(find.text('Apagar a nota?'), findsNothing);

    await _finish(tester);
  });

  testWidgets('destructive showConfirmDialog returns false on cancel', (
    tester,
  ) async {
    bool? result;
    var completed = false;
    await _pumpScaffold(tester, (context) {
      return TextButton(
        onPressed: () async {
          result = await showConfirmDialog(
            context,
            title: 'Apagar tudo?',
            message: 'Todas as notas serão removidas.',
            confirmLabel: 'Apagar tudo',
            destructive: true,
          );
          completed = true;
        },
        child: const Text('abrir'),
      );
    });

    await tester.tap(find.text('abrir'));
    await tester.pumpAndSettle();

    expect(find.text('Apagar tudo?'), findsOneWidget);
    expect(find.text('Apagar tudo'), findsOneWidget);

    await tester.tap(find.text('Cancelar'));
    await tester.pumpAndSettle();

    expect(completed, isTrue);
    expect(result, isFalse);
    expect(find.text('Apagar tudo?'), findsNothing);

    await _finish(tester);
  });

  testWidgets('showTextPromptDialog validates empty input and submits', (
    tester,
  ) async {
    String? result;
    var completed = false;
    await _pumpScaffold(tester, (context) {
      return TextButton(
        onPressed: () async {
          result = await showTextPromptDialog(
            context,
            title: 'Novo caderno',
            label: 'Nome do caderno',
            hint: 'Ex.: Pessoal',
          );
          completed = true;
        },
        child: const Text('abrir'),
      );
    });

    await tester.tap(find.text('abrir'));
    await tester.pumpAndSettle();

    expect(find.text('Novo caderno'), findsOneWidget);
    expect(find.text('Nome do caderno'), findsOneWidget);

    await tester.tap(find.text('Confirmar'));
    await tester.pumpAndSettle();

    expect(find.text('Informe um nome.'), findsOneWidget);
    expect(find.text('Novo caderno'), findsOneWidget);
    expect(completed, isFalse);

    await tester.enterText(find.byType(TextFormField), '  Pessoal  ');
    await tester.tap(find.text('Confirmar'));
    await tester.pumpAndSettle();

    expect(completed, isTrue);
    expect(result, 'Pessoal');
    expect(find.text('Novo caderno'), findsNothing);

    await _finish(tester);
  });

  testWidgets('showTextPromptDialog returns null on cancel', (tester) async {
    String? result;
    var completed = false;
    await _pumpScaffold(tester, (context) {
      return TextButton(
        onPressed: () async {
          result = await showTextPromptDialog(
            context,
            title: 'Renomear',
            label: 'Nome',
            initialValue: 'Antigo',
          );
          completed = true;
        },
        child: const Text('abrir'),
      );
    });

    await tester.tap(find.text('abrir'));
    await tester.pumpAndSettle();
    expect(find.text('Antigo'), findsOneWidget);

    await tester.tap(find.text('Cancelar'));
    await tester.pumpAndSettle();

    expect(completed, isTrue);
    expect(result, isNull);
    expect(find.text('Renomear'), findsNothing);

    await _finish(tester);
  });

  testWidgets('showAppSnack shows success and error variants', (tester) async {
    await _pumpScaffold(tester, (context) {
      return Column(
        children: [
          TextButton(
            onPressed: () => showAppSnack(context, 'Operação concluída.'),
            child: const Text('sucesso'),
          ),
          TextButton(
            onPressed: () =>
                showAppSnack(context, 'Falha simulada.', error: true),
            child: const Text('erro'),
          ),
        ],
      );
    });

    await tester.tap(find.text('sucesso'));
    await tester.pumpAndSettle();

    expect(find.text('Operação concluída.'), findsOneWidget);
    expect(find.byIcon(Icons.check_circle_outline), findsOneWidget);

    await tester.tap(find.text('erro'));
    await tester.pumpAndSettle();

    expect(find.text('Falha simulada.'), findsOneWidget);
    expect(find.text('Operação concluída.'), findsNothing);
    expect(find.byIcon(Icons.error_outline), findsOneWidget);

    await _finish(tester);
  });
}
