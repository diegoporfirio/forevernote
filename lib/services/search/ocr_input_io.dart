import 'dart:io';
import 'dart:typed_data';

import 'package:path/path.dart' as p;
import 'package:path_provider/path_provider.dart';

Future<String> prepareOcrInput(Uint8List bytes) async {
  final directory = await getTemporaryDirectory();
  final file = File(
    p.join(
      directory.path,
      'forevernote-ocr-${DateTime.now().microsecondsSinceEpoch}.png',
    ),
  );
  await file.writeAsBytes(bytes, flush: true);
  return file.path;
}
