import 'dart:io';
import 'dart:typed_data';

import 'package:path/path.dart' as p;
import 'package:path_provider/path_provider.dart';

import 'ocr_image_format.dart';

Future<String> prepareOcrInput(Uint8List bytes) async {
  final directory = await getTemporaryDirectory();
  final extension = ocrImageExtension(bytes);
  final file = File(
    p.join(
      directory.path,
      'forevernote-ocr-${DateTime.now().microsecondsSinceEpoch}.$extension',
    ),
  );
  await file.writeAsBytes(bytes, flush: true);
  return file.path;
}

Future<void> disposeOcrInput(String input) async {
  try {
    await File(input).delete();
  } on FileSystemException {
    // The temporary file may already be gone; nothing else to clean up.
  }
}
