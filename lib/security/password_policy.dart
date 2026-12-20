import '../l10n/app_strings.dart';

/// Password policy for *new* secrets (vault creation, password change,
/// encrypted snippets). Unlocking existing secrets keeps accepting any
/// password so legacy vaults keep working.
///
/// The length check uses the trimmed password (so a password of spaces
/// plus a few characters does not pass), while the secret actually used
/// for derivation remains the raw string the user typed — the same
/// string is presented again at unlock time.
class PasswordPolicy {
  const PasswordPolicy._();

  static const int minimumLength = 12;
  static const int maximumLength = 256;

  /// Extremely common passwords that satisfy the length rule but are
  /// the first guesses in offline attacks. Exact match after trimming
  /// and lower-casing.
  static const Set<String> _commonPasswords = {
    'aaaaaaaaaaaa',
    'aaaaaaaaaaaaa',
    'abc123abc123',
    'abcdefghijkl',
    'admin1234567',
    'changeme1234',
    'charlie12345',
    'donald123456',
    'dragon123456',
    'football1234',
    'freedom12345',
    'hunter1234567',
    'iloveyou1234',
    'killer123456',
    'letmein12345',
    'master123456',
    'monkey123456',
    'p@ssw0rd1234',
    'pass12345678',
    'password1234',
    'password12345',
    'princess1234',
    'qazwsxedc123',
    'qwerty123456',
    'qwertyuiop12',
    'root12345678',
    'sunshine1234',
    'superman1234',
    'trustno11234',
    'whatever1234',
    '111111111111',
    '1111111111111',
    '123123123123',
    '123456789012',
    '1234567890123',
    '123456789abc',
    '1q2w3e4r5t6y',
    'zxcvbnm12345',
  };

  /// Returns a localized error message when [password] violates the
  /// policy, or null when it is acceptable. [minLengthMessage] is used
  /// for the too-short case so callers can keep their existing wording.
  static String? validateNewPassword(
    String password, {
    required String minLengthMessage,
  }) {
    if (password.trim().length < minimumLength) {
      return AppStrings.tr(minLengthMessage);
    }
    if (password.length > maximumLength) {
      return AppStrings.tr('Use uma senha com no máximo 256 caracteres.');
    }
    if (_commonPasswords.contains(password.trim().toLowerCase())) {
      return AppStrings.tr(
        'Essa senha é muito comum e foi rejeitada. Escolha outra senha.',
      );
    }
    return null;
  }

  /// Whether [password] passes the policy (see [validateNewPassword]).
  static bool isAcceptable(
    String password, {
    required String minLengthMessage,
  }) =>
      validateNewPassword(password, minLengthMessage: minLengthMessage) == null;
}
