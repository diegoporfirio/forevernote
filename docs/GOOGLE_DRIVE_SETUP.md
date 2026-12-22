# Google Drive setup

ForeverNote uses the **`drive.file`** scope, which is non-sensitive: the app can
only see and modify files it created itself, inside a visible `ForeverNote`
folder. Broad Drive access and a security audit are not required.

## 1. Create the Google Cloud project

1. Open <https://console.cloud.google.com/> and create a project (for example,
   `ForeverNote`).
2. In **APIs & Services → Library**, enable the **Google Drive API**.
3. In **APIs & Services → OAuth consent screen**:
   - User type: **External**.
   - App name: `ForeverNote`.
   - Support email and developer contact information.
   - Scopes: add only `https://www.googleapis.com/auth/drive.file`.
   - Test users: add your Google account while testing. In **Testing** mode only
     accounts on the test-user list can authorize the app; other accounts see
     **“Access blocked: ForeverNote has not completed the Google verification
     process”**.
4. When ready, publish the app to **Production** (Google Auth Platform →
   **Audience** → **Publish app**, or OAuth consent screen → **Publish app**).
   In **Testing** mode the Google refresh token expires after 7 days; in
   production it stays valid. Because the scope is non-sensitive, verification
   is basic and does not require a security audit; unverified production builds
   may still show the “Google hasn’t verified this app” warning until brand
   verification is complete.

## 2. Create the OAuth clients

Create one client per platform in **APIs & Services → Credentials → Create
credentials → OAuth client ID**.

### Web

- Type: **Web application**.
- Authorized JavaScript origins:
  - `http://localhost:8080` (and the port used by `flutter run -d chrome`);
  - the production domain, for example `https://app.example.com`.
- No redirect URI is required.
- Put the ID in `GOOGLE_WEB_CLIENT_ID`.
- The web build stores the short-lived Drive access token (`drive.file`) in
  browser secure storage until it expires and renews it automatically from the
  next click or key interaction; Google requires an active Google session and
  prior consent for renewal. Explicit Disconnect clears it.

### Android

- Type: **Android**.
- Package name: `com.forevernote`.
- SHA-1 of the debug certificate and of the release certificate (Play App
  Signing).
- Optionally set `GOOGLE_ANDROID_CLIENT_ID`. If you use `google-services.json`,
  the plugin can discover the client from the package/signature.

### iOS

- Type: **iOS**.
- Bundle ID: `com.forevernote`.
- Put the ID in `GOOGLE_IOS_CLIENT_ID`.
- In Xcode, under **Info → URL Types**, add the reversed client ID scheme:
  `com.googleusercontent.apps.XXXX` (the client ID without the
  `.apps.googleusercontent.com` suffix).
- Also add to `Info.plist`:
  ```xml
  <key>GIDClientID</key>
  <string>YOUR_IOS_CLIENT_ID</string>
  ```
- The reversed URL scheme is required for the browser to return to the app.

### macOS

- Type: **iOS** (the macOS plugin reuses the iOS client) or **Desktop**,
  depending on your configuration.
- Bundle ID: the one in `macos/Runner/Configs/AppInfo.xcconfig`
  (`com.forevernote`).
- Put the ID in `GOOGLE_MACOS_CLIENT_ID`.
- Add the reversed scheme under **URL Types** in `Info.plist`.
- Network and user-selected file entitlements are already configured. For
  Keychain to work, sign the app with your development team; the Keychain
  Sharing entitlement (`keychain-access-groups`) in
  `macos/Runner/*.entitlements` must include both
  `$(AppIdentifierPrefix)com.forevernote` and
  `$(AppIdentifierPrefix)com.google.GIDSignIn` (the Google Sign-In SDK stores
  its auth session in the Keychain). Without signing, ForeverNote falls back for
  public metadata and disables quick unlock, and Google sign-in fails with a
  keychain error.

### Windows (desktop)

- Type: **Desktop app**.
- The flow uses the browser with a loopback redirect
  (`http://localhost:<port>`), without the `google_sign_in` plugin.
