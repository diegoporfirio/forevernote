/// Static application configuration.
///
/// Google Cloud IDs are injected at build time with `--dart-define`,
/// for example:
///
/// ```
/// flutter run -d macos \
///   --dart-define=GOOGLE_MACOS_CLIENT_ID=...apps.googleusercontent.com
/// ```
///
/// See `docs/GOOGLE_DRIVE_SETUP.md` for the complete walkthrough.
class AppConfig {
  const AppConfig._();

  static const String appName = 'ForeverNote';
  static const String appTagline = 'Your notes, forever.';
  static const String appVersion = '0.22.41';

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

  /// Desktop (Windows loopback) OAuth client secret.
  ///
  /// Installed-app secrets cannot be kept confidential: this value is
  /// compiled into the Windows binary and is extractable by anyone.
  /// Google treats it as a public client identifier; protection comes
  /// from the minimal `drive.file` scope, per-user consent, refresh
  /// tokens kept in secure storage, and restricting this OAuth client
  /// in the Google Cloud console. See `docs/GOOGLE_DRIVE_SETUP.md`;
  /// rotate the secret if abuse appears.
  static const String googleDesktopClientSecret = String.fromEnvironment(
    'GOOGLE_DESKTOP_CLIENT_SECRET',
  );

  /// Minimal Drive scope: the app only sees files it created itself.
  static const String driveScope = 'https://www.googleapis.com/auth/drive.file';

  static const String driveFolderName = 'ForeverNote';
  static const String driveVaultFileName = 'vault.json';
  static const String driveSyncManifestFileName = 'sync-manifest.fnmn';
  static const String driveSnapshotsFolderName = 'snapshots';
  static const String driveDeltasFolderName = 'deltas';
  static const String driveBlobsFolderName = 'blobs';
  static const String driveNotesFolderName = 'notes';
  static const int defaultBlobCacheLimitMb = 1024;

  /// Name of the local backup file, without extension.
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
