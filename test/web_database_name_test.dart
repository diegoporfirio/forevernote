import 'package:flutter_test/flutter_test.dart';
import 'package:forevernote/data/web_database_name.dart';

void main() {
  test('names web databases per vault and recognizes app databases', () {
    final first = scopedWebDatabaseName('vault-1');
    final second = scopedWebDatabaseName('vault-2');
    expect(first, 'forevernote.vault.vault-1');
    expect(first, isNot(second));
    expect(scopedWebDatabaseName('a b/c'), 'forevernote.vault.a%20b%2Fc');

    expect(isForeverNoteWebDatabase('forevernote'), isTrue);
    expect(isForeverNoteWebDatabase('forevernote.encrypted'), isTrue);
    expect(isForeverNoteWebDatabase(first), isTrue);
    expect(isForeverNoteWebDatabase('forevernote.vault.'), isTrue);
    expect(isForeverNoteWebDatabase('other-app'), isFalse);
  });
}
