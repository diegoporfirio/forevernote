import 'package:web/web.dart' as web;

/// Removes the capture query string from the address bar so captured page
/// text does not linger in browser history, server/proxy logs, or Referer
/// headers, and a reload cannot create a duplicate note.
void stripCaptureParamsFromUrl(Uri uri) {
  final path = uri.path.isEmpty ? '/' : uri.path;
  final fragment = uri.hasFragment ? '#${uri.fragment}' : '';
  web.window.history.replaceState(null, '', '$path$fragment');
}
