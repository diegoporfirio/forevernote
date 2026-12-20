/// Shared URL safety policy for user-pasted remote URLs (web clipper,
/// external image download).
///
/// Only https URLs are allowed (http only for loopback development), and
/// literal private/reserved IP hosts are always rejected so a shared link
/// cannot make the app probe intranet services. Hostnames that resolve to
/// private addresses are not blocked (no DNS pre-resolution).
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
    if (host == 'localhost' || host == '::1') {
      return true;
    }
    final ipv4 = parseIpv4(host);
    return ipv4 != null && ipv4[0] == 127;
  }

  static bool isPrivateOrReservedHost(String host) {
    final ipv4 = parseIpv4(host);
    if (ipv4 != null) {
      final a = ipv4[0];
      final b = ipv4[1];
      return a == 0 ||
          a == 10 ||
          (a == 100 && b >= 64 && b <= 127) ||
          (a == 169 && b == 254) ||
          (a == 172 && b >= 16 && b <= 31) ||
          (a == 192 && b == 168) ||
          (a == 198 && (b == 18 || b == 19)) ||
          a >= 224;
    }
    // IPv6 literals (Uri.host strips the brackets): unspecified, unique
    // local (fc00::/7), link-local (fe80::/10), multicast (ff00::/8).
    if (host == '::') {
      return true;
    }
    final firstHextet = host.split(':').first;
    final value = int.tryParse(firstHextet, radix: 16);
    if (value == null) {
      return false;
    }
    return (value & 0xfe00) == 0xfc00 || // fc00::/7
        (value & 0xffc0) == 0xfe80 || // fe80::/10
        (value & 0xff00) == 0xff00; // ff00::/8
  }

  static List<int>? parseIpv4(String host) {
    final match = RegExp(r'^(\d{1,3})\.(\d{1,3})\.(\d{1,3})\.(\d{1,3})$')
        .firstMatch(host);
    if (match == null) {
      return null;
    }
    final octets = [for (var i = 1; i <= 4; i++) int.parse(match.group(i)!)];
    if (octets.any((octet) => octet > 255)) {
      return null;
    }
    return octets;
  }
}
