#!/usr/bin/env python3
"""Verify committed web binaries against tool/web_artifacts.json.

These files execute in the vault origin, so their provenance is pinned
twice: SHA-384 in test/web_security_test.dart (runs in `flutter test`)
and SHA-256 here (runs in the nightly workflow, with upstream-source
notes). A mismatch means the binary changed without a conscious,
reviewed update.

Usage:
    python3 tool/verify_web_artifacts.py          # verify, exit 1 on mismatch
    python3 tool/verify_web_artifacts.py --write  # refresh manifest hashes
                                                  # from the current files
"""
import hashlib
import json
import sys
from pathlib import Path

ROOT = Path(__file__).resolve().parent.parent
MANIFEST = ROOT / "tool" / "web_artifacts.json"


def sha256_of(path: Path) -> str:
    digest = hashlib.sha256()
    with path.open("rb") as handle:
        for chunk in iter(lambda: handle.read(1024 * 1024), b""):
            digest.update(chunk)
    return digest.hexdigest()


def main() -> int:
    manifest = json.loads(MANIFEST.read_text())
    artifacts = manifest["artifacts"]
    write = "--write" in sys.argv[1:]
    failures = 0
    for entry in artifacts:
        path = ROOT / entry["path"]
        if not path.exists():
            print(f"MISSING {entry['path']}")
            failures += 1
            continue
        actual = sha256_of(path)
        if write:
            if actual != entry["sha256"]:
                print(f"UPDATED {entry['path']}: {entry['sha256'][:12]}... -> {actual[:12]}...")
                entry["sha256"] = actual
        elif actual != entry["sha256"]:
            print(
                f"MISMATCH {entry['path']}\n"
                f"  expected {entry['sha256']}\n"
                f"  actual   {actual}\n"
                f"  source:  {entry.get('source', 'unknown')}"
            )
            failures += 1
        else:
            print(f"OK {entry['path']}")
    if write:
        MANIFEST.write_text(json.dumps(manifest, indent=2) + "\n")
        print(f"Wrote {MANIFEST.relative_to(ROOT)}")
        return 0
    if failures:
        print(
            f"{failures} artifact(s) failed verification. If this change "
            "is intentional, refresh with --write and update the SHA-384 "
            "pins in test/web_security_test.dart in the same commit."
        )
        return 1
    print(f"All {len(artifacts)} web artifacts match the manifest.")
    return 0


if __name__ == "__main__":
    sys.exit(main())
