import 'package:flutter_test/flutter_test.dart';
import 'package:forevernote/security/password_policy.dart';

void main() {
  const minMessage = 'Use uma senha com pelo menos 12 caracteres.';

  String? validate(String password) => PasswordPolicy.validateNewPassword(
    password,
    minLengthMessage: minMessage,
  );

  test('accepts a normal strong password', () {
    expect(validate('senha-segura-1'), isNull);
    expect(validate('correct horse battery staple'), isNull);
  });

  test('rejects passwords shorter than 12 trimmed characters', () {
    expect(validate('curta'), contains('12'));
    expect(validate('senha-1234'), contains('12'));
    // Spaces do not count towards the minimum length.
    expect(validate('   abcdefgh   '), contains('12'));
    expect(validate('            a'), contains('12'));
  });

  test('rejects passwords over 256 characters', () {
    expect(validate('a' * 257), contains('256'));
    expect(validate('a' * 256), isNull);
  });

  test('rejects extremely common passwords, case-insensitively', () {
    expect(
      validate('password1234'),
      anyOf(contains('comum'), contains('common')),
    );
    expect(
      validate('Password1234'),
      anyOf(contains('comum'), contains('common')),
    );
    expect(
      validate('123456789012'),
      anyOf(contains('comum'), contains('common')),
    );
    expect(
      validate('  qwertyuiop12  '),
      anyOf(contains('comum'), contains('common')),
    );
  });

  test('isAcceptable mirrors validateNewPassword', () {
    expect(
      PasswordPolicy.isAcceptable(
        'senha-segura-1',
        minLengthMessage: minMessage,
      ),
      isTrue,
    );
    expect(
      PasswordPolicy.isAcceptable('password1234', minLengthMessage: minMessage),
      isFalse,
    );
  });
}
