/// Configurações estáticas do aplicativo.
///
/// Os IDs do Google Cloud são injetados em tempo de build com `--dart-define`,
/// por exemplo:
///
/// ```
/// flutter run -d macos \
///   --dart-define=GOOGLE_MACOS_CLIENT_ID=...apps.googleusercontent.com
/// ```
///
/// Veja `docs/GOOGLE_DRIVE_SETUP.md` para o passo a passo completo.
class AppConfig {
  const AppConfig._();

  static const String appName = 'ForeverNote';
  static const String appTagline = 'Suas notas, para sempre.';
  static const String appVersion = '0.12.0';

  static const String googleAndroidClientId = String.fromEnvironment(
    'GOOGLE_ANDROID_CLIENT_ID',
  );
  static const String googleIosClientId = String.fromEnvironment(
    'GOOGLE_IOS_CLIENT_ID',
  );
  static const String googleMacosClientId = String.fromEnvironment(
    'GOOGLE_MACOS_CLIENT_ID',
  );
  static const String googleWebClientId = String.fromEnvironment(
    'GOOGLE_WEB_CLIENT_ID',
  );
  static const String googleDesktopClientId = String.fromEnvironment(
    'GOOGLE_DESKTOP_CLIENT_ID',
  );
  static const String googleDesktopClientSecret = String.fromEnvironment(
    'GOOGLE_DESKTOP_CLIENT_SECRET',
  );

  /// Escopo mínimo do Drive: o app só enxerga arquivos que ele mesmo criou.
  static const String driveScope = 'https://www.googleapis.com/auth/drive.file';

  static const String driveFolderName = 'ForeverNote';
  static const String driveVaultFileName = 'vault.json';
  static const String driveSyncManifestFileName = 'sync-manifest.fnmn';
  static const String driveSnapshotsFolderName = 'snapshots';
  static const String driveDeltasFolderName = 'deltas';

  /// Nome do arquivo de backup local, sem extensão.
  static const String backupFilePrefix = 'forevernote-backup';

  static bool get hasDesktopClientId =>
      googleDesktopClientId.isNotEmpty && googleDesktopClientSecret.isNotEmpty;

  static bool get hasGoogleClientId =>
      googleWebClientId.isNotEmpty ||
      googleAndroidClientId.isNotEmpty ||
      googleIosClientId.isNotEmpty ||
      googleMacosClientId.isNotEmpty ||
      hasDesktopClientId;

  static bool get driveConfigured => hasGoogleClientId;
}
