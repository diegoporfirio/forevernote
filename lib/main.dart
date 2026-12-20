import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import 'app.dart';
import 'data/app_database.dart';
import 'data/database_bootstrap.dart';
import 'data/database_lifecycle.dart';
import 'l10n/app_strings.dart';
import 'providers.dart';

typedef DatabaseOpener = Future<AppDatabase> Function();

Future<void> main() async {
  WidgetsFlutterBinding.ensureInitialized();
  AppStrings.updateLocale(
    resolveAppLocale(WidgetsBinding.instance.platformDispatcher.locales),
  );
  runApp(const ForeverNoteBootstrap());
}

/// Opens the encrypted local database before showing the app.
///
/// If opening fails, the error screen offers a retry action instead of leaving
/// the user stuck.
class ForeverNoteBootstrap extends StatefulWidget {
  const ForeverNoteBootstrap({super.key, this.openDatabase = openAppDatabase});

  final DatabaseOpener openDatabase;

  @override
  State<ForeverNoteBootstrap> createState() => _ForeverNoteBootstrapState();
}

class _ForeverNoteBootstrapState extends State<ForeverNoteBootstrap> {
  AppDatabase? _database;
  Object? _error;
  bool _loading = true;

  @override
  void initState() {
    super.initState();
    _open();
  }

  Future<void> _open() async {
    try {
      final database = await widget.openDatabase();
      if (!mounted) {
        await database.close();
        return;
      }
      // Let the vault controller close this database on lock and reopen
      // it on unlock (see DatabaseLifecycle). Registered before the
      // first frame below can trigger a load/lock transition.
      DatabaseLifecycle.instance.register(
        close: _closeCurrentDatabase,
        reopen: _reopenDatabase,
      );
      setState(() {
        _database = database;
        _error = null;
        _loading = false;
      });
    } catch (error, stack) {
      if (kDebugMode) {
        debugPrint('Failed to open the local database: $error');
        debugPrint('$stack');
      }
      if (!mounted) {
        return;
      }
      setState(() {
        _error = error;
        _loading = false;
      });
    }
  }

  Future<void> _closeCurrentDatabase() async {
    final database = _database;
    _database = null;
    await database?.close();
  }

  Future<void> _reopenDatabase() async {
    final database = await widget.openDatabase();
    if (!mounted) {
      await database.close();
      return;
    }
    setState(() {
      _database = database;
      _error = null;
      _loading = false;
    });
  }

  @override
  void dispose() {
    DatabaseLifecycle.instance.unregister(
      close: _closeCurrentDatabase,
      reopen: _reopenDatabase,
    );
    super.dispose();
  }

  void _retry() {
    setState(() {
      _loading = true;
      _error = null;
    });
    _open();
  }

  @override
  Widget build(BuildContext context) {
    final error = _error;
    if (error != null) {
      return DatabaseErrorApp(error: error, onRetry: _retry);
    }
    final database = _database;
    if (_loading || database == null) {
      // A null database while not loading means the vault lock suspended
      // it; the unlock-triggered reopen swaps a fresh instance in.
      return const _DatabaseLoadingApp();
    }
    return ProviderScope(
      key: ObjectKey(database),
      overrides: [
        databaseProvider.overrideWith((ref) {
          ref.onDispose(database.close);
          return database;
        }),
      ],
      child: const ForeverNoteApp(),
    );
  }
}

class _DatabaseLoadingApp extends StatelessWidget {
  const _DatabaseLoadingApp();

  @override
  Widget build(BuildContext context) {
    return const MaterialApp(
      debugShowCheckedModeBanner: false,
      home: Scaffold(
        body: Center(
          child: SizedBox(
            width: 24,
            height: 24,
            child: CircularProgressIndicator(strokeWidth: 2),
          ),
        ),
      ),
    );
  }
}

class DatabaseErrorApp extends StatelessWidget {
  const DatabaseErrorApp({
    super.key,
    required this.error,
    required this.onRetry,
  });

  final Object error;
  final VoidCallback onRetry;

  @override
  Widget build(BuildContext context) {
    return MaterialApp(
      debugShowCheckedModeBanner: false,
      home: Scaffold(
        body: Center(
          child: Padding(
            padding: const EdgeInsets.all(32),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                const Icon(Icons.lock_outline, size: 40),
                const SizedBox(height: 16),
                Text(
                  AppStrings.tr('Não foi possível abrir o cofre local.'),
                  textAlign: TextAlign.center,
                  style: const TextStyle(
                    fontSize: 20,
                    fontWeight: FontWeight.w600,
                  ),
                ),
                const SizedBox(height: 8),
                // Raw errors can echo driver/SQLite detail (statements near
                // the database key) — show them only in debug builds.
                if (kDebugMode)
                  SelectableText(error.toString(), textAlign: TextAlign.center),
                const SizedBox(height: 16),
                Text(
                  AppStrings.tr(
                    'Restabeleça um backup criptografado ou verifique o armazenamento seguro do aparelho.',
                  ),
                  textAlign: TextAlign.center,
                ),
                const SizedBox(height: 20),
                FilledButton.icon(
                  onPressed: onRetry,
                  icon: const Icon(Icons.refresh, size: 18),
                  label: Text(AppStrings.tr('Tentar novamente')),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}
