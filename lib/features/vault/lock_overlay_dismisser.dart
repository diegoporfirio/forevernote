import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../providers.dart';

/// Dismisses dialogs and other root-navigator overlays when the vault locks.
///
/// The vault gate lives inside the router's shell, below the root Navigator,
/// so dialogs opened with the default root navigator would otherwise stay
/// visible above the unlock screen after an auto-lock and expose note content.
class LockOverlayDismisser extends ConsumerStatefulWidget {
  const LockOverlayDismisser({
    super.key,
    required this.navigatorKey,
    required this.child,
  });

  final GlobalKey<NavigatorState> navigatorKey;
  final Widget child;

  @override
  ConsumerState<LockOverlayDismisser> createState() =>
      _LockOverlayDismisserState();
}

class _LockOverlayDismisserState extends ConsumerState<LockOverlayDismisser> {
  @override
  Widget build(BuildContext context) {
    ref.listen<VaultState>(vaultControllerProvider, (previous, next) {
      if (next.status == VaultStatus.unlocked) {
        return;
      }
      WidgetsBinding.instance.addPostFrameCallback((_) {
        widget.navigatorKey.currentState?.popUntil((route) => route.isFirst);
      });
    });
    return widget.child;
  }
}
