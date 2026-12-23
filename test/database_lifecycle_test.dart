import 'dart:async';

import 'package:flutter_test/flutter_test.dart';
import 'package:forevernote/data/database_lifecycle.dart';

void main() {
  late DatabaseLifecycle lifecycle;

  setUp(() {
    lifecycle = DatabaseLifecycle.instance;
    lifecycle.resetForTest();
  });

  tearDown(() => lifecycle.resetForTest());

  test('suspend and resume are idempotent', () async {
    var closes = 0;
    var reopens = 0;
    lifecycle.register(
      close: () async => closes++,
      reopen: () async => reopens++,
    );

    await lifecycle.resume();
    expect(reopens, 0);

    await lifecycle.suspend();
    await lifecycle.suspend();
    expect(closes, 1);
    expect(lifecycle.isSuspended, isTrue);

    await lifecycle.resume();
    await lifecycle.resume();
    expect(reopens, 1);
    expect(lifecycle.isSuspended, isFalse);
  });

  test('transitions are serialized across an in-flight close', () async {
    final closeGate = Completer<void>();
    var closes = 0;
    var reopens = 0;
    lifecycle.register(
      close: () async {
        closes++;
        await closeGate.future;
      },
      reopen: () async => reopens++,
    );

    final suspended = lifecycle.suspend();
    final resumed = lifecycle.resume();
    // Reopen must wait for the close to finish, never interleave.
    await Future<void>.delayed(Duration.zero);
    expect(closes, 1);
    expect(reopens, 0);

    closeGate.complete();
    await Future.wait([suspended, resumed]);
    expect(reopens, 1);
    expect(lifecycle.isSuspended, isFalse);
  });

  test('reopen errors propagate but do not poison the queue', () async {
    var closes = 0;
    var failReopen = true;
    lifecycle.register(
      close: () async => closes++,
      reopen: () async {
        if (failReopen) {
          throw StateError('cannot open');
        }
      },
    );

    await lifecycle.suspend();
    await expectLater(lifecycle.resume(), throwsA(isA<StateError>()));
    expect(lifecycle.isSuspended, isTrue);

    failReopen = false;
    await lifecycle.resume();
    expect(lifecycle.isSuspended, isFalse);

    await lifecycle.suspend();
    expect(closes, 2);
  });

  test('unregistered lifecycle is a no-op', () async {
    await lifecycle.suspend();
    await lifecycle.resume();
    expect(lifecycle.isSuspended, isFalse);
  });

  test('unregister with matching callbacks disables transitions', () async {
    var closes = 0;
    Future<void> close() async => closes++;
    Future<void> reopen() async {}
    lifecycle.register(close: close, reopen: reopen);
    lifecycle.unregister(close: close, reopen: reopen);

    await lifecycle.suspend();
    expect(closes, 0);
  });

  test('suspend timeout still marks suspended so resume can recover', () async {
    final stuckClose = Completer<void>();
    var reopens = 0;
    lifecycle
      ..operationTimeout = const Duration(milliseconds: 20)
      ..register(close: () => stuckClose.future, reopen: () async => reopens++);

    await expectLater(lifecycle.suspend(), throwsA(isA<TimeoutException>()));
    expect(lifecycle.isSuspended, isTrue);

    await lifecycle.resume();
    expect(reopens, 1);
    expect(lifecycle.isSuspended, isFalse);
  });

  test('resume timeout propagates without poisoning later unlocks', () async {
    var failSlow = true;
    var reopens = 0;
    lifecycle
      ..operationTimeout = const Duration(milliseconds: 20)
      ..register(
        close: () async {},
        reopen: () async {
          reopens++;
          if (failSlow) {
            await Completer<void>().future;
          }
        },
      );

    await lifecycle.suspend();
    await expectLater(lifecycle.resume(), throwsA(isA<TimeoutException>()));
    expect(lifecycle.isSuspended, isTrue);

    failSlow = false;
    await lifecycle.resume();
    expect(reopens, 2);
    expect(lifecycle.isSuspended, isFalse);
  });

  test(
    'beforeSuspend hooks run before close and failures do not block suspend',
    () async {
      final events = <String>[];
      lifecycle.register(
        close: () async => events.add('close'),
        reopen: () async => events.add('reopen'),
      );
      Future<void> flush() async => events.add('flush');
      Future<void> failingHook() async => throw StateError('hook error');
      lifecycle.addBeforeSuspend(flush);
      lifecycle.addBeforeSuspend(failingHook);

      await lifecycle.suspend();
      expect(events, ['flush', 'close']);
      expect(lifecycle.isSuspended, isTrue);

      lifecycle.removeBeforeSuspend(flush);
      lifecycle.removeBeforeSuspend(failingHook);
    },
  );
}
