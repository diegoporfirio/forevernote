import 'package:flutter/material.dart';

Widget googleSignInButton({
  required VoidCallback onPressed,
  String label = 'Conectar Google Drive',
}) {
  return FilledButton.icon(
    onPressed: onPressed,
    icon: Container(
      width: 18,
      height: 18,
      alignment: Alignment.center,
      decoration: const BoxDecoration(
        color: Colors.white,
        shape: BoxShape.circle,
      ),
      child: const Text(
        'G',
        style: TextStyle(
          fontSize: 12,
          fontWeight: FontWeight.w700,
          color: Color(0xFF4285F4),
        ),
      ),
    ),
    label: Text(label),
  );
}
