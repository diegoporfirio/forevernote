import 'package:flutter/material.dart';
import 'package:flutter_localizations/flutter_localizations.dart';
import 'package:flutter_quill/flutter_quill.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import 'core/app_config.dart';
import 'core/app_theme.dart';
import 'l10n/app_strings.dart';
import 'features/backup/auto_sync_scope.dart';
import 'features/backup/file_backup_scope.dart';
import 'features/search/search_index_scope.dart';
import 'features/vault/auto_lock_scope.dart';
import 'features/vault/lock_overlay_dismisser.dart';
import 'features/vault/privacy_shield.dart';
import 'providers.dart';

class ForeverNoteApp extends ConsumerWidget {
  const ForeverNoteApp({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final themeMode = ref.watch(themeModeProvider);
    final localeMode =
        ref.watch(localeModeProvider).value ?? AppLocaleMode.system;
    final router = ref.watch(routerProvider);
    final navigatorKey = ref.watch(routerNavigatorKeyProvider);
    return MaterialApp.router(
      title: AppConfig.appName,
      debugShowCheckedModeBanner: false,
      theme: AppTheme.light(),
      darkTheme: AppTheme.dark(),
      themeMode: themeMode,
      routerConfig: router,
      locale: switch (localeMode) {
        AppLocaleMode.system => null,
        AppLocaleMode.en => const Locale('en', 'US'),
        AppLocaleMode.pt => const Locale('pt', 'BR'),
      },
      localeListResolutionCallback: (locales, supported) =>
          resolveAppLocale(locales),
      supportedLocales: const [Locale('en', 'US'), Locale('pt', 'BR')],
      localizationsDelegates: const [
        GlobalMaterialLocalizations.delegate,
        GlobalCupertinoLocalizations.delegate,
        GlobalWidgetsLocalizations.delegate,
        FlutterQuillLocalizations.delegate,
      ],
      builder: (context, child) {
        AppStrings.updateLocale(Localizations.localeOf(context));
        final media = MediaQuery.of(context);
        final clamped = media.copyWith(
          textScaler: media.textScaler.clamp(
            minScaleFactor: 0.9,
            maxScaleFactor: 2.0,
          ),
        );
        return LockOverlayDismisser(
          navigatorKey: navigatorKey,
          child: PrivacyShield(
            child: FileBackupScope(
              child: AutoSyncScope(
                child: AutoLockScope(
                  child: SearchIndexScope(
                    child: MediaQuery(
                      data: clamped,
                      child: child ?? const SizedBox.shrink(),
                    ),
                  ),
                ),
              ),
            ),
          ),
        );
      },
    );
  }
}
