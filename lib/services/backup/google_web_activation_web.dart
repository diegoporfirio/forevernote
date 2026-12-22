import 'dart:js_interop';

import 'package:web/web.dart' as web;

typedef GoogleWebActivationCallback = void Function();
typedef GoogleWebActivationStopper = void Function();

/// Calls [onActivation] on the first pointer/key interaction anywhere in the
/// page. Google Identity Services requires a user gesture to issue a fresh
/// short-lived access token after the current one expires, so renewing from a
/// real interaction keeps the Drive session alive without a visible popup on
/// load.
GoogleWebActivationStopper listenForGoogleWebActivation(
  GoogleWebActivationCallback onActivation,
) {
  final web.EventListener listener = ((web.Event event) {
    onActivation();
  }).toJS;
  web.document.addEventListener('pointerdown', listener);
  web.document.addEventListener('keydown', listener);
  return () {
    web.document.removeEventListener('pointerdown', listener);
    web.document.removeEventListener('keydown', listener);
  };
}
