import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter_localizations/flutter_localizations.dart';
import 'package:flutter_quill/flutter_quill.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:forevernote/core/app_theme.dart';
import 'package:forevernote/features/notes/safe_image_embed.dart';
import 'package:forevernote/l10n/app_strings.dart';

void main() {
  setUp(() => AppStrings.updateLocale(const Locale('pt', 'BR')));
  tearDown(() => AppStrings.updateLocale(const Locale('en', 'US')));

  testWidgets('blocks remote images until the explicit download succeeds', (
    tester,
  ) async {
    const remote = 'https://tracker.example/pixel.png';
    const png =
        'data:image/png;base64,iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAYAAAAfFcSJAAAADUlEQVR42mP8z8BQDwAEhQGAhKmMIQAAAABJRU5ErkJggg==';
    const heic =
        'data:image/heic;base64,iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAYAAAAfFcSJAAAADUlEQVR42mP8z8BQDwAEhQGAhKmMIQAAAABJRU5ErkJggg==';
    final document = Document.fromJson([
      {
        'insert': {'image': remote},
      },
      {'insert': '\n'},
      {
        'insert': {'image': 'file:///etc/passwd'},
      },
      {'insert': '\n'},
      {
        'insert': {'image': png},
      },
      {'insert': '\n'},
      {
        'insert': {'image': heic},
      },
      {'insert': '\n'},
    ]);
    final controller = QuillController(
      document: document,
      selection: const TextSelection.collapsed(offset: 0),
    );
    addTearDown(controller.dispose);
    var downloadCalls = 0;

    await tester.pumpWidget(
      MaterialApp(
        theme: AppTheme.light(),
        locale: const Locale('pt', 'BR'),
        supportedLocales: const [Locale('pt', 'BR')],
        localizationsDelegates: const [
          GlobalMaterialLocalizations.delegate,
          GlobalCupertinoLocalizations.delegate,
          GlobalWidgetsLocalizations.delegate,
          FlutterQuillLocalizations.delegate,
        ],
        home: Scaffold(
          body: QuillEditor.basic(
            controller: controller,
            config: QuillEditorConfig(
              embedBuilders: [
                SafeImageEmbedBuilder(
                  downloadImage: (source) async {
                    downloadCalls++;
                    expect(source, remote);
                    return png;
                  },
                ),
              ],
            ),
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();

    expect(find.text('Imagem externa bloqueada'), findsOneWidget);
    expect(find.text('Imagem local bloqueada'), findsOneWidget);
    expect(find.byType(Image), findsNWidgets(2));
    expect(
      tester
          .widgetList<Image>(find.byType(Image))
          .every(
            (image) => image.image is MemoryImage || image.image is ResizeImage,
          ),
      isTrue,
    );
    expect(downloadCalls, 0);

    await tester.tap(find.byKey(const ValueKey('blocked-image-download')));
    await tester.pumpAndSettle();

    expect(downloadCalls, 1);
    final serialized = jsonEncode(controller.document.toDelta().toJson());
    expect(serialized, isNot(contains(remote)));
    expect(serialized, contains(png));
    final images = tester.widgetList<Image>(find.byType(Image));
    expect(images.length, 3);
    expect(
      images.every(
        (image) => image.image is MemoryImage || image.image is ResizeImage,
      ),
      isTrue,
    );

    await tester.runAsync(
      () => Future<void>.delayed(const Duration(milliseconds: 100)),
    );
    await tester.pump();
    await tester.tap(find.byKey(const ValueKey('inline-image-open')).first);
    await tester.pump();
    expect(find.byKey(const ValueKey('image-viewer-dialog')), findsOneWidget);
    expect(find.byKey(const ValueKey('image-viewer')), findsOneWidget);
    await tester.pump(const Duration(milliseconds: 400));
  });
}
