#!/usr/bin/env python3
"""
Prepares a unified, self-contained arm64 macOS 14+ libmpv.2.dylib from the
pinned MPVKit 1.1.1 XCFramework manifest (mpv v0.42.0 + FFmpeg n9.1 +
libplacebo v7.387.0 + MoltenVK v1.4.2 + libdovi v3.3.2 + libshaderc + libass),
bundles it into Lumino.app/Contents/Frameworks, rewrites all install names and
LC_RPATHs to relative @rpath/@loader_path paths, strips absolute/dev RPATHs,
detects basename conflicts, and audits arm64 + macOS 14 compatibility.
"""

import argparse
import hashlib
import json
import os
from pathlib import Path
import shutil
import subprocess
import sys
import tempfile
import zipfile


# System libraries known to be absent on macOS 14.0 (e.g. libhvf introduced in macOS 15.4)
SYSTEM_LIBS_REQUIRING_NEWER_MACOS = {
    "/usr/lib/libhvf.dylib": "15.4",
}

MPVKIT_MANIFEST_NAME = "mpvkit-1.1.1.json"
LINK_RECIPE_VERSION = "mpvkit-unified-arm64-macos14-v4"
REQUIRED_MPV_HEADERS = ("client.h", "stream_cb.h")

SYSTEM_FRAMEWORKS = [
    "AppKit",
    "AudioToolbox",
    "AVFoundation",
    "Carbon",
    "Cocoa",
    "CoreAudio",
    "CoreFoundation",
    "CoreGraphics",
    "CoreMedia",
    "CoreServices",
    "CoreText",
    "CoreVideo",
    "DiskArbitration",
    "Foundation",
    "IOKit",
    "IOSurface",
    "MediaPlayer",
    "Metal",
    "OpenGL",
    "QuartzCore",
    "Security",
    "VideoToolbox",
]

SYSTEM_LIBRARIES = [
    "-lbz2",
    "-liconv",
    "-lexpat",
    "-lresolv",
    "-lxml2",
    "-lz",
]


def run(cmd, **kwargs):
    subprocess.run(cmd, check=True, **kwargs)


def parse_version_tuple(ver_str):
    parts = []
    for tok in ver_str.strip().split("."):
        try:
            parts.append(int(tok))
        except ValueError:
            parts.append(0)
    while len(parts) < 3:
        parts.append(0)
    return tuple(parts[:3])


def get_load_info(binary_path):
    """Returns (linked_dylibs, weak_dylibs, rpaths, minos_str) for a Mach-O binary."""
    l_out = subprocess.check_output(["otool", "-l", binary_path], text=True)
    dylibs = []
    weak_dylibs = set()
    rpaths = []
    minos = None
    current_cmd = None
    for line in l_out.splitlines():
        s = line.strip()
        if s.startswith("cmd "):
            current_cmd = s.split()[1]
        elif s.startswith("name ") and current_cmd in ("LC_LOAD_DYLIB", "LC_LOAD_WEAK_DYLIB", "LC_REEXPORT_DYLIB"):
            val = s[len("name "):].split(" (offset")[0].strip()
            dylibs.append(val)
            if current_cmd == "LC_LOAD_WEAK_DYLIB":
                weak_dylibs.add(val)
        elif s.startswith("path ") and current_cmd == "LC_RPATH":
            val = s[len("path "):].split(" (offset")[0].strip()
            rpaths.append(val)
        elif s.startswith("minos ") and current_cmd == "LC_BUILD_VERSION":
            minos = s[len("minos "):].strip()
        elif s.startswith("version ") and current_cmd == "LC_VERSION_MIN_MACOSX" and minos is None:
            minos = s[len("version "):].strip()
    return dylibs, weak_dylibs, rpaths, minos


def get_archs(binary_path):
    out = subprocess.check_output(["lipo", "-archs", binary_path], text=True).strip()
    return out.split()


def is_system_lib(path):
    return path.startswith("/System/") or path.startswith("/usr/lib/")


def is_disallowed_rpath(rp):
    """Any RPATH that is not a clean bundle-relative path must be stripped from standalone apps."""
    return not (rp.startswith("@executable_path/") or rp.startswith("@loader_path/"))


