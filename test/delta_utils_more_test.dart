import 'dart:convert';
import 'dart:ui' show Locale;

import 'package:flutter_test/flutter_test.dart';
import 'package:forevernote/core/delta_utils.dart';
import 'package:forevernote/l10n/app_strings.dart';

void main() {
  setUp(() => AppStrings.updateLocale(const Locale('pt', 'BR')));
  tearDown(() => AppStrings.updateLocale(const Locale('en', 'US')));

  const tinyPng =
      'data:image/png;base64,iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAYAAAAfFcSJAAAADUlEQVR42mP8z8BQDwAEhQGAhKmMIQAAAABJRU5ErkJggg==';

  test('dehydrateInlineImages canonicalizes image embeds idempotently', () {
    final content = jsonEncode([
      {'insert': 'texto'},
      {
        'insert': {'image': tinyPng},
      },
      {'insert': '\n'},
    ]);
    final dehydrated = dehydrateInlineImages(content);
    final hash = inlineImageHash(tinyPng);
    expect(dehydrated, contains('fnmedia:$hash'));
    expect(dehydrated, isNot(contains('data:image')));
    expect(dehydrateInlineImages(dehydrated), dehydrated);
    expect(dehydrateInlineImages('not json'), 'not json');
    expect(dehydrateInlineImages(jsonEncode({'a': 1})), '{"a":1}');
    expect(
      dehydrateInlineImages(
        jsonEncode([
          {
            'insert': {'image': 'https://example.com/a.png'},
          },
        ]),
      ),
      contains('https://example.com/a.png'),
    );
  });

  test('media reference helpers tolerate malformed inputs', () {
    expect(mediaReferenceHash(null), isNull);
    expect(mediaReferenceHash('data:image/png;base64,x'), isNull);
    expect(mediaReferenceHash('fnmedia:'), isNull);
    expect(mediaReferenceHash('fnmedia:abc'), 'abc');
    expect(mediaReferenceHashesInContent('not json'), isEmpty);
    expect(
      mediaReferenceHashesInContent(
        jsonEncode([
          {
            'insert': {'image': 'fnmedia:one'},
          },
          {'insert': 'text'},
        ]),
      ),
      {'one'},
    );
    expect(
      replaceMediaReferenceHashes(
        jsonEncode([
          {
            'insert': {'image': 'fnmedia:old'},
          },
        ]),
        {'old': 'new'},
      ),
      contains('fnmedia:new'),
    );
    expect(replaceMediaReferenceHashes('not json', {'old': 'new'}), 'not json');
    expect(hydrateMediaReferences('not json', {'a': tinyPng}), 'not json');
    expect(
      hydrateMediaReferences(
        jsonEncode([
          {
            'insert': {'image': 'fnmedia:a'},
          },
        ]),
        const {},
      ),
      contains('fnmedia:a'),
    );
    final map = inlineImageDataUrisByHash(
      jsonEncode([
        {
          'insert': {'image': tinyPng},
        },
        {
          'insert': {'image': 'fnmedia:abc'},
        },
      ]),
    );
    expect(map[inlineImageHash(tinyPng)], tinyPng);
    expect(map['abc'], 'fnmedia:abc');
    expect(inlineImageDataUri('bad', 'none'), isNull);
    expect(canonicalImageDataUri('http://x'), isNull);
  });

  test('plainTextFromDeltaJson handles embeds and malformed content', () {
    expect(plainTextFromDeltaJson('not json'), '');
    expect(plainTextFromDeltaJson('{}'), '');
    final text = plainTextFromDeltaJson(
      jsonEncode([
        {'insert': 'Olá '},
        {
          'insert': {'encrypted_text': {}},
        },
        {
          'insert': {'youtube': 'abcdefghijk'},
        },
        {
          'insert': {'pdf_attachment': 'a'},
        },
        {
          'insert': {'attachment': 'b'},
        },
        {'insert': 'fim'},
      ]),
    );
    expect(text, contains('Olá'));
    expect(text, contains('https://youtu.be/abcdefghijk'));
    expect(text, contains('[PDF anexado]'));
    expect(text, contains('[anexo]'));
    expect(text, contains('fim'));
    expect(text, isNot(contains('\uFEFF')));
  });

  test(
    'sanitizeDeltaLinks strips unsafe links and validates allowed schemes',
    () {
      expect(isAllowedLinkUrl('https://example.com'), isTrue);
      expect(isAllowedLinkUrl('http://example.com'), isTrue);
      expect(isAllowedLinkUrl('mailto:a@b.com'), isTrue);
      expect(isAllowedLinkUrl('forevernote://note/1'), isTrue);
      expect(isAllowedLinkUrl('javascript:alert(1)'), isFalse);
      expect(isAllowedLinkUrl('data:text/html,x'), isFalse);
      expect(isAllowedLinkUrl('not a url'), isFalse);

      final sanitized = sanitizeDeltaLinks(
        jsonEncode([
          {
            'insert': 'link',
            'attributes': {'link': 'javascript:alert(1)', 'bold': true},
          },
          {'insert': '\n'},
        ]),
      );
      expect(sanitized, isNot(contains('javascript:')));
      expect(sanitized, contains('bold'));
      expect(sanitizeDeltaLinks('not json'), 'not json');
      expect(sanitizeDeltaLinks('{}'), '{}');
    },
  );

  test('attachment embed helpers handle invalid content', () {
    final delta = jsonEncode([
      {
        'insert': {pdfAttachmentEmbedType: 'pdf-1'},
      },
      {
        'insert': {attachmentEmbedType: 'att-1'},
      },
    ]);
    expect(deltaContainsAttachment(delta, 'pdf-1'), isTrue);
    expect(deltaContainsPdfAttachment(delta, 'pdf-1'), isTrue);
    expect(deltaContainsPdfAttachment(delta, 'att-1'), isFalse);
    expect(deltaContainsAttachment('not json', 'x'), isFalse);
    expect(deltaContainsAttachment('[]', 'x'), isFalse);
  });

  test('deltaJsonForExport blocks external/local image embeds and strips internal links', () {
    final delta = jsonEncode([
      {
        'insert': 'Nota interna',
        'attributes': {'link': 'forevernote://note/42', 'bold': true},
      },
      {
        'insert': {'image': 'https://evil.example/tracker.png'},
      },
      {
        'insert': {'image': 'file:///etc/passwd'},
      },
      {
        'insert': {'image': tinyPng},
      },
      {'insert': '\n'},
    ]);
    final exported = deltaJsonForExport(delta);
    expect(exported, isNot(contains('forevernote://note/42')));
    expect(exported, contains('bold'));
    expect(exported, isNot(contains('evil.example')));
    expect(exported, isNot(contains('file:///etc/passwd')));
    expect(exported, contains(tinyPng));
  });

  test('deltaJsonForExport blocks external/local image embeds and strips internal links', () {
    final delta = jsonEncode([
      {
        'insert': 'Nota interna',
        'attributes': {'link': 'forevernote://note/42', 'bold': true},
      },
      {
        'insert': {'image': 'https://evil.example/tracker.png'},
      },
      {
        'insert': {'image': 'file:///etc/passwd'},
      },
      {
        'insert': {'image': tinyPng},
      },
      {'insert': '\n'},
    ]);
    final exported = deltaJsonForExport(delta);
    expect(exported, isNot(contains('forevernote://note/42')));
    expect(exported, contains('bold'));
    expect(exported, isNot(contains('evil.example')));
    expect(exported, isNot(contains('file:///etc/passwd')));
    expect(exported, contains(tinyPng));
  });
}
