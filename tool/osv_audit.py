#!/usr/bin/env python3
"""Queries OSV for every hosted package pinned in pubspec.lock."""
import concurrent.futures
import json
import re
import sys
import urllib.request
from pathlib import Path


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
    return {
        name: data
        for name, data in packages.items()
        if data.get("source") == "hosted" and "version" in data
    }


def query(name, version):
    payload = json.dumps(
        {"package": {"ecosystem": "Pub", "name": name}, "version": version}
    ).encode()
    request = urllib.request.Request(
        "https://api.osv.dev/v1/query",
        data=payload,
        headers={"Content-Type": "application/json"},
    )
    try:
        with urllib.request.urlopen(request, timeout=30) as response:
            data = json.load(response)
        return name, version, data.get("vulns", [])
    except Exception as error:  # pragma: no cover - network errors
        return name, version, [{"id": f"ERROR: {error}"}]


def main():
    packages = parse_lock()
    findings = []
    with concurrent.futures.ThreadPoolExecutor(max_workers=8) as pool:
        futures = [pool.submit(query, name, data["version"]) for name, data in packages.items()]
        for future in concurrent.futures.as_completed(futures):
            name, version, vulns = future.result()
            for vuln in vulns:
                findings.append(
                    {
                        "package": name,
                        "version": version,
                        "id": vuln.get("id"),
                        "summary": vuln.get("summary"),
                    }
                )
    findings.sort(key=lambda item: (item["package"], str(item["id"])))
    print(json.dumps({"packages": len(packages), "findings": findings}, indent=2))
    return 1 if any(not str(item["id"]).startswith("ERROR:") for item in findings) else 0


if __name__ == "__main__":
    sys.exit(main())
