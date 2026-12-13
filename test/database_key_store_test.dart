import 'package:flutter_test/flutter_test.dart';
import 'package:forevernote/data/database_key_store.dart';
import 'package:shared_preferences/shared_preferences.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  test('generates and reuses a 256-bit key', () async {
    SharedPreferences.setMockInitialValues({});
    const store = DatabaseKeyStore();
    final first = await store.getOrCreateHexKey();
    final second = await store.getOrCreateHexKey();

    expect(first.length, 64);
    expect(first, matches(RegExp(r'^[0-9a-f]{64}$')));
    expect(second, first);
  });
}
