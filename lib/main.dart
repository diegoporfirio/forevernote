import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_riverpod/misc.dart' show Override;

import 'app.dart';
import 'data/app_database.dart';
import 'data/database_bootstrap.dart';
import 'data/database_lifecycle.dart';
import 'data/database_maintenance.dart';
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
/// database instance instead would dispose and rebuild every provider
/// in the subtree on each swap — including the vault controller, which
/// would lose its unlocked state, re-lock, and (with biometrics enabled)
/// re-prompt forever: neither fingerprint nor password unlock could ever
/// stick.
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
    this.resetDatabase = archiveAndResetLocalDatabase,
    this.overrides = const [],
  });

  final DatabaseOpener openDatabase;

  /// Archives an unreadable local database and clears its stored key so the
  /// user can recover and restore a backup instead of staying stuck.
  final Future<String?> Function() resetDatabase;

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
    if (database == null) {
      return;
    }
    try {
      await database.close();
    } finally {
      if (identical(_database, database)) {
        _database = null;
      }
    }
  }

  Future<void> _reopenDatabase() async {
    final previous = _database;
    final database = await widget.openDatabase();
    if (!mounted) {
      await database.close();
      return;
    }
    _database = database;
    _scopeContainer.read(_currentDatabaseProvider.notifier).set(database);
    if (previous != null && !identical(previous, database)) {
      unawaited(previous.close());
    }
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

  Future<void> _resetAndRetry() async {
    setState(() {
      _loading = true;
      _error = null;
    });
    try {
      await widget.resetDatabase();
    } catch (error) {
      if (!mounted) {
        return;
      }
      setState(() {
        _error = error;
        _loading = false;
      });
      return;
    }
    if (!mounted) {
      return;
    }
    await _open();
  }

  @override
  Widget build(BuildContext context) {
    final error = _error;
    if (error != null) {
      return DatabaseErrorApp(
        error: error,
        onRetry: _retry,
        onResetDatabase: _resetAndRetry,
      );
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

/// Returns a user-safe summary of a database startup failure without leaking
/// SQL statements, encryption keys, or stack traces in release builds.
@visibleForTesting
String? safeDatabaseErrorSummary(Object error) {
  if (error is! StateError) {
    return null;
  }
  final message = error.message.trim();
  if (message.isEmpty) {
    return null;
  }
  const safeExactMessages = <String>[
    'A chave do banco local não foi encontrada e já existe um banco criptografado. Restaure um backup (.fnec) para continuar.',
    'Não foi possível ler o banco local com a chave salva. O banco pode estar corrompido ou a chave foi perdida; restaure um backup (.fnec).',
    'SQLCipher não está disponível neste build.',
    'O armazenamento seguro do sistema não está disponível. Assine o aplicativo para criar a chave do banco local.',
    'Chave do banco local com tamanho inválido.',
  ];
  for (final known in safeExactMessages) {
    if (message == known) {
      return AppStrings.tr(known);
    }
  }
  if (message.startsWith(
        'Não foi possível ler a chave do banco local no armazenamento seguro',
      ) ||
      message.startsWith(
        'Não foi possível migrar a chave do banco local para o armazenamento seguro',
      )) {
    final osStatus = RegExp(r'-\d{4,6}').firstMatch(message)?.group(0);
    if (osStatus != null) {
      return AppStrings.tr(
        'O armazenamento seguro do sistema recusou o acesso à chave (código {code}).',
        args: {'code': osStatus},
      );
    }
    return AppStrings.tr(
      'O armazenamento seguro do sistema recusou o acesso à chave do banco local.',
    );
  }
  return null;
}

class DatabaseErrorApp extends StatelessWidget {
  const DatabaseErrorApp({
    super.key,
    required this.error,
    required this.onRetry,
    this.onResetDatabase,
  });

  final Object error;
  final VoidCallback onRetry;
  final Future<void> Function()? onResetDatabase;

  Future<void> _confirmReset(BuildContext context) async {
    final reset = onResetDatabase;
    if (reset == null) {
      return;
    }
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (dialogContext) {
        return AlertDialog(
          title: Text(AppStrings.tr('Recriar banco local?')),
          content: Text(
            AppStrings.tr(
              'O arquivo atual do banco local será movido para uma cópia de segurança na pasta de dados e um novo banco vazio será criado. Os backups no Google Drive não são afetados. Depois, você poderá desbloquear e sincronizar ou restaurar um backup (.fnec).',
            ),
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.of(dialogContext).pop(false),
              child: Text(AppStrings.tr('Cancelar')),
            ),
            FilledButton(
              onPressed: () => Navigator.of(dialogContext).pop(true),
              child: Text(AppStrings.tr('Recriar banco local')),
            ),
          ],
        );
      },
    );
    if (confirmed == true) {
      await reset();
    }
  }

  @override
  Widget build(BuildContext context) {
    final safeSummary = safeDatabaseErrorSummary(error);
    return MaterialApp(
      debugShowCheckedModeBanner: false,
      home: Builder(
        builder: (innerContext) {
          return Scaffold(
            body: Center(
              child: ConstrainedBox(
                constraints: const BoxConstraints(maxWidth: 520),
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
                      if (safeSummary != null) ...[
                        const SizedBox(height: 10),
                        SelectableText(
                          safeSummary,
                          textAlign: TextAlign.center,
                          style: Theme.of(innerContext).textTheme.bodySmall,
                        ),
                      ],
                      // Raw errors can echo driver/SQLite detail (statements
                      // near the database key) — show them only in debug builds.
                      if (kDebugMode && safeSummary == null) ...[
                        const SizedBox(height: 8),
                        SelectableText(
                          error.toString(),
                          textAlign: TextAlign.center,
                        ),
                      ],
                      const SizedBox(height: 16),
                      Text(
                        AppStrings.tr(
                          'Restabeleça um backup criptografado ou verifique o armazenamento seguro do aparelho.',
                        ),
                        textAlign: TextAlign.center,
                      ),
                      const SizedBox(height: 20),
                      Wrap(
                        spacing: 12,
                        runSpacing: 12,
                        alignment: WrapAlignment.center,
                        children: [
                          FilledButton.icon(
                            onPressed: onRetry,
                            icon: const Icon(Icons.refresh, size: 18),
                            label: Text(AppStrings.tr('Tentar novamente')),
                          ),
                          if (onResetDatabase != null)
                            OutlinedButton.icon(
                              onPressed: () => _confirmReset(innerContext),
                              icon: const Icon(
                                Icons.restore_page_outlined,
                                size: 18,
                              ),
                              label: Text(AppStrings.tr('Recriar banco local')),
                            ),
                        ],
                      ),
                    ],
                  ),
                ),
              ),
            ),
          );
        },
      ),
    );
  }
}
