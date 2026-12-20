/// Exponential-backoff throttle for failed unlock attempts.
///
/// Argon2id already makes each guess expensive, but on a possessed,
/// unlocked device nothing stops unlimited guesses at full speed.
/// After a few consecutive failures this throttle refuses further
/// attempts for a growing cool-down window, so guessing slows down
/// exponentially while the legitimate owner (who knows the password
/// or types it again after waiting) is unaffected. A successful
/// unlock, a fresh controller, or a vault deletion resets the counter.
class UnlockThrottle {
  UnlockThrottle({DateTime Function()? clock}) : _clock = clock ?? DateTime.now;

  final DateTime Function() _clock;

  /// Consecutive failures required before cool-downs start.
  static const int freeAttempts = 5;

  /// First cool-down length; doubles after every further failure.
  static const Duration baseCooldown = Duration(seconds: 10);

  /// Upper bound for a single cool-down window.
  static const Duration maxCooldown = Duration(minutes: 5);

  int _consecutiveFailures = 0;
  DateTime? _cooldownUntil;

  /// When the throttle lifts, or null when unlock may proceed now.
  DateTime? get cooldownUntil => _cooldownUntil;

  bool get isCoolingDown {
    final until = _cooldownUntil;
    return until != null && _clock().isBefore(until);
  }

  /// Remaining cool-down, or [Duration.zero] when attempts are allowed.
  Duration get remaining {
    if (!isCoolingDown) {
      return Duration.zero;
    }
    return _cooldownUntil!.difference(_clock());
  }

  /// Records a failed attempt and starts/extends the cool-down once the
  /// free attempts are exhausted.
  void recordFailure() {
    _consecutiveFailures++;
    if (_consecutiveFailures < freeAttempts) {
      return;
    }
    final excess = _consecutiveFailures - freeAttempts;
    var cooldown = baseCooldown;
    for (var i = 0; i < excess; i++) {
      cooldown *= 2;
      if (cooldown >= maxCooldown) {
        cooldown = maxCooldown;
        break;
      }
    }
    if (cooldown > maxCooldown) {
      cooldown = maxCooldown;
    }
    _cooldownUntil = _clock().add(cooldown);
  }

  /// Records a successful unlock.
  void recordSuccess() {
    _consecutiveFailures = 0;
    _cooldownUntil = null;
  }

  /// Clears all state (vault deleted/replaced on this device).
  void reset() {
    _consecutiveFailures = 0;
    _cooldownUntil = null;
  }
}
