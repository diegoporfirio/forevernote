import 'package:flutter_test/flutter_test.dart';
import 'package:forevernote/services/search/search_text.dart';

void main() {
  test('finds accented text with an unaccented query', () {
    final match = buildSearchMatch(
      text: 'Contrato de informação importante sobre o imóvel.',
      query: 'informacao',
      source: SearchMatchSource.note,
    );

    expect(match, isNotNull);
    expect(match!.snippet, contains('informação'));
    expect(
      match.snippet.substring(match.start, match.end).toLowerCase(),
      'informação',
    );
  });

  test('finds hyphenated and punctuated queries', () {
    final match = buildSearchMatch(
      text: 'Bem-vindo ao ForeverNote. Comece por aqui.',
      query: 'Bem-vindo',
      source: SearchMatchSource.note,
    );

    expect(match, isNotNull);
    expect(match!.snippet.substring(match.start, match.end), 'Bem-vindo');
  });

  test('falls back to the first token when the phrase is split', () {
    final match = buildSearchMatch(
      text: 'O contrato de aluguel está no PDF.',
      query: 'aluguel contrato',
      source: SearchMatchSource.pdf,
      label: 'contrato.pdf',
    );

    expect(match, isNotNull);
    expect(match!.source, SearchMatchSource.pdf);
    expect(match.label, 'contrato.pdf');
    expect(match.snippet, contains('aluguel'));
  });

  test('returns null when the text does not contain the query', () {
    expect(
      buildSearchMatch(
        text: 'nada relacionado',
        query: 'inexistente',
        source: SearchMatchSource.note,
      ),
      isNull,
    );
    expect(
      buildSearchMatch(
        text: 'qualquer coisa',
        query: '   ',
        source: SearchMatchSource.note,
      ),
      isNull,
    );
  });

  test('keeps the highlight inside the trimmed snippet', () {
    final match = buildSearchMatch(
      text: '   muito espaço   antes   da palavra   e depois   ',
      query: 'palavra',
      source: SearchMatchSource.image,
    );

    expect(match, isNotNull);
    expect(match!.start, greaterThanOrEqualTo(0));
    expect(match.end, lessThanOrEqualTo(match.snippet.length));
    expect(match.snippet.substring(match.start, match.end), 'palavra');
  });
}