def resolve_dylib(ref, executable_dir, loader_real_path, loader_rpaths, search_dirs):
    """Resolve a Mach-O dylib reference using separate executable_dir vs loader_dir."""
    if os.path.isabs(ref):
        return ref if os.path.exists(ref) else None

    loader_dir = os.path.dirname(loader_real_path)

    if ref.startswith("@loader_path/"):
        rel = ref[len("@loader_path/"):]
        cand = os.path.normpath(os.path.join(loader_dir, rel))
        return cand if os.path.exists(cand) else None

    if ref.startswith("@executable_path/"):
        rel = ref[len("@executable_path/"):]
        cand = os.path.normpath(os.path.join(executable_dir, rel))
        return cand if os.path.exists(cand) else None

    if ref.startswith("@rpath/"):
        rel = ref[len("@rpath/"):]
        for rp in loader_rpaths:
            if rp.startswith("@loader_path"):
                suffix = rp[len("@loader_path"):].lstrip("/")
                rp_dir = os.path.normpath(os.path.join(loader_dir, suffix)) if suffix else loader_dir
            elif rp.startswith("@executable_path"):
                suffix = rp[len("@executable_path"):].lstrip("/")
                rp_dir = os.path.normpath(os.path.join(executable_dir, suffix)) if suffix else executable_dir
            else:
                rp_dir = rp
            cand = os.path.normpath(os.path.join(rp_dir, rel))
            if os.path.exists(cand):
                return cand
        for d in [loader_dir] + search_dirs:
            cand = os.path.normpath(os.path.join(d, rel))
            if os.path.exists(cand):
                return cand
        return None

    return None


def sha256_file(path):
    h = hashlib.sha256()
    with open(path, "rb") as f:
        for chunk in iter(lambda: f.read(1024 * 1024), b""):
            h.update(chunk)
    return h.hexdigest()


def ensure_relative_symlink(link_path, target_name):
    if os.path.lexists(link_path):
        os.remove(link_path)
    os.symlink(target_name, link_path)


def extract_macos_static_lib(zip_path, target_name, dest_lib_path, include_mpv_dir=None):
    """Extract the macOS arm64 static library slice (and mpv headers when requested) from an XCFramework zip."""
    with zipfile.ZipFile(zip_path) as zf:
        names = zf.namelist()
        # Preferred concrete Mach-O static archive locations inside MPVKit XCFrameworks
        candidates = [
            f"{target_name}.xcframework/macos-arm64_x86_64/{target_name}.framework/Versions/A/{target_name}",
            f"{target_name}.xcframework/macos-arm64/{target_name}.framework/Versions/A/{target_name}",
            f"{target_name}.xcframework/macos-arm64_x86_64/lib{target_name}.a",
            f"{target_name}.xcframework/macos-arm64/lib{target_name}.a",
        ]
        chosen = next((c for c in candidates if c in names), None)
        if not chosen:
            sys.exit(f"Could not find macOS static library inside {zip_path.name}")

        with tempfile.NamedTemporaryFile(dir=dest_lib_path.parent, delete=False) as tmp:
            tmp_path = Path(tmp.name)
            shutil.copyfileobj(zf.open(chosen), tmp)

        try:
            archs = get_archs(str(tmp_path))
            if "arm64" not in archs:
                sys.exit(f"{target_name} does not contain an arm64 slice (found: {archs})")
            if len(archs) > 1:
                run(["lipo", "-thin", "arm64", str(tmp_path), "-output", str(dest_lib_path)])
            else:
                shutil.move(str(tmp_path), str(dest_lib_path))
        finally:
            if tmp_path.exists():
                tmp_path.unlink()

        if include_mpv_dir is not None:
            include_mpv_dir.mkdir(parents=True, exist_ok=True)
            # The pinned ZIP stores headers directly under Headers/mpv, even
            # when the binary is under Versions/A. Stay in the selected slice.
            root = "/".join(chosen.split("/")[:2])
            prefixes = (f"{root}/{target_name}.framework/Headers/",
                        f"{root}/{target_name}.framework/Versions/A/Headers/",
                        f"{root}/Headers/")
            for prefix in prefixes:
                headers = {os.path.basename(m): m for m in names
                           if m.startswith(prefix) and m.endswith(".h")}
                if all(h in headers for h in REQUIRED_MPV_HEADERS):
                    for name, member in headers.items():
                        (include_mpv_dir / name).write_bytes(zf.read(member))
                    break
            else:
                sys.exit(f"Missing mpv client.h or stream_cb.h in {zip_path.name} ({root})")


