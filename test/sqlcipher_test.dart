import 'package:drift/native.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:forevernote/data/app_database.dart';

void main() {
  test('sqlcipher está ativo', () async {
    final db = AppDatabase(
      NativeDatabase.memory(
        setup: (database) {
          database.execute("PRAGMA key = 'chave-de-teste';");
        },
      ),
    );
    addTearDown(db.close);
    final version = await db.customSelect('PRAGMA cipher_version').get();
    expect(version, isNotEmpty);
    expect(version.first.data['cipher_version'], isNotNull);
  });
}
