import 'package:flutter_test/flutter_test.dart';
import 'package:forevernote/core/url_policy.dart';

void main() {
  bool allowed(String url) => UrlPolicy.isAllowedRemoteUri(Uri.parse(url));

  test('blocks non-canonical private/reserved IPv4 spellings', () {
    for (final url in const [
      'https://10.0.0.1/',
      'https://10.0.0.1./',
      'https://10.1/',
      'https://012.0.0.1/',
      'https://0x0a000001/',
      'https://167772161/',
      'https://169.254.169.254/',
      'https://172.16.0.1/',
      'https://192.168.1.1/',
      'https://192.0.0.1/',
      'https://198.18.0.1/',
      'https://203.0.113.5/',
      'https://224.0.0.1/',
      'https://255.255.255.255/',
      'https://999.1.1.1/',
    ]) {
      expect(allowed(url), isFalse, reason: url);
    }
  });

  test('blocks non-canonical private/reserved IPv6 spellings', () {
    for (final url in const [
      'https://[fe80::1]/',
      'https://[fd00::1]/',
      'https://[ff02::1]/',
      'https://[::]/',
      'https://[::ffff:192.168.1.1]/',
      'https://[0:0:0:0:0:ffff:192.168.1.1]/',
      'https://[::ffff:10.0.0.1]/',
      'https://[::ffff:169.254.169.254]/',
      'https://[2001:db8::1]/',
    ]) {
      expect(allowed(url), isFalse, reason: url);
    }
    expect(UrlPolicy.isPrivateOrReservedHost('not-an-ip::1'), isTrue);
  });

  test('recognizes loopback canonical and alternate spellings', () {
    for (final host in const [
      'localhost',
      'localhost.',
      '127.0.0.1',
      '127.1',
      '0177.0.0.1',
      '2130706433',
      '::1',
      '0:0:0:0:0:0:0:1',
      '::ffff:127.0.0.1',
    ]) {
      expect(UrlPolicy.isLoopbackHost(host), isTrue, reason: host);
    }
    expect(allowed('http://127.0.0.1:8080/'), isTrue);
    expect(allowed('http://127.1:8080/'), isTrue);
    expect(allowed('http://[0:0:0:0:0:0:0:1]:8080/'), isTrue);
    expect(allowed('http://[::ffff:127.0.0.1]:8080/'), isTrue);
    expect(allowed('https://[::1]/'), isTrue);
  });

  test('allows ordinary public https hosts', () {
    expect(allowed('https://example.com/image.png'), isTrue);
    expect(allowed('https://8.8.8.8/image.png'), isTrue);
    expect(allowed('https://[2606:4700:4700::1111]/image.png'), isTrue);
    expect(allowed('http://example.com/'), isFalse);
    expect(allowed('ftp://example.com/'), isFalse);
  });

  test('blocks NAT64, 6to4, Teredo, and discard IPv6 ranges', () {
    for (final host in const [
      '64:ff9b::169.254.169.254',
      '64:ff9b:1::10.0.0.1',
      '2002:7f00:0001::1',
      '2001:0000:4136:e378::1',
      '100::1',
    ]) {
      expect(UrlPolicy.isPrivateOrReservedHost(host), isTrue, reason: host);
      expect(allowed('https://[$host]/'), isFalse, reason: host);
    }
  });
}