def moltenvk_resize_adapter(libmpv, out_dir, sdk_path):
    """Wrap just the embedded MoltenVK context. Leave all input archives intact."""
    if sha256_file(libmpv) != "df19fec420b68c4e4b0192173d16088fe7cdbbffd6e1799bc797ec5a5a94eb08":
        sys.exit("Unexpected libmpv archive. Verify the MoltenVK context ABI before updating MPVKit.")
    member = "video_out_vulkan_context_moltenvk.m.o"
    original = out_dir / "moltenvk.o"
    renamed = out_dir / "moltenvk_original.o"
    adapter = out_dir / "moltenvk_resize.o"
    other = out_dir / "libmpv_without_moltenvk.a"
    original.write_bytes(subprocess.check_output(["ar", "-p", str(libmpv), member]))
    # ld -r localizes the old descriptor and exposes it under its new name.
    run(["xcrun", "ld", "-r", "-arch", "arm64", "-alias",
         "_ra_ctx_vulkan_moltenvk", "_lumino_original_moltenvk",
         "-exported_symbol", "_lumino_original_moltenvk", "-o", str(renamed), str(original)])
    run(["clang", "-arch", "arm64", "-mmacosx-version-min=14.0", "-isysroot", sdk_path,
         "-O2", "-c", str(Path(__file__).with_name("moltenvk_resize.c")), "-o", str(adapter)])
    shutil.copyfile(libmpv, other)
    run(["ar", "-d", str(other), member])
    return str(other), str(renamed), str(adapter)


