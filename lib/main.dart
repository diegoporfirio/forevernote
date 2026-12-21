import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_riverpod/misc.dart' show Override;

import 'app.dart';
import 'data/app_database.dart';
import 'data/database_bootstrap.dart';
import 'data/database_lifecycle.dart';
import 'l10n/app_strings.dart';
import 'providers.dart';

typedef DatabaseOpener = Future<AppDatabase> Function();

/// The database instance currently installed in the app scope.
///
/// The bootstrap swaps this value on unlock (fresh instance) WITHOUT
/// recreating the surrounding `ProviderScope`. While the vault lock has
/// the database suspended, the provider keeps pointing at the closed
/// instance until the reopen swaps in a fresh one (null only before
/// the first open, when nothing reads it yet). Keying the scope by the
/// database instance instead
/// `ProviderScope`. Keying the scope by the database instance instead
/// would dispose and rebuild every provider in the subtree on each
/// swap — including the vault controller, which would lose its
/// unlocked state, re-lock, and (with biometrics enabled) re-prompt
/// forever: neither fingerprint nor password unlock could ever stick.
class _CurrentDatabase extends Notifier<AppDatabase?> {
  @override
  AppDatabase? build() => null;

  void set(AppDatabase? database) => state = database;
}

final _currentDatabaseProvider =
    NotifierProvider<_CurrentDatabase, AppDatabase?>(_CurrentDatabase.new);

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
  const ForeverNoteBootstrap({
    super.key,
    this.openDatabase = openAppDatabase,
    this.overrides = const [],
  });

  final DatabaseOpener openDatabase;

  /// Extra provider overrides for the app scope (used by tests to
  /// substitute vault storage/crypto without platform channels).
  final List<Override> overrides;

  @override
  State<ForeverNoteBootstrap> createState() => _ForeverNoteBootstrapState();
}

class _ForeverNoteBootstrapState extends State<ForeverNoteBootstrap> {
  /// The one app scope. The bootstrap is the root widget, so it cannot
  /// read an ancestor scope; it owns this container directly and swaps
  /// the database instance through [_currentDatabaseProvider] on
  /// lock/unlock instead of recreating providers.
  late final ProviderContainer _scopeContainer = ProviderContainer(
    overrides: [
      databaseProvider.overrideWith((ref) {
        final database = ref.watch(_currentDatabaseProvider);
        if (database == null) {
          throw StateError('Banco de dados suspenso (cofre trancado).');
        }
        return database;
      }),
      ...widget.overrides,
    ],
  );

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
      _database = database;
      _scopeContainer.read(_currentDatabaseProvider.notifier).set(database);
      setState(() {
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
    // Deliberately keep _currentDatabaseProvider pointing at the now
    // closed instance until the reopen swaps in a fresh one: eager
    // readers (backup session restore, locale settings) resolve
    // databaseProvider at arbitrary times, including while locked,
    // and must not hit a null/throwing provider. This matches the
    // pre-existing semantics where the locked scope held the closed
    // database instance.
    await database?.close();
  }

  Future<void> _reopenDatabase() async {
    final database = await widget.openDatabase();
    if (!mounted) {
      await database.close();
      return;
    }
    _database = database;
    _scopeContainer.read(_currentDatabaseProvider.notifier).set(database);
    setState(() {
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
    final database = _database;
    _database = null;
    if (database != null) {
      unawaited(database.close());
    }
    _scopeContainer.dispose();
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
    if (_loading) {
      return const _DatabaseLoadingApp();
    }
    // Stable scope: the database instance is swapped through
    // _currentDatabaseProvider, never by rekeying a scope — rekeying
    // would recreate every notifier below, including the vault
    // controller, on every unlock.
    return UncontrolledProviderScope(
      container: _scopeContainer,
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
