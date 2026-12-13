import 'package:flutter/material.dart';

import 'google_sign_in_button_stub.dart'
    if (dart.library.html) 'google_sign_in_button_web.dart'
    as impl;

/// Renders the official Google Identity Services button on the web and a
/// regular button on other platforms.
Widget googleSignInButton({
  required VoidCallback onPressed,
  String label = 'Conectar Google Drive',
}) {
  return impl.buildGoogleSignInButton(onPressed: onPressed, label: label);
}
