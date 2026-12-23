/// Shared URL safety policy for user-pasted remote URLs (web clipper,
/// external image download).
///
/// Only https URLs are allowed (http only for loopback development), and
/// literal private/reserved IP hosts are always rejected so a shared link
/// cannot make the app probe intranet services. Hostnames that resolve to
/// private addresses are not blocked (no DNS pre-resolution).
///
/// Numeric host parsing follows the common inet_aton forms (decimal, octal,
/// hex, shortened IPv4) and full IPv6 parsing (including expanded loopback
/// and IPv4-mapped addresses) so non-canonical spellings cannot bypass the
/// private/reserved checks.
class UrlPolicy {
  const UrlPolicy._();

  static bool isAllowedRemoteUri(Uri uri) {
    if (uri.host.isEmpty) {
      return false;
    }
    final host = uri.host.toLowerCase();
    final loopback = isLoopbackHost(host);
    if (uri.scheme == 'https') {
      return loopback || !isPrivateOrReservedHost(host);
    }
    if (uri.scheme == 'http') {
      return loopback;
    }
    return false;
  }

  static bool isLoopbackHost(String host) {
    var normalized = host.toLowerCase();
    if (normalized.endsWith('.') && normalized.length > 1) {
      normalized = normalized.substring(0, normalized.length - 1);
    }
    if (normalized == 'localhost') {
      return true;
    }
    final ipv4 = parseIpv4(normalized);
    if (ipv4 != null) {
      return ipv4[0] == 127;
    }
    final ipv6 = parseIpv6(normalized);
    if (ipv6 != null) {
      return _isLoopbackIpv6(ipv6);
    }
    return false;
  }

  static bool isPrivateOrReservedHost(String host) {
    var normalized = host.toLowerCase();
    if (normalized.endsWith('.') && normalized.length > 1) {
      normalized = normalized.substring(0, normalized.length - 1);
    }
    final ipv4 = parseIpv4(normalized);
    if (ipv4 != null) {
      return _isPrivateOrReservedIpv4(ipv4);
    }
    if (normalized.contains(':')) {
      final ipv6 = parseIpv6(normalized);
      if (ipv6 == null) {
        // A colon host that is not a valid IPv6 literal must never pass as a
        // public hostname.
        return true;
      }
      return _isPrivateOrReservedIpv6(ipv6);
    }
    // Numeric-looking host that did not parse as IPv4 (for example an
    // out-of-range octet) is never a legitimate public hostname.
    if (_numericHostPattern.hasMatch(normalized)) {
      return parseIpv4(normalized) == null;
    }
    return false;
  }

  static final RegExp _numericHostPattern = RegExp(
    r'^(0x[0-9a-f]+|\d+)(\.(0x[0-9a-f]+|\d+))*\.?$',
    caseSensitive: false,
  );

  static bool _isPrivateOrReservedIpv4(List<int> octets) {
    final a = octets[0];
    final b = octets[1];
    return a == 0 ||
        a == 10 ||
        a == 127 ||
        (a == 100 && b >= 64 && b <= 127) ||
        (a == 169 && b == 254) ||
        (a == 172 && b >= 16 && b <= 31) ||
        (a == 192 && b == 168) ||
        (a == 192 && b == 0) ||
        (a == 198 && (b == 18 || b == 19)) ||
        (a == 198 && b == 51) ||
        (a == 203 && b == 0) ||
        a >= 224;
  }

  static bool _isLoopbackIpv6(List<int> bytes) {
    for (var i = 0; i < 15; i++) {
      if (bytes[i] != 0) {
        return _isIpv4MappedPrefix(bytes) &&
            _isLoopbackIpv4Bytes(bytes.sublist(12, 16));
      }
    }
    return bytes[15] == 1;
  }

  static bool _isLoopbackIpv4Bytes(List<int> bytes) => bytes[0] == 127;

  static bool _isIpv4MappedPrefix(List<int> bytes) {
    for (var i = 0; i < 10; i++) {
      if (bytes[i] != 0) {
        return false;
      }
    }
    return bytes[10] == 0xff && bytes[11] == 0xff;
  }

