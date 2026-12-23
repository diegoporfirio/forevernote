import 'dart:async';

import 'package:flutter_test/flutter_test.dart';
import 'package:forevernote/services/maintenance/vault_operation_coordinator.dart';

void main() {
  test('serializes operations and exposes the active kind', () async {
    final coordinator = VaultOperationCoordinator();
    addTearDown(coordinator.dispose);
    final order = <String>[];
    final gate = Completer<void>();

    final first = coordinator.runExclusive<void>(
      kind: VaultOperationKind.sync,
      action: (token) async {
        order.add('first-start:${coordinator.activeOperation}');
        token.throwIfCancelled();
        await gate.future;
        order.add('first-end');
      },
    );
    expect(coordinator.activeOperation, VaultOperationKind.sync);
    final second = coordinator.runExclusive<int>(
      kind: VaultOperationKind.backup,
      action: (token) async {
        order.add('second-start:${coordinator.activeOperation}');
        token.throwIfCancelled();
        return 42;
      },
    );
    await Future<void>.delayed(Duration.zero);
    expect(order, ['first-start:VaultOperationKind.sync']);

    gate.complete();
    await first;
    expect(await second, 42);
    expect(order, [
      'first-start:VaultOperationKind.sync',
      'first-end',
      'second-start:VaultOperationKind.backup',
    ]);
    expect(coordinator.activeOperation, isNull);
  });

  test('propagates action errors and still releases the lock', () async {
    final coordinator = VaultOperationCoordinator();
    addTearDown(coordinator.dispose);

    await expectLater(
      coordinator.runExclusive<void>(
        kind: VaultOperationKind.sync,
        action: (_) async => throw StateError('boom'),
      ),
      throwsStateError,
    );
    expect(coordinator.activeOperation, isNull);
    final value = await coordinator.runExclusive<int>(
      kind: VaultOperationKind.restore,
      action: (_) async => 7,
    );
    expect(value, 7);
  });

  test('cancellation token reports and throws when cancelled', () {
    final token = VaultOperationToken();
    expect(token.isCancelled, isFalse);
    token.throwIfCancelled();
    token.cancel();
    expect(token.isCancelled, isTrue);
    expect(token.throwIfCancelled, throwsA(isA<VaultOperationCancelled>()));
    expect(const VaultOperationCancelled().toString(), 'Operação cancelada.');
  });

  test(
    'delete-all cancels active work, blocks new work and runs after it',
    () async {
      final coordinator = VaultOperationCoordinator();
      addTearDown(coordinator.dispose);
      final events = <String>[];
      final activeGate = Completer<void>();
      bool? cancelledSeen;

      final active = coordinator.runExclusive<void>(
        kind: VaultOperationKind.sync,
        action: (token) async {
          events.add('active-start');
          while (!token.isCancelled) {
            await Future<void>.delayed(const Duration(milliseconds: 1));
          }
          cancelledSeen = token.isCancelled;
          events.add('active-cancelled');
          await activeGate.future;
          events.add('active-end');
        },
      );
      await Future<void>.delayed(const Duration(milliseconds: 5));
      coordinator.deletionState.addListener(() {});
      final deleteFuture = coordinator.runDeleteAll<void>(() async {
        events.add('delete');
        expect(coordinator.activeOperation, VaultOperationKind.deleteAll);
      });
      expect(coordinator.isDeleting, isTrue);
      expect(
        coordinator.runExclusive<void>(
          kind: VaultOperationKind.backup,
          action: (_) async {},
        ),
        throwsA(isA<VaultOperationBlocked>()),
      );
      await expectLater(
        coordinator.runDeleteAll<void>(() async {}),
        throwsA(isA<VaultOperationBlocked>()),
      );
      activeGate.complete();
      await active;
      await deleteFuture;
      expect(cancelledSeen, isTrue);
      expect(coordinator.isDeleting, isFalse);
      expect(coordinator.activeOperation, isNull);
      expect(events, [
        'active-start',
        'active-cancelled',
        'active-end',
        'delete',
      ]);
    },
  );

  test(
    'queued operation is blocked if deletion starts while waiting',
    () async {
      final coordinator = VaultOperationCoordinator();
      addTearDown(coordinator.dispose);
      final gate = Completer<void>();
      final first = coordinator.runExclusive<void>(
        kind: VaultOperationKind.sync,
        action: (_) => gate.future,
      );
      final queued = coordinator.runExclusive<void>(
        kind: VaultOperationKind.backup,
        action: (_) async {},
      );
      // Give the queued operation a chance to register its waiter.
      await Future<void>.delayed(Duration.zero);
      final deleteFuture = coordinator.runDeleteAll<void>(() async {});
      gate.complete();
      await first;
      await expectLater(queued, throwsA(isA<VaultOperationBlocked>()));
      await deleteFuture;
      expect(coordinator.isDeleting, isFalse);
    },
  );
}
