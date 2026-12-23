import 'dart:typed_data';

import 'package:crypto/crypto.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:forevernote/services/backup/sync_blob_file.dart';

void main() {
  final key = Uint8List.fromList(List.generate(32, (index) => index));
  final payload = Uint8List.fromList(List.generate(700 * 1024, (i) => i % 251));
  final sha = sha256.convert(payload).toString();
  const vaultId = 'vault-blob-test';

  test('seals and decrypts a content-addressed blob in chunks', () async {
    final sealed = await SyncBlobFile.sealStream(
      input: Stream<List<int>>.value(payload),
      masterKey: key,
      vaultId: vaultId,
      sha256Hex: sha,
    ).expand((chunk) => chunk).toList();
    expect(sealed.sublist(0, 4), SyncBlobFile.magic);
    expect(sealed.length, greaterThan(payload.length));

    final clear = await SyncBlobFile.decryptToBytes(
      Stream<List<int>>.value(Uint8List.fromList(sealed)),
      masterKey: key,
      vaultId: vaultId,
      sha256Hex: sha,
    );
    expect(clear, payload);
  });

  test('rejects tampered, swapped, wrong-vault and wrong-hash blobs', () async {
    final sealed = await SyncBlobFile.sealStream(
      input: Stream<List<int>>.value(payload),
      masterKey: key,
      vaultId: vaultId,
      sha256Hex: sha,
    ).expand((chunk) => chunk).toList();
    final tampered = Uint8List.fromList(sealed);
    tampered[tampered.length - 20] ^= 0xFF;

    await expectLater(
      SyncBlobFile.decryptToBytes(
        Stream<List<int>>.value(tampered),
        masterKey: key,
        vaultId: vaultId,
        sha256Hex: sha,
      ),
      throwsA(anything),
    );
    await expectLater(
      SyncBlobFile.decryptToBytes(
        Stream<List<int>>.value(Uint8List.fromList(sealed)),
        masterKey: key,
        vaultId: 'outro-cofre',
        sha256Hex: sha,
      ),
      throwsA(anything),
    );
    await expectLater(
      SyncBlobFile.decryptToBytes(
        Stream<List<int>>.value(Uint8List.fromList(sealed)),
        masterKey: key,
        vaultId: vaultId,
        sha256Hex: 'a' * 64,
      ),
      throwsA(anything),
    );
    await expectLater(
      SyncBlobFile.decryptToBytes(
        Stream<List<int>>.value(Uint8List.fromList([1, 2, 3])),
        masterKey: key,
        vaultId: vaultId,
        sha256Hex: sha,
      ),
      throwsFormatException,
    );
  });

  test(
    'round-trips an empty blob and rejects truncated or oversized payloads',
    () async {
      final empty = Uint8List(0);
      final emptySha = sha256.convert(empty).toString();
      final sealed = await SyncBlobFile.sealStream(
        input: Stream.value(empty),
        masterKey: key,
        vaultId: vaultId,
        sha256Hex: emptySha,
      ).expand((chunk) => chunk).toList();
      expect(
        await SyncBlobFile.decryptToBytes(
          Stream.value(Uint8List.fromList(sealed)),
          masterKey: key,
          vaultId: vaultId,
          sha256Hex: emptySha,
        ),
        isEmpty,
      );

      await expectLater(
        SyncBlobFile.decryptToBytes(
          Stream.value(Uint8List.fromList(sealed.sublist(0, 6))),
          masterKey: key,
          vaultId: vaultId,
          sha256Hex: emptySha,
        ),
        throwsFormatException,
      );

      final small = await SyncBlobFile.sealStream(
        input: Stream.value(payload),
        masterKey: key,
        vaultId: vaultId,
        sha256Hex: sha,
      ).expand((chunk) => chunk).toList();
      await expectLater(
        SyncBlobFile.decryptToBytes(
          Stream.value(Uint8List.fromList(small)),
          masterKey: key,
          vaultId: vaultId,
          sha256Hex: sha,
          maxBytes: 10,
        ),
        throwsFormatException,
      );

      final badVersion = Uint8List.fromList(small);
      badVersion[4] = 99;
      await expectLater(
        SyncBlobFile.decryptToBytes(
          Stream.value(badVersion),
          masterKey: key,
          vaultId: vaultId,
          sha256Hex: sha,
        ),
        throwsFormatException,
      );
    },
  );

  test(
    'computes the exact sealed blob length for progress reporting',
    () async {
      final key = Uint8List(32);
      const vaultId = 'cofre-blob-length';
      const chunk = 256 * 1024;
      for (final length in const [0, 1, chunk - 1, chunk, chunk + 1]) {
        final data = Uint8List(length);
        final sha = sha256.convert(data).toString();
        var sealedBytes = 0;
        await for (final chunkBytes in SyncBlobFile.sealStream(
          input: Stream.value(data),
          masterKey: key,
          vaultId: vaultId,
          sha256Hex: sha,
        )) {
          sealedBytes += chunkBytes.length;
        }
        expect(
          sealedBytes,
          SyncBlobFile.sealedLength(length),
          reason: 'plaintext length $length',
        );
      }
    },
  );
}