def prepare_mpvkit_library():
    """
    Download missing MPVKit 1.1.1 XCFrameworks (strict SHA-256 verification),
    extract arm64 static libraries + mpv headers, and link one unified self-contained
    arm64 macOS 14+ libmpv.2.dylib with Vulkan/MoltenVK + libplacebo + libdovi.
    """
    scripts_dir = Path(__file__).resolve().parent
    project_dir = scripts_dir.parent
    manifest_path = scripts_dir / MPVKIT_MANIFEST_NAME
    manifest_bytes = manifest_path.read_bytes()
    manifest = json.loads(manifest_bytes.decode("utf-8"))

    zips_dir = project_dir / ".build" / "mpvkit-zips"
    out_dir = project_dir / ".build" / "mpvkit-arm64"
    libs_dir = out_dir / "libs"
    include_mpv_dir = out_dir / "include" / "mpv"
    dylib_path = out_dir / "libmpv.2.dylib"
    symlink_path = out_dir / "libmpv.dylib"
    stamp_path = out_dir / ".manifest.sha256"

    expected_stamp = hashlib.sha256(
        manifest_bytes + LINK_RECIPE_VERSION.encode("utf-8") + (scripts_dir / "moltenvk_resize.c").read_bytes()
    ).hexdigest()

    # Fast path: reuse already linked and verified unified dylib
    if (
        dylib_path.is_file()
        and all((include_mpv_dir / h).is_file() for h in REQUIRED_MPV_HEADERS)
        and stamp_path.is_file()
        and stamp_path.read_text().strip() == expected_stamp
    ):
        ensure_relative_symlink(symlink_path, "libmpv.2.dylib")
        return str(out_dir)

    zips_dir.mkdir(parents=True, exist_ok=True)
    libs_dir.mkdir(parents=True, exist_ok=True)
    include_mpv_dir.mkdir(parents=True, exist_ok=True)

    # 1. Verify or download all 29 pinned XCFramework zips
    targets = manifest["targets"]
    for item in targets:
        name = item["name"]
        url = item["url"]
        digest = item["sha256"]
        zip_path = zips_dir / f"{name}.xcframework.zip"
        if zip_path.is_file() and sha256_file(zip_path) == digest:
            continue
        print(f"Downloading pinned {name}.xcframework.zip...", file=sys.stderr)
        with tempfile.NamedTemporaryFile(dir=zips_dir, delete=False) as tmp:
            tmp_path = Path(tmp.name)
        try:
            run([
                "curl", "--proto", "=https", "-fsSL",
                "--max-time", "300", "--retry", "3",
                url, "-o", str(tmp_path),
            ])
            actual = sha256_file(tmp_path)
            if actual != digest:
                sys.exit(f"SHA-256 mismatch for {name}: expected {digest}, got {actual}")
            shutil.move(str(tmp_path), str(zip_path))
        finally:
            if tmp_path.exists():
                tmp_path.unlink()

    # 2. Extract arm64 static libraries (and mpv headers from Libmpv)
    static_libs = []
    libmpv_a = None
    for item in targets:
        name = item["name"]
        zip_path = zips_dir / f"{name}.xcframework.zip"
        dest_a = libs_dir / f"lib{name}.a"
        wants_headers = (name == "Libmpv")
        # A stale stamp may mean the manifest changed. Re-extract all
        # inputs from the verified ZIPs instead of reusing same-named archives.
        extract_macos_static_lib(
            zip_path,
            name,
            dest_a,
            include_mpv_dir=include_mpv_dir if wants_headers else None,
        )
        if name == "Libmpv":
            libmpv_a = dest_a
        else:
            static_libs.append(dest_a)

    if libmpv_a is None:
        sys.exit("Manifest missing Libmpv target")

    # 3. Export all public _mpv_* symbols from libLibmpv.a
    nm_out = subprocess.check_output(["nm", "-gU", str(libmpv_a)], text=True)
    exports = sorted({
        parts[-1]
        for line in nm_out.splitlines()
        if (parts := line.split()) and parts[-1].startswith("_mpv_")
    })
    if "_mpv_create" not in exports or "_mpv_initialize" not in exports:
        sys.exit("Failed to collect public _mpv_* exports from libLibmpv.a")
    exports_path = out_dir / "mpv.exports"
    exports_path.write_text("\n".join(exports) + "\n", encoding="utf-8")

    # 4. Link unified arm64 macOS 14+ libmpv.2.dylib
    print("Linking unified arm64 macOS 14+ libmpv.2.dylib (Metal/MoltenVK/libplacebo/libdovi)...", file=sys.stderr)
    sdk_path = "/Library/Developer/CommandLineTools/SDKs/MacOSX26.5.sdk"
    if not os.path.isdir(sdk_path):
        sdk_path = subprocess.check_output(["xcrun", "--show-sdk-path"], text=True).strip()

    mpv_core, moltenvk, adapter = moltenvk_resize_adapter(libmpv_a, out_dir, sdk_path)
    tmp_dylib = out_dir / "libmpv.2.dylib.tmp"
    link_cmd = [
        "clang++",
        "-arch", "arm64",
        "-mmacosx-version-min=14.0",
        "-isysroot", sdk_path,
        "-dynamiclib",
        "-ObjC",
        "-install_name", "@rpath/libmpv.2.dylib",
        "-compatibility_version", "2.0.0",
        "-current_version", "2.0.0",
        "-Wl,-dead_strip",
        "-Wl,-exported_symbols_list", str(exports_path),
        "-L/Library/Developer/CommandLineTools/usr/lib/swift/macosx",
        "-L/usr/lib/swift",
        "-Wl,-force_load", mpv_core, moltenvk, adapter,
    ]
    link_cmd.extend(str(p) for p in sorted(static_libs))
    for fw in SYSTEM_FRAMEWORKS:
        link_cmd.extend(["-framework", fw])
    link_cmd.extend(SYSTEM_LIBRARIES)
    link_cmd.extend(["-o", str(tmp_dylib)])

    run(link_cmd)
    shutil.move(str(tmp_dylib), str(dylib_path))
    os.chmod(dylib_path, 0o755)
    ensure_relative_symlink(symlink_path, "libmpv.2.dylib")
    stamp_path.write_text(expected_stamp + "\n", encoding="utf-8")
    return str(out_dir)


