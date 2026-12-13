# Security Policy

## Supported versions

The latest `main` release receives security fixes. Pre-release branches are
supported on a best-effort basis.

## Reporting a vulnerability

Please do not open a public issue for security problems. Report them privately
to **diego.porfirio@gmail.com** with:

- A description of the issue and its impact.
- Steps to reproduce or a proof of concept.
- The affected version, platform, and commit if possible.

You will receive an acknowledgement as soon as possible. Please allow time for a
fix and a coordinated disclosure before publishing details.

## Scope

The threat model and cryptographic design are documented in
[docs/SECURITY.md](docs/SECURITY.md). In particular:

- Backups and sync payloads must remain unreadable without the vault password or
  recovery key.
- The local database must stay encrypted at rest on every supported platform.
- Sync and restore must never silently discard user data.

Compromised devices, malware, keyloggers, and modified builds are outside the
current threat model.
