import 'package:drift/native.dart';
import 'package:flutter/material.dart';
import 'package:flutter_localizations/flutter_localizations.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:forevernote/core/app_theme.dart';
import 'package:forevernote/data/app_database.dart';
import 'package:forevernote/features/backup/sync_status_widgets.dart';
import 'package:forevernote/l10n/app_strings.dart';
import 'package:forevernote/providers.dart';
import 'package:intl/date_symbol_data_local.dart';

class _FakeBackupController extends BackupController {
  _FakeBackupController(this._initial);

  final BackupState _initial;

  @override
  BackupState build() => _initial;
}

class _ChipCase {
  const _ChipCase(
    this.name,
    this.state, {
    this.online = true,
    this.compact = false,
    required this.label,
    required this.icon,
  });

  final String name;
  final BackupState state;
  final bool online;
  final bool compact;
  final String label;
  final IconData icon;
}

class _BadgeCase {
  const _BadgeCase(
    this.name,
    this.state,
    this.updatedAt,
    this.label,
    this.icon,
  );

  final String name;
  final BackupState state;
  final DateTime updatedAt;
  final String label;
  final IconData icon;
}

Note _note(DateTime updatedAt) => Note(
  id: 1,
  title: 'Nota',
  content: '[]',
  plainText: 'Nota',
  isPinned: false,
  isTrashed: false,
  createdAt: DateTime(2026, 12, 1),
  updatedAt: updatedAt,
  revision: 1,
);

Future<void> _pumpStatusWidget(
  WidgetTester tester, {
  required AppDatabase database,
  required BackupState state,
  required Widget child,
  bool online = true,
}) async {
  await tester.pumpWidget(
    ProviderScope(
      overrides: [
        databaseProvider.overrideWithValue(database),
        backupControllerProvider.overrideWith(
          () => _FakeBackupController(state),
        ),
        connectivityProvider.overrideWith((ref) => Stream<bool>.value(online)),
      ],
      child: MaterialApp(
        theme: AppTheme.light(),
        locale: const Locale('pt', 'BR'),
        supportedLocales: const [Locale('pt', 'BR'), Locale('en', 'US')],
        localizationsDelegates: const [
          GlobalMaterialLocalizations.delegate,
          GlobalCupertinoLocalizations.delegate,
          GlobalWidgetsLocalizations.delegate,
        ],
        home: Scaffold(body: Center(child: child)),
      ),
    ),
  );
  await tester.pump();
  await tester.pump(const Duration(milliseconds: 300));
}

Future<void> _finish(WidgetTester tester) async {
  await tester.pumpWidget(const SizedBox.shrink());
  await tester.pump(const Duration(milliseconds: 100));
}

