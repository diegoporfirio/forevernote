import 'dart:convert';
import 'dart:io';
import 'dart:math';
import 'dart:typed_data';

import 'package:drift/native.dart';
import 'package:file_selector/file_selector.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:forevernote/data/app_database.dart';
import 'package:forevernote/services/attachment_service.dart';
import 'package:forevernote/services/docx_service.dart';
import 'package:image/image.dart' as img;
import 'package:path/path.dart' as p;

class _LargeXFile extends XFile {
  _LargeXFile() : super('grande.bin');

  @override
  Future<int> length() async => AttachmentService.maxAttachmentBytes + 1;

  @override
  Future<Uint8List> readAsBytes() async {
    throw StateError('must not buffer an oversized file');
  }
}

class _RenamedXFile extends XFile {
  _RenamedXFile(super.path, this.overrideName);

  final String overrideName;

  @override
  String get name => overrideName;
}

void main() {
  late AppDatabase database;
  late AttachmentService service;
  late int noteId;
  late Directory tempDir;

  setUp(() async {
    database = AppDatabase(NativeDatabase.memory());
    service = AttachmentService(database);
    noteId = await database.createNote(title: 'Anexos');
    tempDir = await Directory.systemTemp.createTemp('forevernote_attach_');
  });

  tearDown(() async {
    await database.close();
    await tempDir.delete(recursive: true);
  });

  XFile tempFile(String name, List<int> bytes) {
    final file = File(p.join(tempDir.path, name));
    file.writeAsBytesSync(bytes);
    return XFile(file.path);
  }

  test('adds a file and bytes with hash and metadata', () async {
    final file = tempFile('documento.pdf', [1, 2, 3, 4]);
    final attachment = await service.addFile(noteId: noteId, file: file);
    expect(attachment, isNotNull);
    expect(attachment!.name, 'documento.pdf');
    expect(attachment.mimeType, 'application/pdf');
    expect(attachment.size, 4);
    expect(attachment.sha256, isNotEmpty);
    expect(attachment.bytes, [1, 2, 3, 4]);

    final second = await service.addBytes(
      noteId: noteId,
      name: 'nota.txt',
      mimeType: 'text/plain',
      bytes: Uint8List.fromList(utf8.encode('olá')),
    );
    expect(second, isNotNull);
    expect(second!.name, 'nota.txt');
    expect((await database.watchAttachments(noteId).first).length, 2);
  });

  test('sanitizes path-bearing attachment names at ingest', () async {
    final added = await service.addBytes(
      noteId: noteId,
      name: '../../fora/segredo?.txt',
      mimeType: 'text/plain',
      bytes: Uint8List.fromList([65]),
    );
    expect(added?.name, 'segredo_.txt');

    final file = _RenamedXFile(
      tempFile('normal.bin', [1, 2, 3]).path,
      '..\\..\\pasta\\nome?.bin',
    );
    final attachment = await service.addFile(noteId: noteId, file: file);
    expect(attachment?.name, 'nome_.bin');
  });

  test('rejects oversized files by length before reading bytes', () async {
    await expectLater(
      service.addFile(noteId: noteId, file: _LargeXFile()),
      throwsA(isA<AttachmentException>()),
    );
    expect(await database.allAttachments(), isEmpty);
  });

  test(
    'infers the mime type from the name when the XFile does not provide one',
    () async {
      final file = tempFile('imagem.png', [1, 2, 3]);
      final attachment = await service.addFile(noteId: noteId, file: file);
      expect(attachment?.mimeType, 'image/png');
    },
  );

  test(
    'maps Word and text document mime types and ignores an empty mime',
    () async {
      final docx = tempFile('contrato.docx', [1, 2, 3]);
      final fromPath = await service.addFile(noteId: noteId, file: docx);
      expect(fromPath?.mimeType, DocxService.docxMimeType);

      final emptyMime = XFile(
        tempFile('CONTRATO.DOCX', [1, 2, 3]).path,
        mimeType: '',
      );
      final fromEmpty = await service.addFile(noteId: noteId, file: emptyMime);
      expect(fromEmpty?.mimeType, DocxService.docxMimeType);

      final csv = tempFile('dados.csv', [65, 66]);
      final csvAttachment = await service.addFile(noteId: noteId, file: csv);
      expect(csvAttachment?.mimeType, 'text/csv');

      final html = tempFile('pagina.html', [65]);
      final htmlAttachment = await service.addFile(noteId: noteId, file: html);
      expect(htmlAttachment?.mimeType, 'text/html');
    },
  );

  test('infers HEIF and accepts HEIC in the image flow', () async {
    final file = tempFile('foto.heif', [1, 2, 3]);
    final attachment = await service.addFile(noteId: noteId, file: file);
    expect(attachment?.mimeType, 'image/heif');

    final heic = XFile.fromData(
      Uint8List.fromList([1, 2, 3]),
      name: 'foto.heic',
      mimeType: 'image/heic',
    );
    expect(
      await service.imageDataUri(heic),
      startsWith('data:image/heic;base64,'),
    );

    final unknownMime = XFile(
      tempFile('foto.HEIF', [1, 2, 3]).path,
      mimeType: '',
    );
    expect(
      await service.imageDataUri(unknownMime),
      startsWith('data:image/heif;base64,'),
    );
  });

  test('converts a small PNG into a data URI', () async {
    final pngBytes = base64Decode(
      'iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAYAAAAfFcSJAAAADUlEQVR42mP8z8BQDwAEhQGAhKmMIQAAAABJRU5ErkJggg==',
    );
    final file = XFile.fromData(
      Uint8List.fromList(pngBytes),
      name: 'pixel.png',
      mimeType: 'image/png',
    );
    final dataUri = await service.imageDataUri(file);
    expect(dataUri, startsWith('data:image/png;base64,'));
    final decoded = base64Decode(dataUri.split(',').last);
    expect(img.decodeImage(decoded), isNotNull);
  });

  test('resizes a large photo before embedding it', () async {
    final random = Random(42);
    final image = img.Image(width: 2000, height: 1000);
    for (var y = 0; y < image.height; y++) {
      for (var x = 0; x < image.width; x++) {
        image.setPixelRgb(
          x,
          y,
          random.nextInt(256),
          random.nextInt(256),
          random.nextInt(256),
        );
      }
    }
    final jpeg = img.encodeJpg(image, quality: 100);
    expect(jpeg.length, greaterThan(320 * 1024));

    final file = XFile.fromData(
      Uint8List.fromList(jpeg),
      name: 'foto.jpg',
      mimeType: 'image/jpeg',
    );
    final dataUri = await service.imageDataUri(file);
    expect(dataUri, startsWith('data:image/jpeg;base64,'));
    final embedded = img.decodeImage(base64Decode(dataUri.split(',').last));
    expect(embedded, isNotNull);
    expect(max(embedded!.width, embedded.height), lessThanOrEqualTo(1600));
  });

  test('rejects a non-image file in the image flow', () async {
    final file = XFile.fromData(
      Uint8List.fromList(utf8.encode('texto')),
      name: 'arquivo.txt',
      mimeType: 'text/plain',
    );
    await expectLater(
      service.imageDataUri(file),
      throwsA(isA<AttachmentException>()),
    );
  });

  test('rejects SVG images in the image flow', () async {
    final svg = XFile.fromData(
      Uint8List.fromList(
        utf8.encode('<svg xmlns="http://www.w3.org/2000/svg"/>'),
      ),
      name: 'vector.svg',
      mimeType: 'image/svg+xml',
    );
    await expectLater(
      service.imageDataUri(svg),
      throwsA(isA<AttachmentException>()),
    );
  });

  test('restores a deleted attachment and removes its tombstone', () async {
    final attachment = await service.addBytes(
      noteId: noteId,
      name: 'volta.txt',
      mimeType: 'text/plain',
      bytes: Uint8List.fromList(utf8.encode('conteudo')),
    );
    expect(attachment, isNotNull);

    await database.deleteAttachment(attachment!.id);
    expect(await database.getAttachment(attachment.id), isNull);
    expect(
      (await database.allTombstones()).any(
        (row) => row.entity == 'attachment' && row.syncId == attachment.id,
      ),
      isTrue,
    );

    await database.restoreAttachment(attachment);
    final restored = await database.getAttachment(attachment.id);
    expect(restored, isNotNull);
    expect(restored!.bytes, utf8.encode('conteudo'));
    expect(
      (await database.allTombstones()).any(
        (row) => row.entity == 'attachment' && row.syncId == attachment.id,
      ),
      isFalse,
    );
  });
}
