@TestOn('browser')
library;

import 'package:flutter_test/flutter_test.dart';
import 'package:forevernote/services/backup/google_web_activation.dart';
import 'package:web/web.dart' as web;

void main() {
  test('listens for browser pointer and key activation until stopped', () {
    var calls = 0;
    final stop = listenForGoogleWebActivation(() => calls++);

    web.document.dispatchEvent(web.Event('pointerdown'));
    expect(calls, 1);
    web.document.dispatchEvent(web.Event('keydown'));
    expect(calls, 2);

    stop();
    web.document.dispatchEvent(web.Event('pointerdown'));
    web.document.dispatchEvent(web.Event('keydown'));
    expect(calls, 2);
  });
}
