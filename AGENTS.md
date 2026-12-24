# ForeverNote project instructions

## Testing

- **Every feature needs unit tests.** A feature, fix, or behavior change is only
  complete with tests covering the main path and the relevant error cases.
- If you change existing code that has no tests, add the coverage in the same
  change.
- Isolate external integrations (Google Drive/OAuth, platform plugins, secure
  storage, notifications) behind fakes or mocks. Document anything that cannot be
  automated as a manual/integration check.
- Run before finishing:

```bash
fvm dart format --set-exit-if-changed lib test integration_test
fvm flutter analyze --no-pub
fvm flutter test --no-pub
fvm flutter test integration_test/app_test.dart -d macos   # UI/flow changes
```

## Dependencies

- Keep every dependency at the latest version compatible with the pinned
  Flutter SDK. Do **not** upgrade Flutter itself unless the user explicitly asks
  for it.
- Run `fvm flutter pub outdated` before finishing. Update direct dependencies
  when a compatible newer version exists; keep `pubspec.lock` committed.
- Fix analyzer deprecation warnings instead of suppressing them. Suppress only
  when the replacement requires a newer Flutter SDK, and document why.
- Prefer APIs that are not deprecated in the current SDK and package versions.

## Environment

- Flutter 3.47.9 via FVM (`.fvmrc`).
- The native database is encrypted with SQLCipher. The web database uses
  SQLite3MultipleCiphers with a key derived from the vault master key; it never
  stores the key.
- Never delete or modify a user's real vault in tests. Use test namespaces
  (`VaultStorage(namespace: 'forevernote.test.vault')`) and in-memory databases.
- Never commit without asking the user for the version/issue first, unless the user explicitly asks for autonomous work with commits (then use the current project version in the commit message).
- Code comments, documentation, README, and commit messages are in English.
  User-facing strings are localized in English and Brazilian Portuguese.

## Branching

- `main` is stable and only receives merged releases.
- `dev` integrates every feature before `main`.
- Create `feature/<name>` from `dev` for each feature and merge it back with a
  merge commit. Do not work directly on `main`.
- Use Conventional Commits, for example `feat(sync): ...`, `fix(vault): ...`.

## Android test builds

- **Always** build Android test/device APKs as profile AOT with the OAuth
  dart-defines:

  ```bash
  fvm flutter build apk --profile --dart-define-from-file=dart_defines.json
  ```

- Never generate a debug JIT APK for device testing (much slower), and never
  build an APK without `dart_defines.json` (the OAuth client IDs are compiled
  out and Google Drive appears as not configured).
- Copy the artifact to `build/dist/ForeverNote-<version>.apk` and
  `~/Desktop/ForeverNote-<version>.apk`.

## Release artifacts

- Whenever final release builds are generated, copy the versioned artifacts to
  the user's Desktop (`~/Desktop`) in addition to keeping them in `build/dist/`.
  For example:
  `cp build/dist/ForeverNote-<version>.apk build/dist/ForeverNote-<version>-macos.zip ~/Desktop/`.

## Web builds and Tailscale deployment

- **Whenever the user asks for the web build** (including simply "web") **or
  asks to generate versions/release artifacts**, always compile the release web
  build with the OAuth dart-defines and deploy it to the Tailscale-served site:
  ```bash
  fvm flutter build web --release --dart-define-from-file=dart_defines.json
  rsync -a --delete build/web/ "$HOME/.local/share/forevernote-web/site/"
  ```
- The site is served by the LaunchAgent `com.diegoporfirio.forevernote-web`
  (`server.py` on `127.0.0.1:3000`) and exposed through Tailscale Funnel at
  `https://mac-mini-de-diego.tail4034e4.ts.net/`. Static file replacements do
  not require restarting the server; verify the new version is live with:
  ```bash
  curl -s https://mac-mini-de-diego.tail4034e4.ts.net/version.json
  ```
- As with other releases, refresh `build/dist/ForeverNote-<version>-web.zip`,
  copy it to `~/Desktop/`, and clean intermediate build files afterwards.

## Disk cleanup

- **Always clean old build artifacts before finishing a task** that ran
  builds or tests (`.dart_tool/flutter_build` and `build/` intermediates
  grow to tens of GB). Remove only regenerable caches and intermediates,
  preserving the versioned release artifacts in `build/dist/`:

  ```bash
  rm -rf .dart_tool/flutter_build .dart_tool/hooks_runner .dart_tool/build .dart_tool/build_resolvers android/.gradle
  find build -mindepth 1 -maxdepth 1 ! -name 'dist' -exec rm -rf {} +
  ```

- Do **not** use a bare `fvm flutter clean`: it deletes `build/` entirely,
  including `build/dist/` release artifacts (which may not be
  reproducible without the release signing key). The surgical cleanup
  above is the default.
- Preserve at all times: `build/dist/` artifacts, the copies on
  `~/Desktop`, `pubspec.lock`, and any real user/vault data. Never delete
  shared caches (`~/.pub-cache`, `~/.gradle`, the FVM Flutter SDK,
  Xcode DerivedData) without asking the user first.
- If disk usage is high (>90% full), check with `df -h .` and
  `du -sh build .dart_tool build/dist` before deleting anything.

## Useful commands

```bash
fvm flutter run -d macos
fvm flutter run -d chrome
fvm flutter build macos --debug
fvm flutter build apk --profile --dart-define-from-file=dart_defines.json   # Android test/device build
fvm flutter build apk --release --dart-define-from-file=dart_defines.json   # official signed build
fvm flutter build ios --debug --no-codesign
fvm flutter build web --release
fvm dart run build_runner build   # after changing Drift tables
```
