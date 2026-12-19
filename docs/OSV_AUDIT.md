# OSV dependency audit

Run on 2026-12-19 with `python3 tool/osv_audit.py` against all 242 hosted
packages pinned in `pubspec.lock` (ecosystem `Pub`):

```json
{
  "packages": 242,
  "findings": []
}
```

No known OSV vulnerabilities were reported for the locked versions at the time
of the query. Re-run before publishing a release.