- Copy **Client ID** and **Client Secret** to `GOOGLE_DESKTOP_CLIENT_ID` and
  `GOOGLE_DESKTOP_CLIENT_SECRET`.
- The client secret of an installed app is not confidential; it only identifies
  the OAuth client. It is compiled into the distributed Windows binary and
  anyone can extract it, so treat it as public:
  - Restrict the OAuth client in the Google Cloud console: the Drive API
    is the only API it needs, and the app requests only the `drive.file`
    scope (it can only see files it created itself).
  - Set a quota/alert on the client so leaked-secret abuse is visible.
  - Rotate the secret (create a new one, rebuild, revoke the old) if
    abuse appears; rotating is a rebuild, not a data migration, because
    refresh tokens live in each user's OS secure storage.

## 3. Fill in the dart-defines

Copy the example:

```bash
cp dart_defines.example.json dart_defines.json
```

Fill in the values and run:

```bash
fvm flutter run -d macos --dart-define-from-file=dart_defines.json
```

For builds:

```bash
fvm flutter build apk --release --dart-define-from-file=dart_defines.json
fvm flutter build ipa --release --dart-define-from-file=dart_defines.json
fvm flutter build macos --release --dart-define-from-file=dart_defines.json
fvm flutter build windows --release --dart-define-from-file=dart_defines.json
fvm flutter build web --release --dart-define-from-file=dart_defines.json
```

Pass `--dart-define-from-file=dart_defines.json` to Android/iOS/macOS/web
debug and profile test builds as well: builds without it compile the OAuth
client IDs out and show Google Drive as not configured (local backups still
work). Debug JIT builds are also much slower than profile/release AOT builds.

## 4. How backup works

- The app creates `ForeverNote/` and `ForeverNote/snapshots` at the root of the
  user's Drive.
- `vault.json` contains the public vault metadata (Argon2id parameters and the
  wrapped master key).
- Each backup is a `forevernote-YYYYMMDD-HHMMSS.fnec` file with an authenticated
  header and a compressed payload sealed with AES-256-GCM.
- `sync-manifest.fnmn` is a sealed manifest used to detect rollback. It contains
  a monotonic sequence and snapshot/delta counts, not note content.
- Sync deltas are stored in `ForeverNote/deltas`.
- The backup list uses `files.list` inside the snapshots folder. No other Drive
  content is accessible to the app.

## 5. Common problems

| Symptom | Likely cause |
|---|---|
| “Google Drive is not configured in this build” | Missing dart-defines or the build was made without them. |
| `redirect_uri_mismatch` on Windows | The OAuth client is not a Desktop client or the loopback port is blocked. |
| Refresh token expires after 7 days | The consent screen is still in **Testing**. Publish it to production. |
| “Access blocked: ForeverNote has not completed the Google verification process” (“O app não concluiu o processo de verificação do Google”) | The OAuth consent screen is in **Testing** and the signed-in account is not a **Test user**, or the app was not published to **Production**. Add the account under **Test users** (or publish the app) in Google Auth Platform → **Audience**; the `drive.file` scope does not require a security audit. |
| The Google consent screen opens as soon as the app starts | The app does not open Google sign-in or consent on startup. On Android it restores Drive through `AuthorizationClient.authorizationForScopes` without an account and with `promptIfUnauthorized: false`, so Credential Manager's bottom sheet is never shown; only pressing **Connect Google Drive** opens Google UI. After **Disconnect**, startup restore stays off until you connect again. |
| “Use the Google button to sign in” on the web | Browser sign-in must start from the official Google Identity Services button, then Drive must be authorized. |
| “App not verified” warning | Normal until basic verification is complete; the `drive.file` scope does not require a security audit. |
| Empty list on another account | Each account has its own `ForeverNote` folder; a backup belongs to the account that created it. |
| macOS sign-in does not open | Check the reversed URL scheme and the Keychain entitlement. |
| Rollback error after restoring a backup | Create a new backup or sync once with rollback checking disabled to rebuild the manifest. |
