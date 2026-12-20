import 'package:flutter_test/flutter_test.dart';
import 'package:forevernote/security/unlock_throttle.dart';

void main() {
  group('UnlockThrottle', () {
    test('allows the first free attempts without cool-down', () {
      var now = DateTime.utc(2026, 1, 1, 12);
      final throttle = UnlockThrottle(clock: () => now);

      for (var i = 0; i < UnlockThrottle.freeAttempts - 1; i++) {
        throttle.recordFailure();
        expect(throttle.isCoolingDown, isFalse, reason: 'attempt $i');
      }
      expect(throttle.remaining, Duration.zero);
      now = now.add(const Duration(minutes: 1));
      expect(throttle.isCoolingDown, isFalse);
    });

    test('starts a base cool-down once free attempts are exhausted', () {
      var now = DateTime.utc(2026, 1, 1, 12);
      final throttle = UnlockThrottle(clock: () => now);

      for (var i = 0; i < UnlockThrottle.freeAttempts; i++) {
        throttle.recordFailure();
      }
      expect(throttle.isCoolingDown, isTrue);
      expect(throttle.remaining, UnlockThrottle.baseCooldown);

      now = now.add(UnlockThrottle.baseCooldown - const Duration(seconds: 1));
      expect(throttle.isCoolingDown, isTrue);
      expect(throttle.remaining, const Duration(seconds: 1));

      now = now.add(const Duration(seconds: 1));
      expect(throttle.isCoolingDown, isFalse);
    });

    test('doubles the cool-down after every further failure, capped', () {
      var now = DateTime.utc(2026, 1, 1, 12);
      final throttle = UnlockThrottle(clock: () => now);

      for (var i = 0; i < UnlockThrottle.freeAttempts; i++) {
        throttle.recordFailure();
      }
      expect(throttle.remaining, const Duration(seconds: 10));

      throttle.recordFailure();
      expect(throttle.remaining, const Duration(seconds: 20));

      throttle.recordFailure();
      expect(throttle.remaining, const Duration(seconds: 40));

      for (var i = 0; i < 12; i++) {
        throttle.recordFailure();
      }
      expect(throttle.remaining, UnlockThrottle.maxCooldown);

      now = now.add(UnlockThrottle.maxCooldown);
      expect(throttle.isCoolingDown, isFalse);
    });

    test('success resets the counter and the cool-down', () {
      var now = DateTime.utc(2026, 1, 1, 12);
      final throttle = UnlockThrottle(clock: () => now);

      for (var i = 0; i < UnlockThrottle.freeAttempts + 2; i++) {
        throttle.recordFailure();
      }
      expect(throttle.isCoolingDown, isTrue);

      throttle.recordSuccess();
      expect(throttle.isCoolingDown, isFalse);
      expect(throttle.remaining, Duration.zero);

      // The counter restarted: free attempts are available again.
      for (var i = 0; i < UnlockThrottle.freeAttempts - 1; i++) {
        throttle.recordFailure();
      }
      expect(throttle.isCoolingDown, isFalse);
    });

    test('reset clears a running cool-down immediately', () {
      final now = DateTime.utc(2026, 1, 1, 12);
      final throttle = UnlockThrottle(clock: () => now);

      for (var i = 0; i < UnlockThrottle.freeAttempts; i++) {
        throttle.recordFailure();
      }
      expect(throttle.isCoolingDown, isTrue);

      throttle.reset();
      expect(throttle.isCoolingDown, isFalse);
    });
  });
}
