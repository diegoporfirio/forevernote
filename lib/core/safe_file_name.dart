import 'text_truncation.dart';

/// Returns a file name that is safe to hand to a file saver, a share sheet
/// or a folder join.
///
/// Attachment names can come from untrusted sources (a forged `.fnec`
/// backup, an `.enex` import, a remote sync payload), so path separators,
/// traversal segments and characters that are illegal on common
/// filesystems are stripped before the name leaves the vault. The result
/// never contains `/` or `\`, never is `.`/`..`, and is capped at 120
/// characters while preserving the extension.
String safeAttachmentFileName(String name, {String fallback = 'arquivo'}) {
  var base = name.trim().replaceAll('\\', '/').split('/').last.trim();
  base = base.replaceAll(RegExp(r'[\u0000-\u001F\u007F:*?"<>|]'), '_');
  // Leading dots would make hidden files (or `.`/`..` traversal remnants);
  // trailing dots/spaces are stripped by Windows and must not be relied on.
  base = base.replaceFirst(RegExp(r'^\.+'), '');
  base = base.replaceFirst(RegExp(r'[\s.]+$'), '');
  if (base.isEmpty) {
    return fallback;
  }
  const maxLength = 120;
  if (base.length > maxLength) {
    final dot = base.lastIndexOf('.');
    final extension = dot > 0 && base.length - dot <= 11
        ? base.substring(dot)
        : '';
    final stem = extension.isEmpty ? base : base.substring(0, dot);
    base = truncateText(stem, maxLength - extension.length) + extension;
    base = base.replaceFirst(RegExp(r'[\s.]+$'), '');
    if (base.isEmpty) {
      return fallback;
    }
  }
  return base;
}