void main() {
  setUpAll(() async {
    await initializeDateFormatting();
  });
  setUp(() => AppStrings.updateLocale(const Locale('pt', 'BR')));
  tearDown(() => AppStrings.updateLocale(const Locale('en', 'US')));

  final lastSync = DateTime(2026, 12, 20, 10, 30);
  final chipCases = <_ChipCase>[
    _ChipCase(
      'synced',
      BackupState(configured: true, connected: true, lastSyncAt: lastSync),
      label: 'Tudo sincronizado',
      icon: Icons.cloud_done_outlined,
    ),
    _ChipCase(
      'syncing',
      BackupState(
        configured: true,
        connected: true,
        busy: true,
        lastSyncAt: lastSync,
      ),
      label: 'Sincronizando…',
      icon: Icons.cloud_sync_outlined,
    ),
    _ChipCase(
      'pending',
      BackupState(
        configured: true,
        connected: true,
        pendingChanges: true,
        lastSyncAt: lastSync,
      ),
      label: 'Alterações pendentes',
      icon: Icons.cloud_upload_outlined,
    ),
    _ChipCase(
      'offline',
      BackupState(configured: true, connected: true, lastSyncAt: lastSync),
      online: false,
      label: 'Sem internet — sincroniza depois',
      icon: Icons.cloud_off_outlined,
    ),
    _ChipCase(
      'error',
      BackupState(
        configured: true,
        connected: true,
        error: 'falha de rede',
        lastSyncAt: lastSync,
      ),
      label: 'Erro ao sincronizar',
      icon: Icons.cloud_off_outlined,
    ),
    _ChipCase(
      'localOnly',
      const BackupState(configured: false),
      label: 'Somente local',
      icon: Icons.phonelink_off_outlined,
    ),
    _ChipCase(
      'synced compact',
      BackupState(configured: true, connected: true, lastSyncAt: lastSync),
      compact: true,
      label: 'Sincronizado',
      icon: Icons.cloud_done_outlined,
    ),
  ];

  for (final chipCase in chipCases) {
    testWidgets('SyncStatusChip shows the ${chipCase.name} variant', (
      tester,
    ) async {
      final database = AppDatabase(NativeDatabase.memory());
      addTearDown(database.close);

      await _pumpStatusWidget(
        tester,
        database: database,
        state: chipCase.state,
        online: chipCase.online,
        child: SyncStatusChip(compact: chipCase.compact),
      );
      await tester.pumpAndSettle();

      expect(find.byType(SyncStatusChip), findsOneWidget);
      expect(find.text(chipCase.label), findsOneWidget);
      expect(find.byIcon(chipCase.icon), findsOneWidget);

      await _finish(tester);
    });
  }

  testWidgets('SyncStatusChip tooltip shows the last sync time', (
    tester,
  ) async {
    final database = AppDatabase(NativeDatabase.memory());
    addTearDown(database.close);

    await _pumpStatusWidget(
      tester,
      database: database,
      state: BackupState(
        configured: true,
        connected: true,
        lastSyncAt: lastSync,
      ),
      child: const SyncStatusChip(),
    );
    await tester.pumpAndSettle();

    final tooltip = tester.widget<Tooltip>(
      find.descendant(
        of: find.byType(SyncStatusChip),
        matching: find.byType(Tooltip),
      ),
    );
    expect(tooltip.message, contains('Última sincronização:'));

    await _finish(tester);
  });

  testWidgets('SyncStatusChip tooltip explains the local-only state', (
    tester,
  ) async {
    final database = AppDatabase(NativeDatabase.memory());
    addTearDown(database.close);

    await _pumpStatusWidget(
      tester,
      database: database,
      state: const BackupState(configured: false),
      child: const SyncStatusChip(),
    );
    await tester.pumpAndSettle();

    final tooltip = tester.widget<Tooltip>(
      find.descendant(
        of: find.byType(SyncStatusChip),
        matching: find.byType(Tooltip),
      ),
    );
    expect(
      tooltip.message,
      'As notas ficam neste aparelho e serão sincronizadas quando o Drive estiver conectado.',
    );

    await _finish(tester);
  });

  testWidgets('SyncStatusChip shows the pending dot while syncing', (
    tester,
  ) async {
    final database = AppDatabase(NativeDatabase.memory());
    addTearDown(database.close);

    await _pumpStatusWidget(
      tester,
      database: database,
      state: BackupState(
        configured: true,
        connected: true,
        busy: true,
        pendingChanges: true,
        lastSyncAt: lastSync,
      ),
      child: const SyncStatusChip(),
    );
    await tester.pumpAndSettle();

    expect(find.text('Sincronizando…'), findsOneWidget);
    expect(find.byIcon(Icons.circle), findsOneWidget);

    await _finish(tester);
  });

  testWidgets('SyncStatusChip shows the sync percentage when known', (
    tester,
  ) async {
    final database = AppDatabase(NativeDatabase.memory());
    addTearDown(database.close);

    await _pumpStatusWidget(
      tester,
      database: database,
      state: BackupState(
        configured: true,
        connected: true,
        busy: true,
        progress: 0.4,
        lastSyncAt: lastSync,
      ),
      child: const SyncStatusChip(),
    );
    await tester.pumpAndSettle();

    expect(find.text('Sincronizando…'), findsOneWidget);
    expect(find.text('40%'), findsOneWidget);

    await _finish(tester);
  });

  testWidgets('SyncStatusChip shows the unresolved conflict count', (
    tester,
  ) async {
    final database = AppDatabase(NativeDatabase.memory());
    addTearDown(database.close);
    final noteId = await database.createNote(title: 'Nota em conflito');
    await database.recordNoteConflict(
      noteId: noteId,
      localTitle: 'Nota em conflito',
      localContent: '[{"insert":"local\\n"}]',
      remoteTitle: 'Nota em conflito',
      remoteContent: '[{"insert":"remoto\\n"}]',
    );

    await _pumpStatusWidget(
      tester,
      database: database,
      state: BackupState(
        configured: true,
        connected: true,
        lastSyncAt: lastSync,
      ),
      child: const SyncStatusChip(),
    );
    await tester.pumpAndSettle();

    expect(find.text('Tudo sincronizado'), findsOneWidget);
    expect(find.byIcon(Icons.warning_amber_rounded), findsOneWidget);
    expect(find.text('1'), findsOneWidget);

    await _finish(tester);
  });

  final badgeCases = <_BadgeCase>[
    _BadgeCase(
      'synced',
      BackupState(configured: true, connected: true, lastSyncAt: lastSync),
      DateTime(2026, 12, 20, 9),
      'Sincronizada',
      Icons.cloud_done_outlined,
    ),
    _BadgeCase(
      'pending',
      BackupState(configured: true, connected: true, lastSyncAt: lastSync),
      DateTime(2026, 12, 20, 12),
      'Pendente',
      Icons.cloud_upload_outlined,
    ),
    _BadgeCase(
      'localOnly',
      const BackupState(configured: false),
      DateTime(2026, 12, 20, 9),
      'Somente local',
      Icons.cloud_off_outlined,
    ),
  ];

  for (final badgeCase in badgeCases) {
    testWidgets('NoteSyncBadge shows the ${badgeCase.name} variant', (
      tester,
    ) async {
      final database = AppDatabase(NativeDatabase.memory());
      addTearDown(database.close);

      await _pumpStatusWidget(
        tester,
        database: database,
        state: badgeCase.state,
        child: NoteSyncBadge(note: _note(badgeCase.updatedAt)),
      );
      await tester.pumpAndSettle();

      expect(find.byType(NoteSyncBadge), findsOneWidget);
      expect(find.text(badgeCase.label), findsOneWidget);
      expect(find.byIcon(badgeCase.icon), findsOneWidget);

      await _finish(tester);
    });
  }

  testWidgets('NoteSyncBadge tooltip names the note status', (tester) async {
    final database = AppDatabase(NativeDatabase.memory());
    addTearDown(database.close);

    await _pumpStatusWidget(
      tester,
      database: database,
      state: BackupState(
        configured: true,
        connected: true,
        lastSyncAt: lastSync,
      ),
      child: NoteSyncBadge(note: _note(DateTime(2026, 12, 20, 9))),
    );
    await tester.pumpAndSettle();

    final tooltip = tester.widget<Tooltip>(
      find.descendant(
        of: find.byType(NoteSyncBadge),
        matching: find.byType(Tooltip),
      ),
    );
    expect(
      tooltip.message,
      'Estado desta nota no backup em nuvem: Sincronizada',
    );

    await _finish(tester);
  });
}
