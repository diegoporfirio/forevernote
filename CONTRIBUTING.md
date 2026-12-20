# Contributing to ForeverNote

Thanks for your interest in improving ForeverNote. This guide keeps the project consistent and safe for everyone.

## Branch model

- `main` — stable, released code. Only maintainers merge into `main`.
- `dev` — integration branch. Every feature is merged here first.
- `feature/<short-name>` — one branch per feature or fix, created from `dev`.
- `history/<name>` — imported historical snapshots that should not pollute the main history.

Open pull requests against `dev`, never against `main`.

## Commit messages

Use Conventional Commits in English:

```
feat: add automatic sync on resume
fix: keep attachments when a remote snapshot omits them
docs: document the recovery-point flow
test: cover same-second edit and delete conflicts
chore: update dependencies
```

Keep commits focused. A feature branch may contain several commits, but each commit should build and pass the tests relevant to its change.

## Development workflow

> This repository uses Git's SHA-256 object format (GitHub preview). Use a
> recent Git client (2.41 or newer) and a recent `actions/checkout` in CI.

```bash
fvm use 3.47.9
fvm flutter pub get
fvm flutter run -d macos
```

Before opening a pull request:

```bash
fvm dart format --set-exit-if-changed lib test integration_test
fvm flutter analyze --no-pub
fvm flutter test --no-pub
fvm flutter test integration_test/app_test.dart -d macos   # when UI or flow changes
```

## Tests

Every feature or behavior change must include tests for the main path and relevant error cases. External integrations (Google Drive, notifications, platform plugins) must be isolated behind interfaces and tested with fakes when possible.

## Localization

- User-facing Portuguese source strings and their English translations live in
  `lib/l10n/app_strings.dart` and `lib/l10n/app_strings_en.dart` (Dart maps, not
  ARB files) and are resolved with `AppStrings.tr` / `context.tr`.
- Every new source string must be added to the English map; `test/app_strings_test.dart`
  enforces complete coverage.
- Do not hardcode user-facing text in widgets.
- Code comments and documentation are written in English.

## Security and data safety

- Never commit `dart_defines.json`, OAuth secrets, signing keys, or real vault data.
- Do not weaken encryption, key storage, or backup authentication.
- Changes to sync, backup, restore, or the database schema require tests that prove data is not lost.
- Report vulnerabilities privately as described in [SECURITY.md](SECURITY.md).

## Pull request checklist

- [ ] The change is focused and linked to an issue when applicable.
- [ ] Tests were added or updated.
- [ ] `dart format`, `flutter analyze`, and `flutter test` pass.
- [ ] User-facing strings are localized.
- [ ] Comments and documentation are in English.
- [ ] No secrets or local configuration files are included.
