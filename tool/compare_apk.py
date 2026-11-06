#!/usr/bin/env python3
"""Inventory and compare APK ZIP members without executing the APKs."""

from __future__ import annotations

import argparse
import hashlib
import json
import re
import zipfile
from collections import Counter
from pathlib import Path
from typing import Any


DOMAINS = {
    "assets": lambda p: p.startswith("assets/"),
    "dex": lambda p: bool(re.fullmatch(r"classes(?:\d+)?\.dex", p)),
    "native": lambda p: p.startswith("lib/") and p.endswith(".so"),
    "resources": lambda p: p.startswith(("res/", "resources.arsc")),
    "manifest": lambda p: p == "AndroidManifest.xml",
    "signature": lambda p: p.startswith("META-INF/"),
}


def sha256_bytes(data: bytes) -> str:
    return hashlib.sha256(data).hexdigest()


def apk_inventory(path: Path) -> dict[str, Any]:
    digest = hashlib.sha256()
    with path.open("rb") as stream:
        for chunk in iter(lambda: stream.read(1024 * 1024), b""):
            digest.update(chunk)
    members = {}
    with zipfile.ZipFile(path) as archive:
        for info in archive.infolist():
            members[info.filename] = {
                "size": info.file_size,
                "sha256": sha256_bytes(archive.read(info)),
                "compressed_size": info.compress_size,
                "crc32": f"{info.CRC:08x}",
            }
    return {"path": str(path), "apk_size": path.stat().st_size,
            "apk_sha256": digest.hexdigest(), "members": members}


def domain(path: str) -> str:
    for name, matches in DOMAINS.items():
        if matches(path):
            return name
    return "other"


def compare(inventories: dict[str, dict[str, Any]]) -> dict[str, Any]:
    names = list(inventories)
    paths = sorted(set().union(*(x["members"] for x in inventories.values())))
    rows = []
    pair_counts: dict[str, Counter[str]] = {}
    for member in paths:
        present = {n: inventories[n]["members"].get(member) for n in names}
        pairwise = {}
        for left, right in ((names[0], names[1]), (names[0], names[2]), (names[1], names[2])):
            if present[left] is None:
                kind = "added" if present[right] else "same"
            elif present[right] is None:
                kind = "removed"
            else:
                kind = "same" if present[left]["sha256"] == present[right]["sha256"] else "changed"
            key = f"{left}_vs_{right}"
            pairwise[key] = kind
            pair_counts.setdefault(key, Counter())[kind] += 1
        if any(present.values()):
            rows.append({"path": member, "domain": domain(member), "comparisons": pairwise,
                         "artifacts": present})
    by_domain: dict[str, Counter[str]] = {}
    for row in rows:
        counts = by_domain.setdefault(row["domain"], Counter())
        for kind in row["comparisons"].values():
            counts[kind] += 1
    return {"artifacts": {n: {"path": i["path"], "apk_size": i["apk_size"],
                               "apk_sha256": i["apk_sha256"]} for n, i in inventories.items()},
            "comparison_counts": {k: dict(v) for k, v in pair_counts.items()}, "domain_counts":
                {d: dict(c) for d, c in sorted(by_domain.items())}, "members": rows}


def markdown(result: dict[str, Any]) -> str:
    lines = ["# APK comparison summary", "", "| Artifact | Size | SHA-256 |",
             "| --- | ---: | --- |"]
    for name, item in result["artifacts"].items():
        lines.append(f"| {name} | {item['apk_size']} | `{item['apk_sha256']}` |")
    lines += ["", "Pairwise domain counts aggregate all three comparisons; `comparison.json` preserves the exact pair classification for every path.", "", "| Domain | Same | Added | Removed | Changed |",
              "| --- | ---: | ---: | ---: | ---: |"]
    for dom, counts in result["domain_counts"].items():
        lines.append("| {} | {} | {} | {} | {} |".format(
            dom, *(counts.get(k, 0) for k in ("same", "added", "removed", "changed"))))
    lines += ["", "Counts are comparisons across all three pairs; the detailed JSON records target/upstream/candidate classification for every path. Classifications describe ZIP member byte identity only. Different compiler/build bytes do not establish different behavior; matching coverage does not establish behavioral parity.",
              "Signing caveat: APK Signing Block data is outside the ZIP central directory and is not inventoried. META-INF entries, when present, are ordinary ZIP members and are reported; signing identity requires a separate signature inspection.", ""]
    return "\n".join(lines)


def main() -> None:
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--target", required=True, type=Path)
    parser.add_argument("--upstream", required=True, type=Path)
    parser.add_argument("--candidate", required=True, type=Path)
    parser.add_argument("--out-dir", required=True, type=Path)
    args = parser.parse_args()
    args.out_dir.mkdir(parents=True, exist_ok=True)
    artifacts = {"target": args.target, "upstream": args.upstream, "candidate": args.candidate}
    inventories = {name: apk_inventory(path) for name, path in artifacts.items()}
    result = compare(inventories)
    (args.out_dir / "inventory.json").write_text(json.dumps(inventories, indent=2) + "\n")
    (args.out_dir / "comparison.json").write_text(json.dumps(result, indent=2) + "\n")
    (args.out_dir / "summary.md").write_text(markdown(result))


if __name__ == "__main__":
    main()