  static bool _isPrivateOrReservedIpv6(List<int> bytes) {
    var allZero = true;
    for (final byte in bytes) {
      if (byte != 0) {
        allZero = false;
        break;
      }
    }
    if (allZero) {
      return true;
    }
    if (_isLoopbackIpv6(bytes)) {
      return true;
    }
    if (_isIpv4MappedPrefix(bytes)) {
      return _isPrivateOrReservedIpv4(bytes.sublist(12, 16));
    }
    // IPv4-compatible embedded IPv4 (::a.b.c.d): classify the embedded IPv4.
    var compatiblePrefixZero = true;
    for (var i = 0; i < 12; i++) {
      if (bytes[i] != 0) {
        compatiblePrefixZero = false;
        break;
      }
    }
    if (compatiblePrefixZero && bytes.sublist(12, 16).any((b) => b != 0)) {
      return _isPrivateOrReservedIpv4(bytes.sublist(12, 16));
    }
    final first = bytes[0];
    final second = bytes[1];
    // Unique local fc00::/7, link-local fe80::/10, site-local fec0::/10,
    // multicast ff00::/8, documentation 2001:db8::/32.
    if ((first & 0xfe) == 0xfc) {
      return true;
    }
    if (first == 0xfe && (second & 0xc0) == 0x80) {
      return true;
    }
    if (first == 0xfe && (second & 0xc0) == 0xc0) {
      return true;
    }
    if (first == 0xff) {
      return true;
    }
    if (first == 0x20 &&
        second == 0x01 &&
        bytes[2] == 0x0d &&
        bytes[3] == 0xb8) {
      return true;
    }
    // NAT64 well-known prefix 64:ff9b::/96 and local-use 64:ff9b:1::/48.
    if (first == 0x00 &&
        second == 0x64 &&
        bytes[2] == 0xff &&
        bytes[3] == 0x9b) {
      return true;
    }
    // 6to4 (2002::/16) and Teredo (2001:0000::/32).
    if (first == 0x20 && second == 0x02) {
      return true;
    }
    if (first == 0x20 &&
        second == 0x01 &&
        bytes[2] == 0x00 &&
        bytes[3] == 0x00) {
      return true;
    }
    // Discard-Only Address Block (100::/64).
    if (first == 0x01 &&
        second == 0x00 &&
        bytes[2] == 0x00 &&
        bytes[3] == 0x00 &&
        bytes[4] == 0x00 &&
        bytes[5] == 0x00 &&
        bytes[6] == 0x00 &&
        bytes[7] == 0x00) {
      return true;
    }
    return false;
  }

  static List<int>? parseIpv6(String host) {
    var value = host;
    if (value.startsWith('[') && value.endsWith(']')) {
      value = value.substring(1, value.length - 1);
    }
    final zone = value.indexOf('%');
    if (zone >= 0) {
      value = value.substring(0, zone);
    }
    if (value.length < 2 || !value.contains(':')) {
      return null;
    }
    try {
      return Uri.parseIPv6Address(value);
    } on FormatException {
      return null;
    }
  }

  /// Parses IPv4 literals in decimal, octal, hexadecimal and shortened
  /// inet_aton forms (for example `127.1`, `0177.0.0.1`, `0x7f000001`).
  static List<int>? parseIpv4(String host) {
    var normalized = host;
    if (normalized.endsWith('.') && normalized.length > 1) {
      normalized = normalized.substring(0, normalized.length - 1);
    }
    if (normalized.isEmpty) {
      return null;
    }
    if (_numericHostPattern.matchAsPrefix(normalized)?.end !=
        normalized.length) {
      return null;
    }
    final parts = normalized.split('.');
    if (parts.isEmpty || parts.length > 4) {
      return null;
    }
    final values = <int>[];
    for (final part in parts) {
      final parsed = _parseIpv4Part(part);
      if (parsed == null) {
        return null;
      }
      values.add(parsed);
    }
    int value;
    switch (values.length) {
      case 1:
        if (values[0] > 0xFFFFFFFF) {
          return null;
        }
        value = values[0];
      case 2:
        if (values[0] > 0xFF || values[1] > 0xFFFFFF) {
          return null;
        }
        value = (values[0] << 24) | values[1];
      case 3:
        if (values[0] > 0xFF || values[1] > 0xFF || values[2] > 0xFFFF) {
          return null;
        }
        value = (values[0] << 24) | (values[1] << 16) | values[2];
      case 4:
        if (values.any((part) => part > 0xFF)) {
          return null;
        }
        value =
            (values[0] << 24) |
            (values[1] << 16) |
            (values[2] << 8) |
            values[3];
      default:
        return null;
    }
    return [
      (value >> 24) & 0xFF,
      (value >> 16) & 0xFF,
      (value >> 8) & 0xFF,
      value & 0xFF,
    ];
  }

  static int? _parseIpv4Part(String part) {
    if (part.isEmpty) {
      return null;
    }
    var digits = part;
    var radix = 10;
    if (part.startsWith('0x') || part.startsWith('0X')) {
      digits = part.substring(2);
      radix = 16;
      if (digits.isEmpty) {
        return null;
      }
    } else if (part.length > 1 && part.startsWith('0')) {
      digits = part.substring(1);
      radix = 8;
      if (digits.isEmpty) {
        return null;
      }
    }
    if (radix == 8 && digits.contains(RegExp(r'[89]'))) {
      return null;
    }
    return int.tryParse(digits, radix: radix);
  }
}
