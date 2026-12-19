#!/usr/bin/env python3
"""Summarizes license files for packages pinned in pubspec.lock."""
import re
from pathlib import Path

CACHE = Path.home() / ".pub-cache" / "hosted" / "pub.dev"


def parse_lock(path=Path("pubspec.lock")):
    packages = {}
    current = None
    for line in path.read_text().splitlines():
        m = re.match(r"^  ([A-Za-z0-9_]+):$", line)
        if m:
            current = m.group(1)
            packages[current] = {}
            continue
        if current is None:
            continue
        if line.startswith("    version: "):
            packages[current]["version"] = line.split('"')[1]
        elif line.strip().startswith("source: "):
            packages[current]["source"] = line.split(":", 1)[1].strip()
    return packages


def find_license(name, version, source):
    if source == "hosted":
        base = CACHE / f"{name}-{version}"
    elif source == "path":
        base = Path("third_party") / name.split("_")[0]
        if not base.exists():
            base = Path("third_party/tesseract_ocr")
    else:
        return "SDK/bundled"
    if not base.exists():
        return "NOT FOUND"
    candidates = sorted(
        path
        for path in base.iterdir()
        if path.is_file() and path.name.upper().startswith(("LICENSE", "COPYING"))
    )
    if not candidates:
        return "NO LICENSE FILE"
    text = candidates[0].read_text(errors="ignore")[:4000]
    lower = text.lower()
    if "apache license" in lower:
        kind = "Apache-2.0"
    elif "mit license" in lower or "permission is hereby granted, free of charge" in lower:
        kind = "MIT"
    elif "redistribution and use in source and binary forms" in lower or ("bsd" in lower and "redistribution" in lower):
        kind = "BSD"
    elif "mozilla public license" in lower:
        kind = "MPL-2.0"
    elif "gnu general public license" in lower:
        kind = "GPL/ LGPL"
    else:
        kind = "Custom/see file"
    return f"{kind} ({candidates[0].name})"


def main():
    packages = parse_lock()
    rows = []
    counts = {}
    for name, data in sorted(packages.items()):
        if data.get("source") not in ("hosted", "path"):
            continue
        license_text = find_license(name, data.get("version", ""), data.get("source"))
        rows.append((name, data.get("version", ""), license_text))
        kind = license_text.split(" ", 1)[0]
        counts[kind] = counts.get(kind, 0) + 1
    print("# Dependency license audit (pubspec.lock)\n")
    print(f"Packages checked: {len(rows)}\n")
    print("| License family | Count |")
    print("|---|---:|")
    for kind, count in sorted(counts.items()):
        print(f"| {kind} | {count} |")
    print("\n| Package | Version | License |")
    print("|---|---|---|")
    for name, version, license_text in rows:
        print(f"| {name} | {version} | {license_text} |")


if __name__ == "__main__":
    main()
