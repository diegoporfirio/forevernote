import 'package:flutter_test/flutter_test.dart';
import 'package:forevernote/data/cipher_pragmas.dart';

void main() {
  test('web database open tries pinned parameters before legacy defaults', () {
    expect(webCipherOpenPragmas, hasLength(2));
    expect(webCipherOpenPragmas.first, pinnedCipherPragmas);
    // Vaults created on the web before the parameters were pinned (0.22.9
    // and earlier) used SQLite3MultipleCiphers compile-time defaults, which
    // means no explicit pragmas before PRAGMA key.
    expect(webCipherOpenPragmas.last, isEmpty);
  });

  test('pinned pragmas keep the SQLCipher 4 compatibility settings', () {
    final executed = <String>[];
    applyPinnedCipherPragmas(executed.add);
    expect(executed, pinnedCipherPragmas);
    expect(executed, contains('PRAGMA cipher_compatibility = 4;'));
    expect(executed, contains('PRAGMA kdf_iter = 256000;'));
  });

  test(
    'falls back to legacy defaults when pinned parameters cannot open',
    () async {
      final attempted = <List<String>>[];
      final opened = await openWithWebCipherFallback<String>((pragmas) async {
        attempted.add(pragmas);
        if (pragmas.isNotEmpty) {
          throw StateError('file is not a database');
        }
        return 'legacy';
      });

      expect(opened, 'legacy');
      expect(attempted, hasLength(2));
      expect(attempted.first, pinnedCipherPragmas);
      expect(attempted.last, isEmpty);
    },
  );

  test(
    'does not try the legacy defaults when pinned parameters open',
    () async {
      final attempted = <List<String>>[];
      final opened = await openWithWebCipherFallback<String>((pragmas) async {
        attempted.add(pragmas);
        return 'pinned';
      });

      expect(opened, 'pinned');
      expect(attempted, hasLength(1));
      expect(attempted.single, pinnedCipherPragmas);
    },
  );

  test('rethrows the last error when no cipher configuration opens', () async {
    final attempted = <List<String>>[];
    await expectLater(
      openWithWebCipherFallback<String>((pragmas) async {
        attempted.add(pragmas);
        throw StateError('wrong key');
      }),
      throwsA(
        isA<StateError>().having(
          (error) => error.message,
          'message',
          'wrong key',
        ),
      ),
    );
    expect(attempted, hasLength(2));
    expect(attempted.last, isEmpty);
  });
}
