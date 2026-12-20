import 'package:flutter_test/flutter_test.dart';
import 'package:forevernote/core/safe_file_name.dart';

void main() {
  group('safeAttachmentFileName', () {
    test('strips POSIX traversal to the base name', () {
      expect(safeAttachmentFileName('../../etc/passwd'), 'passwd');
    });

    test('strips Windows directories', () {
      expect(safeAttachmentFileName(r'C:\Users\x\foto.jpg'), 'foto.jpg');
    });

    test('a bare parent reference falls back', () {
      expect(safeAttachmentFileName('..'), 'arquivo');
    });

    test('leading dots are removed', () {
      expect(safeAttachmentFileName('.hidden'), 'hidden');
    });

    test('a trailing dot is removed', () {
      expect(safeAttachmentFileName('foto.'), 'foto');
    });

    test('surrounding whitespace is trimmed', () {
      expect(
        safeAttachmentFileName('  nome com espaços.png '),
        'nome com espaços.png',
      );
    });

    test('illegal characters become underscores', () {
      expect(safeAttachmentFileName('a:b*c?.png'), 'a_b_c_.png');
    });

    test('a trailing separator with no base name falls back', () {
      expect(safeAttachmentFileName('a/b/'), 'arquivo');
    });

    test('an empty name falls back', () {
      expect(safeAttachmentFileName(''), 'arquivo');
    });

    test('a custom fallback is honored', () {
      expect(safeAttachmentFileName('..', fallback: 'sem-nome'), 'sem-nome');
      expect(safeAttachmentFileName('', fallback: 'sem-nome'), 'sem-nome');
    });

    test('a long name keeps its extension within 120 characters', () {
      final result = safeAttachmentFileName('${'a' * 196}.png');

      expect(result.length, 120);
      expect(result, endsWith('.png'));
      expect(result, '${'a' * 116}.png');
    });

    test('a long name without an extension is capped at 120 characters', () {
      final result = safeAttachmentFileName('a' * 200);

      expect(result.length, lessThanOrEqualTo(120));
      expect(result, 'a' * 120);
    });

    test('an ordinary safe name is unchanged', () {
      expect(safeAttachmentFileName('recibo.pdf'), 'recibo.pdf');
    });
  });
}
