import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:forevernote/data/database_key_gate_web.dart';
import 'package:shared_preferences/shared_preferences.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  test('locking clears the leaked completed keys future', () async {
    SharedPreferences.setMockInitialValues({});
    final gate = DatabaseKeyGate.instance;
    expect(gate.isUnlocked, isFalse);

    await gate.unlock(Uint8List(32));
    expect(gate.isUnlocked, isTrue);
    final first = await gate.keys;

    gate.lock();
    expect(gate.isUnlocked, isFalse);

    await gate.unlock(Uint8List(32));
    final second = await gate.keys;
    expect(identical(first, second), isFalse);
    expect(second.openKey, first.openKey);
  });

  test('a failed unlock does not poison later attempts', () async {
    SharedPreferences.setMockInitialValues({});
    final gate = DatabaseKeyGate.instance;
    gate.lock();
    var attempts = 0;
    gate.legacyKeyReaderForTest = () async {
      attempts++;
      if (attempts == 1) {
        throw StateError('transient storage failure');
      }
      return null;
    };
    addTearDown(() {
      gate.legacyKeyReaderForTest = null;
      gate.lock();
    });

    await expectLater(gate.unlock(Uint8List(32)), throwsA(isA<StateError>()));
    expect(gate.isUnlocked, isFalse);
    expect(attempts, 1);

    await gate.unlock(Uint8List(32));
    expect(gate.isUnlocked, isTrue);
    expect(attempts, 2);
  });
}
