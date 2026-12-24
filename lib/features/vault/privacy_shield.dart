import 'dart:async';

import 'package:flutter/foundation.dart' show kIsWeb;
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../l10n/app_strings.dart';
import '../../providers.dart';

/// Protects note content from the OS app switcher and background snapshots.
///
/// On native platforms, the overlay activates as soon as the app leaves the
/// foreground (starting at `inactive`, the earliest lifecycle signal Flutter
/// exposes), keeping the child mounted so editors preserve their state. On the
/// web, `inactive` maps to `window.blur`—which fires when focusing an embedded
/// PDF `<iframe>` or opening the native file picker—so the web build only
/// covers once the tab is actually hidden (`hidden`/`paused`/`detached`). On
/// Android, the "block screenshots" preference is also forwarded to the native
/// FLAG_SECURE channel.
///
/// Residual limitation: on iOS/macOS there is no public API to suppress the
/// system snapshot, and the OS may capture the switcher thumbnail before the
/// `inactive` callback paints the cover. FLAG_SECURE on Android is the only
/// platform where capture is fully prevented; elsewhere this is a
/// best-effort race reduction, verified only by manual device testing.
class PrivacyShield extends ConsumerStatefulWidget {
  const PrivacyShield({
    super.key,
    required this.child,
    @visibleForTesting this.coverOnInactive,
  });

  final Widget child;

  /// Overrides whether [AppLifecycleState.inactive] activates the cover.
  /// Defaults to `!kIsWeb`.
  final bool? coverOnInactive;

  static const Key coverKey = ValueKey('privacy-shield-cover');

  @override
  ConsumerState<PrivacyShield> createState() => _PrivacyShieldState();
}

class _PrivacyShieldState extends ConsumerState<PrivacyShield> {
  late final AppLifecycleListener _lifecycle;
  AppLifecycleState _lifecycleState =
      WidgetsBinding.instance.lifecycleState ?? AppLifecycleState.resumed;
  bool? _lastScreenSecurity;

  @override
  void initState() {
    super.initState();
    _lifecycle = AppLifecycleListener(onStateChange: _onLifecycleChanged);
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted) {
        _applyScreenSecurity(ref.read(privacySettingsProvider).value);
      }
    });
  }

  @override
  void dispose() {
    _lifecycle.dispose();
    super.dispose();
  }

  void _onLifecycleChanged(AppLifecycleState state) {
    if (!mounted) {
      return;
    }
    setState(() => _lifecycleState = state);
    if (!WidgetsBinding.instance.framesEnabled) {
      // SchedulerBinding disables frames on `hidden`/`paused` before observers
      // run; force one frame so the cover actually paints when `inactive` did
      // not already paint it (e.g. on the web).
      WidgetsBinding.instance.scheduleForcedFrame();
    }
  }

  void _applyScreenSecurity(PrivacySettings? settings) {
    final enabled = settings?.blockScreenshots ?? true;
    if (_lastScreenSecurity == enabled) {
      return;
    }
    _lastScreenSecurity = enabled;
    unawaited(ref.read(screenSecurityProvider).setSecure(enabled));
  }

  @override
  Widget build(BuildContext context) {
    ref.listen<AsyncValue<PrivacySettings>>(privacySettingsProvider, (
      previous,
      next,
    ) {
      final settings = next.value;
      if (settings != null) {
        _applyScreenSecurity(settings);
      }
    });
    final vaultStatus = ref.watch(
      vaultControllerProvider.select((state) => state.status),
    );
    final coverOnInactive = widget.coverOnInactive ?? !kIsWeb;
    final lifecycleRequiresCover = switch (_lifecycleState) {
      AppLifecycleState.resumed => false,
      AppLifecycleState.inactive => coverOnInactive,
      AppLifecycleState.hidden ||
      AppLifecycleState.paused ||
      AppLifecycleState.detached => true,
    };
    // When the vault is already locked, the unlock screen hides all note
    // content; skipping the cover avoids flashing "Protected content" on top
    // of UnlockScreen when Android's BiometricPrompt triggers `inactive`.
    final covered = lifecycleRequiresCover && vaultStatus != VaultStatus.locked;
    return Stack(
      fit: StackFit.expand,
      children: [
        widget.child,
        if (covered) const Positioned.fill(child: _PrivacyCover()),
      ],
    );
  }
}

class _PrivacyCover extends StatelessWidget {
  const _PrivacyCover();

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    return Material(
      key: PrivacyShield.coverKey,
      color: scheme.surface,
      child: Center(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Icon(Icons.lock_outline, size: 40, color: scheme.primary),
            const SizedBox(height: 12),
            Text(
              context.tr('Conteúdo protegido'),
              style: TextStyle(color: scheme.onSurfaceVariant),
            ),
          ],
        ),
      ),
    );
  }
}
