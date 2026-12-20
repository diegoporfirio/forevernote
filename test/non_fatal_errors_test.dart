import 'package:flutter_test/flutter_test.dart';
import 'package:forevernote/core/non_fatal_errors.dart';

void main() {
  setUp(() => NonFatalErrors.resetForTest());

  test('report increments suppressedCount and sets lastContext', () {
    NonFatalErrors.report(StateError('boom'), context: 'fts-index');

    expect(NonFatalErrors.suppressedCount, 1);
    expect(NonFatalErrors.lastContext, 'fts-index');
  });

  test('empty context does not overwrite lastContext', () {
    NonFatalErrors.report(StateError('first'), context: 'first-context');
    NonFatalErrors.report(StateError('second'));

    expect(NonFatalErrors.suppressedCount, 2);
    expect(NonFatalErrors.lastContext, 'first-context');
  });

  test('a later non-empty context replaces lastContext', () {
    NonFatalErrors.report(StateError('first'), context: 'first-context');
    NonFatalErrors.report(StateError('second'), context: 'second-context');

    expect(NonFatalErrors.suppressedCount, 2);
    expect(NonFatalErrors.lastContext, 'second-context');
  });

  test('resetForTest zeroes both counters', () {
    NonFatalErrors.report(StateError('boom'), context: 'ocr');
    NonFatalErrors.report(StateError('boom again'), context: 'ocr');
    NonFatalErrors.resetForTest();

    expect(NonFatalErrors.suppressedCount, 0);
    expect(NonFatalErrors.lastContext, isNull);
  });

  test('many reports keep counting', () {
    for (var index = 0; index < 1000; index++) {
      NonFatalErrors.report(
        StateError('failure $index'),
        context: 'context-$index',
      );
    }

    expect(NonFatalErrors.suppressedCount, 1000);
    expect(NonFatalErrors.lastContext, 'context-999');
  });

  test('report accepts a stack trace without changing the counters', () {
    NonFatalErrors.report(
      Exception('boom'),
      context: 'ocr',
      stackTrace: StackTrace.current,
    );

    expect(NonFatalErrors.suppressedCount, 1);
    expect(NonFatalErrors.lastContext, 'ocr');
  });
}
