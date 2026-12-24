import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../core/app_theme.dart';
import '../home/home_providers.dart';
import '../home/home_screen.dart';
import '../notes/notes_area.dart';
import '../notes/quick_switcher_dialog.dart';
import '../notes/quick_capture_dialog.dart';
import 'sidebar.dart';

class AppShell extends ConsumerStatefulWidget {
  const AppShell({super.key});

  @override
  ConsumerState<AppShell> createState() => _AppShellState();
}

class _AppShellState extends ConsumerState<AppShell> {
  final _scaffoldKey = GlobalKey<ScaffoldState>();

  @override
  Widget build(BuildContext context) {
    final palette = context.palette;
    final width = MediaQuery.sizeOf(context).width;
    final showSidebar = width >= 1080;
    final homeVisible = ref.watch(homeVisibleProvider);
    return CallbackShortcuts(
      bindings: {
        const SingleActivator(LogicalKeyboardKey.keyK, control: true): () =>
            showQuickSwitcherDialog(context, ref),
        const SingleActivator(LogicalKeyboardKey.keyK, meta: true): () =>
            showQuickSwitcherDialog(context, ref),
        const SingleActivator(
          LogicalKeyboardKey.keyN,
          control: true,
          shift: true,
        ): () =>
            showQuickCaptureDialog(context, ref),
        const SingleActivator(
          LogicalKeyboardKey.keyN,
          meta: true,
          shift: true,
        ): () =>
            showQuickCaptureDialog(context, ref),
      },
      child: Focus(
        autofocus: true,
        child: Scaffold(
          key: _scaffoldKey,
          backgroundColor: palette.paper,
          drawer: showSidebar
              ? null
              : Drawer(
                  width: 296,
                  backgroundColor: palette.sidebar,
                  shape: const RoundedRectangleBorder(),
                  child: Sidebar(
                    onNavigated: () {
                      _scaffoldKey.currentState?.closeDrawer();
                    },
                  ),
                ),
          body: Row(
            children: [
              if (showSidebar) ...[
                const SizedBox(width: 272, child: Sidebar()),
                VerticalDivider(width: 1, thickness: 1, color: palette.divider),
              ],
              Expanded(
                child: homeVisible
                    ? HomeScreen(
                        showSidebarButton: !showSidebar,
                        onOpenSidebar: () =>
                            _scaffoldKey.currentState?.openDrawer(),
                      )
                    : NotesArea(
                        showSidebarButton: !showSidebar,
                        onOpenSidebar: () =>
                            _scaffoldKey.currentState?.openDrawer(),
                      ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}
