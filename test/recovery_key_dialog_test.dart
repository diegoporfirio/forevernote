import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_localizations/flutter_localizations.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:forevernote/core/app_theme.dart';
import 'package:forevernote/features/vault/recovery_key_dialog.dart';
import 'package:forevernote/l10n/app_strings.dart';
import 'package:forevernote/security/recovery_key.dart';
import 'package:qr_flutter/qr_flutter.dart';

final String _formattedKey = RecoveryKey.format(
  RecoveryKey.encodeWithChecksum(
    List<int>.generate(32, (index) => (index * 37 + 11) % 256),
  ),
);

Future<void> _pumpOpener(
  WidgetTester tester, {
  required bool canDismiss,
  required void Function(bool result) onResult,
}) async {
  tester.view.physicalSize = const Size(1000, 1200);
  tester.view.devicePixelRatio = 1;
  addTearDown(tester.view.resetPhysicalSize);
  addTearDown(tester.view.resetDevicePixelRatio);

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
      home: Scaffold(
        body: Builder(
          builder: (context) => TextButton(
            onPressed: () async {
              final result = await showRecoveryKeyDialog(
                context,
                recoveryKey: _formattedKey,
                canDismiss: canDismiss,
              );
              onResult(result);
            },
            child: const Text('abrir'),
          ),
        ),
      ),
    ),
  );
  await tester.pump();
}

Future<void> _confirmDialog(WidgetTester tester) async {
  await tester.tap(find.byType(Checkbox));
  await tester.pump();
  await tester.tap(find.widgetWithText(FilledButton, 'Continuar'));
  await tester.pumpAndSettle();
}

void _installClipboardMock(List<String> copied) {
  TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
      .setMockMethodCallHandler(SystemChannels.platform, (call) async {
        switch (call.method) {
          case 'Clipboard.setData':
            final arguments = call.arguments as Map<dynamic, dynamic>?;
            copied.add(arguments?['text'] as String? ?? '');
            return null;
          case 'Clipboard.getData':
            return copied.isEmpty ? null : {'text': copied.last};
          default:
            return null;
        }
      });
  addTearDown(
    () => TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(SystemChannels.platform, null),
  );
}

void main() {
  setUp(() => AppStrings.updateLocale(const Locale('pt', 'BR')));
  tearDown(() => AppStrings.updateLocale(const Locale('en', 'US')));

  testWidgets(
    'shows the formatted key and QR, blocks dismissal, and confirms',
    (tester) async {
      bool? result;
      var completed = false;
      await _pumpOpener(
        tester,
        canDismiss: false,
        onResult: (value) {
          result = value;
          completed = true;
        },
      );

      await tester.tap(find.text('abrir'));
      await tester.pumpAndSettle();

      expect(find.text('Guarde sua chave de recuperação'), findsOneWidget);
      expect(find.text(_formattedKey), findsOneWidget);
      expect(find.byType(QrImageView), findsOneWidget);
      expect(find.text('Copiar'), findsOneWidget);
      expect(find.text('Salvar .txt'), findsOneWidget);
      expect(find.text('Guardei a chave em um lugar seguro.'), findsOneWidget);
      expect(find.text('Fechar'), findsNothing);

      final continueButton = tester.widget<FilledButton>(
        find.widgetWithText(FilledButton, 'Continuar'),
      );
      expect(continueButton.onPressed, isNull);

      // The barrier and the system back route must not dismiss the dialog.
      await tester.tapAt(const Offset(8, 8));
      await tester.pump();
      expect(find.text(_formattedKey), findsOneWidget);
      expect(completed, isFalse);

      await tester.binding.handlePopRoute();
      await tester.pump();
      expect(find.text(_formattedKey), findsOneWidget);
      expect(completed, isFalse);

      await _confirmDialog(tester);

      expect(completed, isTrue);
      expect(result, isTrue);
      expect(find.text(_formattedKey), findsNothing);

      await tester.pumpWidget(const SizedBox.shrink());
      await tester.pump(const Duration(milliseconds: 100));
    },
  );

  testWidgets('copy puts the key on the clipboard and shows a snack', (
    tester,
  ) async {
    final copied = <String>[];
    _installClipboardMock(copied);
    var completed = false;
    await _pumpOpener(
      tester,
      canDismiss: false,
      onResult: (_) => completed = true,
    );

    await tester.tap(find.text('abrir'));
    await tester.pumpAndSettle();

    await tester.tap(find.text('Copiar'));
    await tester.pumpAndSettle();

    expect(copied, [_formattedKey]);
    expect(find.text('Chave copiada.'), findsOneWidget);
    expect(find.text(_formattedKey), findsOneWidget);

    await _confirmDialog(tester);
    expect(completed, isTrue);
    // Closing the dialog clears the key from the clipboard immediately.
    expect(copied.last, '');
    expect(copied, hasLength(2));

    await tester.pumpWidget(const SizedBox.shrink());
    await tester.pump(const Duration(milliseconds: 100));
  });

  testWidgets('dismissible variant closes with Fechar returning false', (
    tester,
  ) async {
    bool? result;
    var completed = false;
    await _pumpOpener(
      tester,
      canDismiss: true,
      onResult: (value) {
        result = value;
        completed = true;
      },
    );

    await tester.tap(find.text('abrir'));
    await tester.pumpAndSettle();

    expect(find.text('Fechar'), findsOneWidget);
    await tester.tap(find.text('Fechar'));
    await tester.pumpAndSettle();

    expect(completed, isTrue);
    expect(result, isFalse);
    expect(find.text(_formattedKey), findsNothing);

    await tester.pumpWidget(const SizedBox.shrink());
    await tester.pump(const Duration(milliseconds: 100));
  });
}
