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

## Release artifacts

- Whenever final release builds are generated, copy the versioned artifacts to
  the user's Desktop (`~/Desktop`) in addition to keeping them in `build/dist/`.
  For example:
  `cp build/dist/ForeverNote-<version>.apk build/dist/ForeverNote-<version>-macos.zip ~/Desktop/`.

## Useful commands

```bash
fvm flutter run -d macos
fvm flutter run -d chrome
fvm flutter build macos --debug
fvm flutter build apk --debug
fvm flutter build apk --release
fvm flutter build ios --debug --no-codesign
fvm flutter build web --release
fvm dart run build_runner build   # after changing Drift tables
```
