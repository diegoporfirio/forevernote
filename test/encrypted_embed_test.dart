import 'dart:convert';
import 'dart:typed_data';

import 'package:flutter/material.dart';
import 'package:flutter_localizations/flutter_localizations.dart';

import 'package:flutter_quill/flutter_quill.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:forevernote/core/app_theme.dart';
import 'package:forevernote/l10n/app_strings.dart';
import 'package:forevernote/features/notes/encrypted_text_embed.dart';
import 'package:forevernote/services/html_service.dart';
import 'package:forevernote/services/security/snippet_crypto.dart';

void main() {
  test(
    'replaces selected text with an encrypted embed and keeps it secret',
    () async {
      final payload = await SnippetCrypto(
        memoryKib: 16 * 1024,
        iterations: 2,
        parallelism: 1,
      ).encrypt(text: 'segredo', password: 'senha-teste-123', hint: 'teste');

      final document = Document.fromJson([
        {'insert': 'início segredo fim\n'},
      ]);
      final controller = QuillController(
        document: document,
        selection: const TextSelection.collapsed(offset: 0),
      );

      controller.replaceText(
        7,
        7,
        BlockEmbed(encryptedTextEmbedType, jsonEncode(payload.toJson())),
        const TextSelection.collapsed(offset: 8),
      );

      final serialized = jsonEncode(document.toDelta().toJson());
      expect(document.toPlainText(), isNot(contains('segredo')));
      expect(serialized, isNot(contains('segredo')));
      expect(serialized, contains(encryptedTextEmbedType));

      final decoded = jsonDecode(serialized) as List;
      final embed = decoded
          .whereType<Map>()
          .map((row) => row['insert'])
          .whereType<Map>()
          .firstWhere((row) => row.containsKey(encryptedTextEmbedType));
      final restored = EncryptedSnippetPayload.fromJson(
        (jsonDecode(embed[encryptedTextEmbedType] as String) as Map)
            .cast<String, dynamic>(),
      );
      expect(
        await SnippetCrypto(
          memoryKib: 16 * 1024,
          iterations: 2,
          parallelism: 1,
        ).decrypt(payload: restored, password: 'senha-teste-123'),
        'segredo',
      );

      final html = const HtmlService().exportDelta(serialized);
      expect(html, isNot(contains('segredo')));
      expect(html.toLowerCase(), contains('encrypted'));
    },
  );

  _dialogTests();
}

class _FakeSnippetCrypto extends SnippetCrypto {
  String? _password;

  @override
  Future<EncryptedSnippetPayload> encrypt({
    required String text,
    required String password,
    String hint = '',
  }) async {
    _password = password;
    return EncryptedSnippetPayload(
      version: EncryptedSnippetPayload.currentVersion,
      hint: hint,
      salt: Uint8List(16),
      memoryKib: 16 * 1024,
      iterations: 2,
      parallelism: 1,
      nonce: Uint8List(12),
      cipherText: Uint8List.fromList(utf8.encode(text)),
      mac: Uint8List(16),
    );
  }

  @override
  Future<String> decrypt({
    required EncryptedSnippetPayload payload,
    required String password,
  }) async {
    if (password != _password) {
      throw SnippetException(
        AppStrings.tr('Senha incorreta ou texto criptografado corrompido.'),
      );
    }
    return utf8.decode(payload.cipherText);
  }
}

Future<void> _pumpDialogHost(
  WidgetTester tester,
  Widget Function(BuildContext) body,
) {
  return tester.pumpWidget(
    MaterialApp(
      theme: AppTheme.light(),
      locale: const Locale('pt', 'BR'),
      supportedLocales: const [Locale('pt', 'BR'), Locale('en')],
      localizationsDelegates: const [
        GlobalMaterialLocalizations.delegate,
        GlobalWidgetsLocalizations.delegate,
        GlobalCupertinoLocalizations.delegate,
      ],
      home: Scaffold(body: Builder(builder: body)),
    ),
  );
}

