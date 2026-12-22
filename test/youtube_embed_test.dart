import 'dart:convert';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_localizations/flutter_localizations.dart';
import 'package:flutter_quill/flutter_quill.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:forevernote/core/app_theme.dart';
import 'package:forevernote/core/delta_utils.dart';
import 'package:forevernote/features/notes/youtube_embed.dart';

void main() {
  test('extracts ids from YouTube URL formats', () {
    expect(
      youtubeVideoId('https://www.youtube.com/watch?v=dQw4w9WgXcQ'),
      'dQw4w9WgXcQ',
    );
    expect(youtubeVideoId('https://youtu.be/dQw4w9WgXcQ?t=10'), 'dQw4w9WgXcQ');
    expect(
      youtubeVideoId('https://youtube.com/shorts/dQw4w9WgXcQ'),
      'dQw4w9WgXcQ',
    );
    expect(
      youtubeVideoId('https://www.youtube.com/embed/dQw4w9WgXcQ'),
      'dQw4w9WgXcQ',
    );
    expect(
      youtubeVideoId('https://music.youtube.com/watch?v=dQw4w9WgXcQ'),
      'dQw4w9WgXcQ',
    );
    expect(youtubeVideoId('dQw4w9WgXcQ'), 'dQw4w9WgXcQ');
    expect(youtubeVideoId('https://example.com/watch?v=dQw4w9WgXcQ'), isNull);
    expect(youtubeVideoId('https://youtu.be/curto'), isNull);
    expect(youtubeVideoId('não é um link'), isNull);
  });

  test('converts a YouTube embed to a plain link for search/export', () {
    final document = Document.fromJson([
      {'insert': 'antes '},
      {
        'insert': {youtubeEmbedType: 'dQw4w9WgXcQ'},
      },
      {'insert': ' depois\n'},
    ]);
    final serialized = jsonEncode(document.toDelta().toJson());
    expect(
      plainTextFromDeltaJson(serialized),
      contains('https://youtu.be/dQw4w9WgXcQ'),
    );
    expect(
      deltaJsonForExport(serialized),
      contains('https://youtu.be/dQw4w9WgXcQ'),
    );
  });

  test('uses a local placeholder instead of loading YouTube thumbnails', () {
    final source = File('lib/features/notes/youtube_embed.dart')
        .readAsStringSync();
    expect(source, isNot(contains('i.ytimg.com')));
    expect(source, isNot(contains('Image.network')));
    expect(source, isNot(contains('NetworkImage')));
    expect(source, contains('Icons.smart_display_outlined'));
  });

  test('web player uses a direct CSP-compatible iframe without srcdoc', () {
    final source = File('lib/features/notes/youtube_player_view_web.dart')
        .readAsStringSync();
    expect(source, contains('HTMLIFrameElement'));
    expect(source, contains('youtube-nocookie.com/embed/'));
    expect(source, isNot(contains("setAttribute('srcdoc'")));
    expect(source, isNot(contains('iframe_api')));
    final shell = File('lib/features/notes/youtube_embed.dart')
        .readAsStringSync();
    expect(shell, isNot(contains('youtube_player_iframe')));
  });

  testWidgets('inserts a YouTube embed through the dialog', (tester) async {
    final controller = QuillController.basic();
    await tester.pumpWidget(
      MaterialApp(
        theme: AppTheme.light(),
        locale: const Locale('pt', 'BR'),
        supportedLocales: const [Locale('pt', 'BR'), Locale('en')],
        localizationsDelegates: const [
          GlobalMaterialLocalizations.delegate,
          GlobalWidgetsLocalizations.delegate,
          GlobalCupertinoLocalizations.delegate,
        ],
        home: Scaffold(
          body: Builder(
            builder: (context) => TextButton(
              onPressed: () => showInsertYoutubeDialog(context, controller),
              child: const Text('youtube'),
            ),
          ),
        ),
      ),
    );
    await tester.tap(find.text('youtube'));
    await tester.pumpAndSettle();
    await tester.enterText(
      find.byType(TextFormField),
      'https://www.youtube.com/watch?v=dQw4w9WgXcQ',
    );
    await tester.tap(find.widgetWithText(FilledButton, 'Inserir'));
    await tester.pumpAndSettle();

    final serialized = jsonEncode(controller.document.toDelta().toJson());
    expect(serialized, contains(youtubeEmbedType));
    expect(serialized, contains('dQw4w9WgXcQ'));
  });

  testWidgets('rejects an invalid YouTube link', (tester) async {
    final controller = QuillController.basic();
    await tester.pumpWidget(
      MaterialApp(
        theme: AppTheme.light(),
        locale: const Locale('pt', 'BR'),
        supportedLocales: const [Locale('pt', 'BR'), Locale('en')],
        localizationsDelegates: const [
          GlobalMaterialLocalizations.delegate,
          GlobalWidgetsLocalizations.delegate,
          GlobalCupertinoLocalizations.delegate,
        ],
        home: Scaffold(
          body: Builder(
            builder: (context) => TextButton(
              onPressed: () => showInsertYoutubeDialog(context, controller),
              child: const Text('youtube'),
            ),
          ),
        ),
      ),
    );
    await tester.tap(find.text('youtube'));
    await tester.pumpAndSettle();
    await tester.enterText(find.byType(TextFormField), 'https://example.com');
    await tester.tap(find.widgetWithText(FilledButton, 'Inserir'));
    await tester.pumpAndSettle();

    expect(
      jsonEncode(controller.document.toDelta().toJson()),
      isNot(contains(youtubeEmbedType)),
    );
    expect(find.text('Link do YouTube inválido.'), findsOneWidget);
  });

  testWidgets('refuses to open a player for a malformed stored video id', (
    tester,
  ) async {
    await tester.pumpWidget(
      MaterialApp(
        theme: AppTheme.light(),
        locale: const Locale('pt', 'BR'),
        supportedLocales: const [Locale('pt', 'BR'), Locale('en')],
        localizationsDelegates: const [
          GlobalMaterialLocalizations.delegate,
          GlobalWidgetsLocalizations.delegate,
          GlobalCupertinoLocalizations.delegate,
        ],
        home: Scaffold(
          body: Builder(
            builder: (context) => TextButton(
              onPressed: () =>
                  showYoutubePlayerDialog(context, 'abc&autoplay=1'),
              child: const Text('abrir'),
            ),
          ),
        ),
      ),
    );
    await tester.tap(find.text('abrir'));
    await tester.pumpAndSettle();

    expect(find.byType(Dialog), findsNothing);
    expect(find.text('Link do YouTube inválido.'), findsOneWidget);
  });
}
