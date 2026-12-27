// Public provider barrel.
//
// Feature code can keep importing `providers.dart`; the implementations
// live in smaller files grouped by area. Every file that defines
// top-level providers is re-exported here so the barrel stays the single
// import surface for providers (direct imports from owning files remain
// fine too).
export 'core/app_providers.dart';
export 'features/backup/backup_controller.dart';
export 'features/backup/file_backup_settings.dart';
export 'features/backup/sync_status.dart';
export 'features/habits/habit_providers.dart';
export 'features/home/home_checklist.dart';
export 'features/home/home_providers.dart';
export 'features/notes/notes_bulk_actions.dart';
export 'features/notes/notes_providers.dart';
export 'features/settings/settings_providers.dart';
export 'router.dart';
export 'security/biometric_auth.dart';
export 'security/vault_controller.dart';
export 'services/security/screen_security.dart';
export 'services/service_providers.dart';
