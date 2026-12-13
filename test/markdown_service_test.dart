import 'package:flutter_test/flutter_test.dart';
import 'package:forevernote/services/markdown_service.dart';

void main() {
  const service = MarkdownService();

  test('importa Markdown para Delta e exporta de volta', () {
    const markdown = '''
# Título

Olá **mundo** com *ênfase*.

- item um
- item dois

> citação
''';
    final deltaJson = service.importMarkdown(markdown);
    expect(deltaJson, contains('Título'));
    expect(deltaJson, contains('mundo'));

    final exported = service.exportDelta(deltaJson);
    expect(exported, contains('# Título'));
    expect(exported, contains('**mundo**'));
    expect(exported, contains('item um'));
    expect(exported, contains('citação'));
  });
}