def main():
    parser = argparse.ArgumentParser(description="Bundle and audit standalone dylibs for Lumino.app")
    parser.add_argument("app_path", help="Path to Lumino.app")
    parser.add_argument("--strict-macos14", action="store_true", help="Fail if any bundled Mach-O breaks macOS 14.0 compatibility")
    parser.add_argument("--mpv-dir", default=os.environ.get("LUMINO_MPV_DIR"))
    args = parser.parse_args()
    lib_dir = os.path.realpath(args.mpv_dir or prepare_mpvkit_library())

    app_path = os.path.abspath(args.app_path)
    main_bin = os.path.join(app_path, "Contents", "MacOS", "Lumino")
    executable_dir = os.path.dirname(main_bin)
    frameworks_dir = os.path.join(app_path, "Contents", "Frameworks")
    os.makedirs(frameworks_dir, exist_ok=True)

    search_dirs = [lib_dir]

    bundled = {}          # basename -> dest_path
    real_to_name = {}     # realpath -> primary basename in Frameworks
    aliases = {}          # alias_basename -> primary_basename
    basename_origin = {}  # basename -> (real_source_path, first_referrer)
    queue = [(main_bin, main_bin)]
    processed = set()

    while queue:
        cur_dest, cur_orig_real = queue.pop(0)
        if cur_dest in processed:
            continue
        processed.add(cur_dest)

        dylibs, weak_dylibs, rpaths, _ = get_load_info(cur_orig_real)
        for ref in dylibs:
            if is_system_lib(ref):
                continue

            if cur_dest == main_bin and os.path.basename(ref) == "libmpv.2.dylib":
                resolved = os.path.join(lib_dir, "libmpv.2.dylib")
            else:
                resolved = resolve_dylib(ref, executable_dir, cur_orig_real, rpaths, search_dirs)
            if resolved and not os.path.isfile(resolved):
                resolved = None
            if resolved and os.path.commonpath([lib_dir, os.path.realpath(resolved)]) != lib_dir:
                sys.exit(f"Dependency outside LUMINO_MPV_DIR: {ref}")
            if not resolved:
                if ref in weak_dylibs:
                    continue
                print(f"ERROR: Could not resolve dependency '{ref}' referenced by '{cur_orig_real}'", file=sys.stderr)
                sys.exit(1)

            real_resolved = os.path.realpath(resolved)
            ref_basename = os.path.basename(ref)
            dest_path = os.path.join(frameworks_dir, ref_basename)

            # Detect conflicting physical libraries that share the same basename
            if ref_basename in basename_origin:
                prev_real, prev_ref = basename_origin[ref_basename]
                if prev_real != real_resolved:
                    print(
                        f"ERROR: Basename collision for '{ref_basename}':\n"
                        f"  1) {prev_real} (referenced by {prev_ref})\n"
                        f"  2) {real_resolved} (referenced by {cur_orig_real})",
                        file=sys.stderr,
                    )
                    sys.exit(1)
                continue

            basename_origin[ref_basename] = (real_resolved, cur_orig_real)

            if real_resolved in real_to_name:
                target_name = real_to_name[real_resolved]
                aliases[ref_basename] = target_name
                ensure_relative_symlink(dest_path, target_name)
            else:
                shutil.copy2(real_resolved, dest_path)
                os.chmod(dest_path, 0o755)
                bundled[ref_basename] = dest_path
                real_to_name[real_resolved] = ref_basename
                queue.append((dest_path, real_resolved))

    print(f"Bundled {len(bundled)} unique dylibs (+ {len(aliases)} symlinks) into Contents/Frameworks")

    # 2. Rewrite install names & strip disallowed RPATHs for every bundled dylib
    for name, dylib_path in sorted(bundled.items()):
        dylibs, _, rpaths, _ = get_load_info(dylib_path)
        cmd = ["install_name_tool", "-id", f"@rpath/{name}"]
        for ref in dylibs:
            if is_system_lib(ref):
                continue
            ref_base = os.path.basename(ref)
            new_ref = f"@loader_path/{ref_base}"
            if ref != new_ref:
                cmd.extend(["-change", ref, new_ref])
        for rp in rpaths:
            if is_disallowed_rpath(rp):
                cmd.extend(["-delete_rpath", rp])
        cmd.append(dylib_path)
        run(cmd)

    # 3. Rewrite main binary install names & RPATHs
    main_dylibs, _, main_rpaths, _ = get_load_info(main_bin)
    cmd = ["install_name_tool"]
    for ref in main_dylibs:
        if is_system_lib(ref):
            continue
        ref_base = os.path.basename(ref)
        new_ref = f"@rpath/{ref_base}"
        if ref != new_ref:
            cmd.extend(["-change", ref, new_ref])
    for rp in main_rpaths:
        if is_disallowed_rpath(rp):
            cmd.extend(["-delete_rpath", rp])
    if "@executable_path/../Frameworks" not in main_rpaths:
        cmd.extend(["-add_rpath", "@executable_path/../Frameworks"])
    cmd.append(main_bin)
    run(cmd)

    # 4. Strict audit: verify zero external refs, verify all @rpath/@loader_path targets exist, check arm64 & macOS 14 compatibility
    offenders = []
    missing_targets = []
    non_arm64 = []
    high_minos = []
    newer_syslibs = []

    all_targets = [main_bin] + list(bundled.values())
    for target in all_targets:
        t_name = os.path.basename(target)
        archs = get_archs(target)
        if "arm64" not in archs:
            non_arm64.append((t_name, archs))

        dylibs, weak_dylibs, rpaths, minos = get_load_info(target)
        if not minos:
            sys.exit(f"Missing deployment version: {t_name}")
        if parse_version_tuple(minos) > (14, 0, 0):
            high_minos.append((t_name, minos))

        for ref in dylibs:
            if is_system_lib(ref):
                if ref in SYSTEM_LIBS_REQUIRING_NEWER_MACOS and ref not in weak_dylibs:
                    newer_syslibs.append((t_name, ref, SYSTEM_LIBS_REQUIRING_NEWER_MACOS[ref]))
                continue
            if not ref.startswith("@rpath/") and not ref.startswith("@loader_path/"):
                offenders.append((t_name, "DYLIB", ref))
            if "/opt/homebrew" in ref or "/usr/local" in ref:
                offenders.append((t_name, "DYLIB", ref))
            expected_file = os.path.join(frameworks_dir, os.path.basename(ref))
            if not os.path.exists(expected_file):
                missing_targets.append((t_name, ref, expected_file))

        for rp in rpaths:
            if is_disallowed_rpath(rp):
                offenders.append((t_name, "RPATH", rp))

    if offenders or missing_targets or non_arm64:
        if offenders:
            print("ERROR: Found remaining external/toolchain library references:", file=sys.stderr)
            for item in offenders:
                print(" ", item, file=sys.stderr)
        if missing_targets:
            print("ERROR: Found broken bundled dylib references:", file=sys.stderr)
            for item in missing_targets:
                print(" ", item, file=sys.stderr)
        if non_arm64:
            print("ERROR: Found non-arm64 binaries:", file=sys.stderr)
            for item in non_arm64:
                print(" ", item, file=sys.stderr)
        sys.exit(1)

    print("Audit passed: arm64 verified, ZERO external/toolchain references, all bundled targets exist.")

    if newer_syslibs or high_minos:
        print("\nWARNING [macOS 14 Compatibility Audit]:")
        if newer_syslibs:
            print("  Strong links to system libraries absent on macOS 14.0:")
            for t_name, lib, req_ver in newer_syslibs:
                print(f"    - {t_name} -> {lib} (requires macOS {req_ver}+)")
        if high_minos:
            max_m = max(high_minos, key=lambda x: parse_version_tuple(x[1]))[1]
            print(f"  {len(high_minos)} Mach-O file(s) were built with minos > 14.0 (highest: macOS {max_m}).")
        sys.exit(2)


if __name__ == "__main__":
    if sys.argv[1:] == ["--prepare"]:
        print(prepare_mpvkit_library())
    else:
        main()
