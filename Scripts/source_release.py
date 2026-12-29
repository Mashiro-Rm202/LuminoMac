#!/usr/bin/env python3
# SPDX-License-Identifier: GPL-3.0-or-later
"""Copy only reviewed source files, or the legal subset for an app bundle."""
import argparse
import hashlib
from pathlib import Path
import re
import shutil
import tempfile

ROOT = Path(__file__).resolve().parents[1]
MANIFEST = "Scripts/source-files.txt"
INDEX = "docs/LICENSE_INDEX.md"
LEGAL = {"LICENSE", "THIRD_PARTY_NOTICES.md", "Scripts/source-deps.json",
         "Scripts/patches/mpv-moltenvk-context.patch",
         "Scripts/patches/libplacebo-glslang-dirs.patch",
         INDEX, "docs/DEPENDENCY_AUDIT.md", "docs/BUILD_EVIDENCE.md", "docs/RELEASING.md"}


def checked_path(name):
    p = ROOT / name
    if (not re.fullmatch(r"[A-Za-z0-9_.\-/]+", name)
            or any(part in {"", ".", "..", ".git", ".build"} for part in name.split("/"))
            or p.resolve() != p or not p.is_file()):
        raise SystemExit(f"Invalid, missing or linked release entry: {name}")
    return p


def verified_files():
    names = checked_path(MANIFEST).read_text(encoding="utf-8").splitlines()
    if names != sorted(set(names)) or not LEGAL.union({MANIFEST, "README.md"}) <= set(names):
        raise SystemExit("Invalid release file list")
    index = checked_path(INDEX).read_text(encoding="utf-8")
    hashes = dict(re.findall(r"\]\(\.\./(LICENSE(?:S/[\w./-]+\.txt)?)\).*?`([a-f0-9]{64})`", index))
    expected = {"LICENSE"} | {n for n in names if n.startswith("LICENSES/")}
    if expected != set(hashes):
        raise SystemExit("License index does not match release file list")
    for name in names:
        path = checked_path(name)
        if name in hashes and hashlib.sha256(path.read_bytes()).hexdigest() != hashes[name]:
            raise SystemExit(f"License digest mismatch: {name}")
    return names


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--legal", action="store_true", help="only files needed under Contents/Resources/Legal")
    parser.add_argument("destination", type=Path, help="new directory, must not already exist")
    args = parser.parse_args()
    target = args.destination.absolute()
    names = verified_files()
    target.parent.mkdir(parents=True, exist_ok=True)
    if target.exists() or target.is_symlink():
        parser.error("destination already exists")
    with tempfile.TemporaryDirectory(dir=target.parent) as temp:
        stage = Path(temp) / "release"
        for name in names:
            if args.legal and not (name in LEGAL or name.startswith("LICENSES/")):
                continue
            source = checked_path(name)
            out = stage / name
            out.parent.mkdir(parents=True, exist_ok=True)
            # Copy content only. Never propagate extended attributes or owner metadata.
            with source.open("rb") as src, out.open("xb") as dst:
                shutil.copyfileobj(src, dst)
            out.chmod(0o755 if source.stat().st_mode & 0o111 else 0o644)
        stage.rename(target)


if __name__ == "__main__":
    main()
