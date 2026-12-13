import 'package:flutter/material.dart';
import 'package:google_sign_in_web/web_only.dart' as web;

Widget buildGoogleSignInButton({
  required VoidCallback onPressed,
  required String label,
}) {
  return SizedBox(
    width: 300,
    height: 44,
    child: ClipRRect(
      borderRadius: BorderRadius.circular(10),
      child: web.renderButton(
        configuration: web.GSIButtonConfiguration(
          type: web.GSIButtonType.standard,
          theme: web.GSIButtonTheme.outline,
          size: web.GSIButtonSize.large,
          text: web.GSIButtonText.continueWith,
          shape: web.GSIButtonShape.rectangular,
          minimumWidth: 300,
          locale: 'pt_BR',
        ),
      ),
    ),
  );
}
