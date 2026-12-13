import 'package:flutter/material.dart';

import 'google_sign_in_button_stub.dart'
    if (dart.library.html) 'google_sign_in_button_web.dart'
    as impl;

/// Renderiza o botão oficial do Google Identity Services no web e um botão
/// comum nas demais plataformas.
Widget googleSignInButton({
  required VoidCallback onPressed,
  String label = 'Conectar Google Drive',
}) {
  return impl.buildGoogleSignInButton(onPressed: onPressed, label: label);
}
