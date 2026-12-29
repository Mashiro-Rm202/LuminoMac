#!/usr/bin/env python3
# SPDX-License-Identifier: GPL-3.0-or-later
"""Check a local release pair against its reviewed checkout before distribution."""
import hashlib
import json
import plistlib
import re
import subprocess
import sys
import tarfile
import tempfile
from pathlib import Path

from build_libmpv_from_source import expected_output_stamp, load_manifest, sha256_file, verify_vendor
from source_release import LEGAL, ROOT, verified_files


def require(condition, message):
    if not condition:
        raise SystemExit(message)


def check(app, archive):
    contents = app / "Contents"
    resources = contents / "Resources"
    info = plistlib.loads((contents / "Info.plist").read_bytes())
    version = info["CFBundleShortVersionString"]
    stem = f"Lumino-{version}-Corresponding-Source"
    require(archive.name == stem + ".tar.gz", "App / source version mismatch")
    subprocess.run(["codesign", "--verify", "--deep", "--strict", str(app)], check=True)
    lib = contents / "Frameworks/libmpv.2.dylib"
    for binary in (contents / "MacOS/Lumino", lib):
        data = binary.read_bytes()
        require(not re.search(rb"/Users/[^/\x00\s]+/(?:Desktop|Library|Documents|Downloads|Projects|\.cargo|\.rustup)/", data)
                and str(Path.home()).encode() + b"/" not in data, "Private path in " + binary.name)

    names = set(verified_files())
    for component, markers in {
        "ffmpeg": ("Independent JPEG Group", "ilbcdec.c", "speexdec.c", "af_hdcd.c", "vf_avgblur.c"),
        "gnutls": ("Andy Polyakov", "CRYPTOGAMS", "macosx/sha256-armv8.s", "lib/dlwrap/zlib.c"),
        "mpv": ("mpv/client.h", "mpv/stream_cb.h"),
    }.items():
        key = f"LICENSES/notices/{component}.txt"
        require(key in names, "Missing notice file: " + key)
        text = (ROOT / key).read_text(encoding="utf-8")
        require(all(marker in text for marker in markers), "Missing upstream attribution in " + key)
    for name in names:
        if name.startswith("LICENSES/") or name in LEGAL:
            bundled = resources / "Legal" / name
        elif name.startswith("Resources/Shaders/"):
            bundled = contents / name
        else:
            continue
        require(bundled.read_bytes() == (ROOT / name).read_bytes(), "Resource mismatch: " + name)

    manifest, _ = load_manifest()
    expected = {c["filename"]: c["sha256"] for c in manifest["components"]}
    vendor = "libdovi-3.3.2-vendor.tar.gz"
    actual = {}
    seen = set()
    meta = None
    mapped = False
    guide = False
    with tarfile.open(archive, "r:gz") as tf:
        for item in tf:
            require(not any((item.uid, item.gid, item.uname, item.gname)), "Unexpected archive owner")
            require(item.name not in seen, "Duplicate archive member")
            seen.add(item.name)
            if item.isdir():
                continue
            name = Path(item.name).relative_to(stem)
            require(item.isfile() and ".." not in name.parts, "Unexpected archive entry")
            with tf.extractfile(item) as source:
                data = source.read()
            if str(name) == "README-CORRESPONDING-SOURCE.txt":
                guide = b"--offline" in data and b"/Users/" not in data
            elif name.parts[0] == "LuminoMac":
                key = str(name.relative_to("LuminoMac"))
                require(key in names and (ROOT / key).read_bytes() == data, "Source mismatch: " + key)
                names.remove(key)
            elif name.parts[0] == "upstream-sources":
                actual[str(name.relative_to("upstream-sources"))] = hashlib.sha256(data).hexdigest()
                if name.name == vendor:
                    with tempfile.TemporaryDirectory() as tmp:
                        cached = Path(tmp) / vendor
                        cached.write_bytes(data)
                        verify_vendor(cached, manifest)
                        with tarfile.open(cached, "r:gz") as inner:
                            for member in inner:
                                require(not any((member.uid, member.gid, member.uname, member.gname)),
                                        "Unexpected vendor owner")
            else:
                require(name.parts[0] == "build-evidence" and b"/Users/" not in data, "Unexpected evidence file or private path")
                if name.name == "BUILD_METADATA.json":
                    meta = json.loads(data)
                if name.name == "libmpv.link.map":
                    mapped = b"libmpv.a(" in data and b"libavcodec.a(" in data

    require(not names and mapped and guide and meta, "Incomplete corresponding source")
    require(meta["recipe_digest"] == expected_output_stamp() and meta["components"] == manifest["components"],
            "Stale build evidence")
    expected[vendor] = meta["libdovi_vendor_sha256"]
    require(actual == expected, "Dependency mismatch")
    # The signed dylib differs in its load commands and code signature. Compare
    # its actual machine code and constant data with the recorded linker output.
    original = ROOT / ".build/source-mpv-arm64/libmpv.2.dylib"
    require(sha256_file(original) == meta["dylib_sha256"], "Wrong linked library")
    def segments(path):
        commands = subprocess.check_output(["otool", "-l", str(path)], text=True)
        offset = int(re.search(r"cmd LC_CODE_SIGNATURE\s+cmdsize \d+\s+dataoff (\d+)", commands)[1])
        start = int(re.search(r"sectname __text\s+segname __TEXT\s+addr \S+\s+size \S+\s+offset (\d+)", commands)[1])
        return path.read_bytes()[start:offset]
    require(segments(lib) == segments(original), "App does not contain recorded playback engine")
    print(f"PASS {version} signed engine, resources, notices, source tree and {len(actual)} dependency archives")


if __name__ == "__main__":
    if len(sys.argv) != 3:
        sys.exit("Usage: verify_distribution.py Lumino.app Lumino-VERSION-Corresponding-Source.tar.gz")
    check(Path(sys.argv[1]), Path(sys.argv[2]))