void _dialogTests() {
  testWidgets('encrypts the selection through the dialog', (tester) async {
    final crypto = _FakeSnippetCrypto();
    final controller = QuillController(
      document: Document.fromJson([
        {'insert': 'início segredo fim\n'},
      ]),
      selection: const TextSelection(baseOffset: 7, extentOffset: 14),
    );

    await _pumpDialogHost(
      tester,
      (context) => TextButton(
        onPressed: () =>
            showEncryptSnippetDialog(context, controller, crypto: crypto),
        child: const Text('encrypt'),
      ),
    );
    await tester.tap(find.text('encrypt'));
    await tester.pumpAndSettle();

    expect(find.text('Criptografar trecho'), findsOneWidget);
    final fields = find.byType(TextField);
    await tester.enterText(fields.at(0), 'senha-teste-123');
    await tester.enterText(fields.at(1), 'senha-teste-123');
    await tester.tap(find.widgetWithText(FilledButton, 'Criptografar'));
    await tester.pumpAndSettle();

    final serialized = jsonEncode(controller.document.toDelta().toJson());
    expect(controller.document.toPlainText(), isNot(contains('segredo')));
    expect(serialized, contains(encryptedTextEmbedType));

    final decoded = jsonDecode(serialized) as List;
    final embed = decoded
        .whereType<Map>()
        .map((row) => row['insert'])
        .whereType<Map>()
        .firstWhere((row) => row.containsKey(encryptedTextEmbedType));
    final payload = EncryptedSnippetPayload.fromJson(
      (jsonDecode(embed[encryptedTextEmbedType] as String) as Map)
          .cast<String, dynamic>(),
    );
    expect(
      await crypto.decrypt(payload: payload, password: 'senha-teste-123'),
      'segredo',
    );
  });

  testWidgets('decrypts into the note instead of the dialog', (tester) async {
    final crypto = _FakeSnippetCrypto();
    final payload = await crypto.encrypt(
      text: 'segredo',
      password: 'senha-teste-123',
    );
    final controller = QuillController(
      document: Document.fromJson([
        {'insert': 'início '},
        {
          'insert': {encryptedTextEmbedType: jsonEncode(payload.toJson())},
        },
        {'insert': ' fim\n'},
      ]),
      selection: const TextSelection.collapsed(offset: 0),
    );
    final offset = controller.document.toPlainText().indexOf('\uFFFC');
    expect(offset, greaterThanOrEqualTo(0));

    await _pumpDialogHost(
      tester,
      (context) => TextButton(
        onPressed: () => showDecryptSnippetDialog(
          context,
          payload,
          crypto: crypto,
          onDecrypted: (text) => controller.replaceText(
            offset,
            1,
            text,
            TextSelection.collapsed(offset: offset + text.length),
          ),
        ),
        child: const Text('decrypt'),
      ),
    );
    await tester.tap(find.text('decrypt'));
    await tester.pumpAndSettle();
    await tester.enterText(find.byType(TextField), 'senha-teste-123');
    await tester.tap(find.widgetWithText(FilledButton, 'Descriptografar'));
    await tester.pumpAndSettle();

    expect(controller.document.toPlainText(), contains('segredo'));
    expect(controller.document.toPlainText(), isNot(contains('\uFFFC')));
    expect(find.text('segredo'), findsNothing);
  });

  testWidgets('decrypts a snippet through the dialog', (tester) async {
    final crypto = _FakeSnippetCrypto();
    final payload = await crypto.encrypt(
      text: 'segredo',
      password: 'senha-teste-123',
    );

    await _pumpDialogHost(
      tester,
      (context) => TextButton(
        onPressed: () =>
            showDecryptSnippetDialog(context, payload, crypto: crypto),
        child: const Text('decrypt'),
      ),
    );
    await tester.tap(find.text('decrypt'));
    await tester.pumpAndSettle();

    await tester.enterText(find.byType(TextField), 'senha-teste-123');
    await tester.tap(find.widgetWithText(FilledButton, 'Descriptografar'));
    await tester.pumpAndSettle();

    expect(find.text('segredo'), findsOneWidget);
    expect(find.text('Concluir'), findsOneWidget);
  });

  testWidgets('shows an error for a wrong snippet password', (tester) async {
    final crypto = _FakeSnippetCrypto();
    final payload = await crypto.encrypt(
      text: 'segredo',
      password: 'senha-teste-123',
    );

    await _pumpDialogHost(
      tester,
      (context) => TextButton(
        onPressed: () =>
            showDecryptSnippetDialog(context, payload, crypto: crypto),
        child: const Text('decrypt'),
      ),
    );
    await tester.tap(find.text('decrypt'));
    await tester.pumpAndSettle();

    await tester.enterText(find.byType(TextField), 'senha-errada-123');
    await tester.tap(find.widgetWithText(FilledButton, 'Descriptografar'));
    await tester.pumpAndSettle();

    expect(find.text('segredo'), findsNothing);
    expect(
      find.text(
        AppStrings.tr('Senha incorreta ou texto criptografado corrompido.'),
      ),
      findsOneWidget,
    );
  });
}
