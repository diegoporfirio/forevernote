import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';

import 'features/backup/backup_screen.dart';
import 'features/reminders/reminder_center_screen.dart';
import 'features/habits/habits_manager_screen.dart';
import 'features/import/import_screen.dart';
import 'features/notes/note_editor.dart';
import 'features/settings/settings_screen.dart';
import 'features/settings/storage_manager_screen.dart';
import 'features/shell/app_shell.dart';
import 'features/vault/vault_gate.dart';
import 'l10n/app_strings.dart';

final routerNavigatorKeyProvider = Provider<GlobalKey<NavigatorState>>(
  (ref) => GlobalKey<NavigatorState>(),
);

final routerProvider = Provider<GoRouter>((ref) {
  final router = GoRouter(
    navigatorKey: ref.watch(routerNavigatorKeyProvider),
    initialLocation: '/',
    routes: [
      ShellRoute(
        builder: (context, state, child) => VaultGate(child: child),
        routes: [
          GoRoute(path: '/', builder: (context, state) => const AppShell()),
          GoRoute(
            path: '/note/:id',
            builder: (context, state) {
              final id = int.tryParse(state.pathParameters['id'] ?? '');
              if (id == null) {
                return const _RouteError();
              }
              return NoteEditorPage(key: ValueKey(id), noteId: id);
            },
          ),
          GoRoute(
            path: '/settings',
            builder: (context, state) => const SettingsScreen(),
          ),
          GoRoute(
            path: '/backup',
            builder: (context, state) => const BackupScreen(),
          ),
          GoRoute(
            path: '/reminders',
            builder: (context, state) => const ReminderCenterScreen(),
          ),
          GoRoute(
            path: '/storage',
            builder: (context, state) => const StorageManagerScreen(),
          ),
          GoRoute(
            path: '/import',
            builder: (context, state) => const ImportScreen(),
          ),
          GoRoute(
            path: '/habits',
            builder: (context, state) => const HabitsManagerScreen(),
          ),
        ],
      ),
    ],
    errorBuilder: (context, state) => const _RouteError(),
  );
  ref.onDispose(router.dispose);
  return router;
});

class _RouteError extends StatelessWidget {
  const _RouteError();

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(),
      body: Center(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            const Icon(Icons.explore_off_outlined, size: 36),
            const SizedBox(height: 12),
            Text(
              context.tr('Página não encontrada'),
              style: Theme.of(context).textTheme.titleMedium,
            ),
            const SizedBox(height: 16),
            FilledButton(
              onPressed: () => context.go('/'),
              child: Text(context.tr('Voltar ao início')),
            ),
          ],
        ),
      ),
    );
  }
}
