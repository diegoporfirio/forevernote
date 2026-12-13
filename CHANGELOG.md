# Changelog

All notable changes to this project are documented here. The format is based on
[Keep a Changelog](https://keepachangelog.com/en/1.1.0/) and this project
adheres to [Semantic Versioning](https://semver.org/spec/v2.0.0.html).

## [Unreleased]

### Added

- English and Brazilian Portuguese localization, defaulting to the device locale.
- Professional repository structure, contribution guide, security policy, and CI.
- Automatic sync while the app is open.
- Delete-all-data flow with an uppercase `DELETE` confirmation.
- Sync delta retention and rollback detection.
- Web clipper and note reminders.

## [0.12.0] - 2026-12-13

### Added

- Encrypted web database using SQLite3MultipleCiphers (WASM), with a key derived
  from the vault master key and kept only in memory.
- Automatic recovery points before sync and restore.
- Note version history with restore.
- Automatic sync on open/resume.
- Configurable full-snapshot retention.
- Sealed-upload validation and download size verification for Google Drive.

### Changed

- Remote deletions now move notes to the local trash instead of deleting them.
- Attachments are merged and never removed by an incomplete remote snapshot.
- Conflict detection tolerates same-second edits.

### Fixed

- Interrupted native and web database migrations are recovered without data loss.
- Release builds refuse to store the database key outside secure storage.
- Note history ordering for edits made within the same second.

## [0.11.0] - 2026-12-12

### Added

- Incremental multi-device sync through encrypted delta files.
- Conflict copies, tombstones, and new-device bootstrap from a full snapshot.
- Note templates, sharing, Evernote/Markdown/HTML import, and PDF export.
