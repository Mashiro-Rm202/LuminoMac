#!/usr/bin/env python3
# SPDX-License-Identifier: GPL-3.0-or-later
"""
Reproducible, hermetic arm64 macOS 14.0+ from-source builder for Lumino's
unified libmpv.2.dylib (mpv 0.42.0 + FFmpeg n9.1 + libplacebo 7.387.0 +
MoltenVK 1.4.2 + glslang 16.2.0 + libdovi 3.3.2 + libass 0.17.5 + GnuTLS 3.8.11).

All 26 upstream source tarballs are pinned by SHA-256 in Scripts/source-deps.json.
Zero third-party prebuilt binaries (no MPVKit XCFrameworks, no uavs3d, no LuaJIT,
no libbluray, no duplicate OpenSSL) and zero /opt/homebrew runtime links.
"""

import argparse
from concurrent.futures import ThreadPoolExecutor
import gzip
import hashlib
import json
import os
from pathlib import Path
import platform
import re
import shutil
import subprocess
import sys
import tarfile
import tempfile

SCRIPT_DIR = Path(__file__).resolve().parent
PROJECT_DIR = SCRIPT_DIR.parent
MANIFEST_PATH = SCRIPT_DIR / "source-deps.json"
MPV_PATCH_PATH = SCRIPT_DIR / "patches" / "mpv-moltenvk-context.patch"
LIBPLACEBO_PATCH_PATH = SCRIPT_DIR / "patches" / "libplacebo-glslang-dirs.patch"

MIN_MACOS = "14.0"

SYSTEM_FRAMEWORKS = [
    "AppKit",
    "AudioToolbox",
    "AVFoundation",
    "CoreAudio",
    "CoreFoundation",
    "CoreGraphics",
    "CoreMedia",
    "CoreServices",
    "CoreText",
    "CoreVideo",
    "Foundation",
    "IOKit",
    "IOSurface",
    "Metal",
    "QuartzCore",
    "Security",
    "VideoToolbox",
]

SYSTEM_LIBS = [
    "-lbz2",
    "-liconv",
    "-lxml2",
    "-lz",
    "-lresolv",
]

LINKED_STATIC_ARCHIVES = [
    "libMoltenVK.a",
    "libSPIRVCross.a",
    "libSPIRV-Tools.a",
    "libass.a",
    "libavcodec.a",
    "libavdevice.a",
    "libavfilter.a",
    "libavformat.a",
    "libavutil.a",
    "libdav1d.a",
    "libdovi.a",
    "libfreetype.a",
    "libfribidi.a",
    "libGenericCodeGen.a",
    "libglslang.a",
    "libglslang-default-resource-limits.a",
    "libgmp.a",
    "libgnutls.a",
    "libharfbuzz.a",
    "libhogweed.a",
    "liblcms2.a",
    "libMachineIndependent.a",
    "libnettle.a",
    "libOSDependent.a",
    "libplacebo.a",
    "libSPIRV.a",
    "libswresample.a",
    "libswscale.a",
    "libuchardet.a",
    "libunibreak.a",
]


def sha256_file(path: Path) -> str:
    h = hashlib.sha256()
    with path.open("rb") as f:
        for chunk in iter(lambda: f.read(1024 * 1024), b""):
            h.update(chunk)
    return h.hexdigest()


def log(msg: str):
    print(msg, file=sys.stderr, flush=True)


def run(cmd, cwd=None, env=None, capture=False):
    cmd_str = " ".join(str(c) for c in cmd)
    log(f"  $ {cmd_str}")
    if capture:
        return subprocess.check_output(cmd, cwd=cwd, env=env, text=True)
    subprocess.run(cmd, cwd=cwd, env=env, stdout=sys.stderr, check=True)
    return None


def get_sdk_path() -> str:
    env_sdk = os.environ.get("SDKROOT", "").strip()
    if env_sdk and os.path.isdir(env_sdk):
        return env_sdk
    preferred = "/Library/Developer/CommandLineTools/SDKs/MacOSX26.5.sdk"
    if os.path.isdir(preferred):
        return preferred
    return subprocess.check_output(["xcrun", "--show-sdk-path"], text=True).strip()


def resolve_build_tools() -> dict:
    """Verify required build tools exist upfront and collect their directories for PATH."""
    extra_search = []
    cargo_home = os.environ.get("CARGO_HOME")
    if cargo_home:
        extra_search.append(str(Path(cargo_home) / "bin"))
    extra_search.extend([
        str(Path.home() / ".cargo" / "bin"),
        "/opt/homebrew/bin",
        "/usr/local/bin",
        os.environ.get("PATH", ""),
    ])
    search_path = ":".join(p for p in extra_search if p)

    resolved = {}
    missing = []
    for key, candidates in [
        ("meson", ("meson",)),
        ("ninja", ("ninja",)),
        ("cmake", ("cmake",)),
        ("pkgconf", ("pkgconf", "pkg-config")),
        ("cargo", ("cargo",)),
        ("rustc", ("rustc",)),
        ("cargo-cinstall", ("cargo-cinstall",)),
    ]:
        found = next((shutil.which(c, path=search_path) for c in candidates if shutil.which(c, path=search_path)), None)
        if not found:
            missing.append("/".join(candidates))
        else:
            resolved[key] = found
    if missing:
        sys.exit(
            f"Missing required build tool(s): {', '.join(missing)}.\n"
            "Install on Apple Silicon macOS via:\n"
            "  brew install meson ninja pkgconf nasm autoconf automake cmake rust cargo-c"
        )
    # libdovi 3.3.2 Cargo.lock v4 requires rustc >= 1.85
    rustc_out = subprocess.check_output([resolved["rustc"], "--version"], text=True).strip()
    m = re.search(r"rustc\s+(\d+)\.(\d+)", rustc_out)
    if m and (int(m.group(1)), int(m.group(2))) < (1, 85):
        sys.exit(f"rustc >= 1.85 is required for libdovi 3.3.2 (found: {rustc_out})")
    return resolved


def safe_extract_tar(tf: tarfile.TarFile, dest: Path):
    """Safely extract tar archive on both Python 3.12+ (filter='tar') and Apple CLT Python 3.9."""
    if hasattr(tarfile, "tar_filter"):
        tf.extractall(dest, filter="tar")
        return
    dest_real = dest.resolve()
    for member in tf.getmembers():
        if member.isdev():
            sys.exit(f"Refusing device node in tarball: {member.name}")
        target = (dest_real / member.name).resolve()
        try:
            target.relative_to(dest_real)
        except ValueError:
            sys.exit(f"Refusing path traversal in tarball: {member.name}")
        if member.issym() or member.islnk():
            link_base = target.parent if member.issym() else dest_real
            link_target = (link_base / member.linkname).resolve()
            try:
                link_target.relative_to(dest_real)
            except ValueError:
                sys.exit(f"Refusing escaping link in tarball: {member.name} -> {member.linkname}")
    tf.extractall(dest)


def write_source_tar(root: Path, dest: Path, arcname: str):
    # Do not publish local uid, login, timestamps, absolute names or pax xattrs.
    def clean(entry):
        if not (entry.isfile() or entry.isdir()):
            sys.exit(f"Unexpected link or special file in source tree: {entry.name}")
        entry.uid = entry.gid = entry.mtime = 0
        entry.uname = entry.gname = ""
        entry.mode = 0o755 if entry.isdir() or entry.mode & 0o111 else 0o644
        entry.pax_headers = {}
        return entry

    with dest.open("wb") as out, gzip.GzipFile(filename="", mode="wb", fileobj=out, mtime=0) as gz:
        with tarfile.open(fileobj=gz, mode="w", format=tarfile.PAX_FORMAT) as tf:
            tf.add(root, arcname=arcname, filter=clean)


def verify_vendor(path: Path, manifest: dict):
    # Validate paths and contents independently of compression, timestamps and
    # uid. cargo vendor on another machine may use a different gzip implementation.
    if not path.is_file():
        sys.exit(f"Missing vendor archive: {path}")
    entries = {}
    with tarfile.open(path, "r:gz") as tf:
        for member in tf:
            parts = Path(member.name).parts
            if (not parts or parts[0] != "vendor" or ".." in parts or member.name in entries
                    or str(Path(member.name)) != member.name):
                sys.exit("Invalid vendor path")
            if member.isdir():
                continue
            if not member.isfile():
                sys.exit("Invalid vendor entry")
            with tf.extractfile(member) as src:
                entries[member.name] = hashlib.sha256(src.read()).hexdigest()
    digest = hashlib.sha256(json.dumps(entries, sort_keys=True, separators=(",", ":")).encode()).hexdigest()
    if digest != manifest["libdovi_vendor_tree_sha256"]:
        sys.exit(f"Vendor content SHA-256 mismatch: {digest}")


def load_manifest():
    data = json.loads(MANIFEST_PATH.read_text(encoding="utf-8"))
    by_name = {c["name"]: c for c in data["components"]}
    return data, by_name


def ensure_tarball(comp: dict, tarballs_dir: Path, offline: bool = False) -> Path:
    dest = tarballs_dir / comp["filename"]
    if dest.is_file():
        actual = sha256_file(dest)
        if actual == comp["sha256"]:
            return dest
        sys.exit(f"SHA-256 mismatch for cached {dest}: expected {comp['sha256']}, got {actual}")
    if offline:
        sys.exit(f"Missing required tarball in --offline mode: {dest}")

    tarballs_dir.mkdir(parents=True, exist_ok=True)
    tmp = tarballs_dir / (comp["filename"] + ".tmp")
    try:
        run([
            "curl", "--proto", "=https", "-fsSL",
            "--retry", "3", "--max-time", "180",
            comp["url"], "-o", str(tmp),
        ])
        actual = sha256_file(tmp)
        if actual != comp["sha256"]:
            sys.exit(f"SHA-256 mismatch for {comp['name']}: expected {comp['sha256']}, got {actual}")
        tmp.rename(dest)
    finally:
        if tmp.exists():
            tmp.unlink()
    return dest


def extract_tarball(tarball: Path, dest_dir: Path) -> Path:
    if dest_dir.exists():
        shutil.rmtree(dest_dir)
    dest_dir.mkdir(parents=True, exist_ok=True)
    with tarfile.open(tarball, "r:*") as tf:
        safe_extract_tar(tf, dest_dir)
    entries = [p for p in dest_dir.iterdir() if not p.name.startswith(".")]
    if len(entries) == 1 and entries[0].is_dir():
        return entries[0]
    return dest_dir


def base_env(prefix: Path, sdk_path: str, tools: dict) -> dict:
    path_parts = [str(prefix / "bin")]
    for tool_path in tools.values():
        d = str(Path(tool_path).parent)
        if d not in path_parts:
            path_parts.append(d)
    cargo_bin = str(Path.home() / ".cargo" / "bin")
    if os.path.isdir(cargo_bin) and cargo_bin not in path_parts:
        path_parts.append(cargo_bin)
    for d in ("/opt/homebrew/bin", "/usr/bin", "/bin", "/usr/sbin", "/sbin"):
        if d not in path_parts:
            path_parts.append(d)
    pkgconf = tools["pkgconf"]
    common_flags = f"-arch arm64 -mmacosx-version-min={MIN_MACOS} -isysroot {sdk_path} -O2 -fPIC"
    env = os.environ.copy()
    env.update({
        "PATH": ":".join(path_parts),
        "SDKROOT": sdk_path,
        "MACOSX_DEPLOYMENT_TARGET": MIN_MACOS,
        "CC": "/usr/bin/clang",
        "CXX": "/usr/bin/clang++",
        "OBJC": "/usr/bin/clang",
        "OBJCXX": "/usr/bin/clang++",
        "AR": "/usr/bin/ar",
        "RANLIB": "/usr/bin/ranlib",
        "CFLAGS": f"{common_flags} -I{prefix}/include",
        "CXXFLAGS": f"{common_flags} -I{prefix}/include",
        "OBJCFLAGS": f"{common_flags} -I{prefix}/include",
        "OBJCXXFLAGS": f"{common_flags} -I{prefix}/include",
        "CPPFLAGS": f"-I{prefix}/include -isysroot {sdk_path}",
        "LDFLAGS": f"-arch arm64 -mmacosx-version-min={MIN_MACOS} -isysroot {sdk_path} -L{prefix}/lib",
        "PKG_CONFIG": pkgconf,
        "PKG_CONFIG_LIBDIR": f"{prefix}/lib/pkgconfig:{prefix}/share/pkgconfig",
        "PKG_CONFIG_PATH": "",
        "PKG_CONFIG_SYSROOT_DIR": "",
        "CMAKE_PREFIX_PATH": str(prefix),
        "CMAKE_IGNORE_PREFIX_PATH": "/opt/homebrew;/usr/local",
        "ACLOCAL_PATH": f"{prefix}/share/aclocal",
        "ZERO_AR_DATE": "1",
        "GIT_CEILING_DIRECTORIES": str(prefix.parent),
    })
    return env


def meson_env_flags(prefix: Path, sdk_path: str):
    return [
        f"--prefix={prefix}",
        "--libdir=lib",
        "--default-library=static",
        "--buildtype=release",
    ]


def cmake_common_args(prefix: Path, sdk_path: str, tools: dict):
    ninja = tools["ninja"]
    return [
        "-G", "Ninja",
        f"-DCMAKE_MAKE_PROGRAM={ninja}",
        "-DCMAKE_C_COMPILER=/usr/bin/clang",
        "-DCMAKE_CXX_COMPILER=/usr/bin/clang++",
        f"-DPython3_EXECUTABLE={sys.executable}",
        f"-DCMAKE_INSTALL_PREFIX={prefix}",
        "-DCMAKE_INSTALL_LIBDIR=lib",
        "-DCMAKE_BUILD_TYPE=Release",
        "-DCMAKE_OSX_ARCHITECTURES=arm64",
        f"-DCMAKE_OSX_DEPLOYMENT_TARGET={MIN_MACOS}",
        f"-DCMAKE_OSX_SYSROOT={sdk_path}",
        f"-DCMAKE_PREFIX_PATH={prefix}",
        "-DCMAKE_IGNORE_PREFIX_PATH=/opt/homebrew;/usr/local",
        "-DCMAKE_FIND_USE_SYSTEM_ENVIRONMENT_PATH=OFF",
        "-DCMAKE_FIND_USE_CMAKE_SYSTEM_PATH=OFF",
        "-DCMAKE_POSITION_INDEPENDENT_CODE=ON",
        "-DCMAKE_POLICY_VERSION_MINIMUM=3.5",
    ]


def step_done(stamps_dir: Path, name: str, key: str) -> bool:
    p = stamps_dir / f"{name}.stamp"
    return p.is_file() and p.read_text(encoding="utf-8").strip() == key


def mark_done(stamps_dir: Path, name: str, key: str):
    stamps_dir.mkdir(parents=True, exist_ok=True)
    (stamps_dir / f"{name}.stamp").write_text(key + "\n", encoding="utf-8")


def save_config_artifact(artifacts_dir: Path, name: str, path: Path):
    if path.is_file():
        dst = artifacts_dir / name
        dst.parent.mkdir(parents=True, exist_ok=True)
        shutil.copy2(path, dst)


def expected_output_stamp() -> str:
    return hashlib.sha256(
        MANIFEST_PATH.read_bytes()
        + MPV_PATCH_PATH.read_bytes()
        + LIBPLACEBO_PATCH_PATH.read_bytes()
        + Path(__file__).read_bytes()
    ).hexdigest()


def build_all(work_root: Path, jobs: int, force: bool = False, offline: bool = False):
    manifest, comps = load_manifest()
    sdk_path = get_sdk_path()
    tarballs_dir = work_root / "tarballs"
    src_root = work_root / "src"
    prefix = work_root / "prefix"
    stamps = work_root / "stamps"
    artifacts = work_root / "config-artifacts"
    out_dir = PROJECT_DIR / ".build" / "source-mpv-arm64"
    stamp_file = out_dir / ".manifest.sha256"
    want_stamp = expected_output_stamp()
    vendor_tarball = tarballs_dir / "libdovi-3.3.2-vendor.tar.gz"
    if offline:
        for comp in manifest["components"]:
            ensure_tarball(comp, tarballs_dir, offline=True)
        verify_vendor(vendor_tarball, manifest)

    if (
        not force
        and (out_dir / "libmpv.2.dylib").is_file()
        and (out_dir / "include" / "mpv" / "client.h").is_file()
        and (out_dir / "include" / "mpv" / "stream_cb.h").is_file()
        and stamp_file.is_file()
        and stamp_file.read_text(encoding="utf-8").strip() == want_stamp
    ):
        return out_dir

    tools = resolve_build_tools()

    for d in (tarballs_dir, src_root, prefix / "lib" / "pkgconfig", prefix / "include", stamps, artifacts, out_dir):
        d.mkdir(parents=True, exist_ok=True)

    # Provide pkg-config shims for macOS system libraries used by FFmpeg/mpv
    (prefix / "lib" / "pkgconfig" / "libxml-2.0.pc").write_text(
        f"Name: libXML\n"
        f"Description: macOS system libxml2 library\n"
        f"Version: 2.9.13\n"
        f"Libs: -lxml2\n"
        f"Cflags: -I{sdk_path}/usr/include/libxml2\n",
        encoding="utf-8",
    )
    (prefix / "lib" / "pkgconfig" / "zlib.pc").write_text(
        f"Name: zlib\n"
        f"Description: macOS system zlib library\n"
        f"Version: 1.2.12\n"
        f"Libs: -lz\n"
        f"Cflags: -I{sdk_path}/usr/include\n",
        encoding="utf-8",
    )

    # Ensure all 26 tarballs are present and SHA-256 verified before compiling
    tb = {}
    for comp in manifest["components"]:
        tb[comp["name"]] = ensure_tarball(comp, tarballs_dir, offline=offline)

    env = base_env(prefix, sdk_path, tools)
    if offline:
        env['CARGO_NET_OFFLINE'] = 'true'
    recipe_key = manifest["recipe_version"] + "|" + want_stamp

    def key_for(*names):
        return hashlib.sha256(
            (recipe_key + "|" + "|".join(f"{n}:{comps[n]['sha256']}" for n in names)).encode()
        ).hexdigest()

    # 1. GMP 6.3.0
    if not step_done(stamps, "gmp", key_for("gmp")):
        log("\n==> [1/17] Building gmp 6.3.0...")
        src = extract_tarball(tb["gmp"], src_root / "gmp")
        e = env.copy()
        e["CFLAGS"] = env["CFLAGS"] + " -std=gnu17"
        run([
            "./configure", f"--prefix={prefix}", "--host=aarch64-apple-darwin",
            "--enable-static", "--disable-shared", "--with-pic", "--disable-assembly",
        ], cwd=src, env=e)
        run(["make", f"-j{jobs}"], cwd=src, env=e)
        run(["make", "install"], cwd=src, env=e)
        save_config_artifact(artifacts, "gmp/config.h", src / "config.h")
        mark_done(stamps, "gmp", key_for("gmp"))

    # 2. Nettle 3.10 (+ Hogweed)
    if not step_done(stamps, "nettle", key_for("gmp", "nettle")):
        log("\n==> [2/17] Building nettle 3.10 (libnettle + libhogweed)...")
        src = extract_tarball(tb["nettle"], src_root / "nettle")
        run([
            "./configure", f"--prefix={prefix}", "--host=aarch64-apple-darwin",
            "--enable-static", "--disable-shared", "--enable-pic",
            "--disable-assembler", "--disable-openssl", "--disable-documentation",
        ], cwd=src, env=env)
        run(["make", f"-j{jobs}"], cwd=src, env=env)
        run(["make", "install"], cwd=src, env=env)
        save_config_artifact(artifacts, "nettle/config.h", src / "config.h")
        mark_done(stamps, "nettle", key_for("gmp", "nettle"))

    # 3. GnuTLS 3.8.11
    if not step_done(stamps, "gnutls", key_for("gmp", "nettle", "gnutls")):
        log("\n==> [3/17] Building gnutls 3.8.11...")
        src = extract_tarball(tb["gnutls"], src_root / "gnutls")
        run([
            "./configure", f"--prefix={prefix}", "--host=aarch64-apple-darwin",
            "--enable-static", "--disable-shared", "--with-pic",
            "--with-included-libtasn1", "--with-included-unistring",
            "--with-default-trust-store-file=/etc/ssl/cert.pem",
            "--without-p11-kit", "--without-idn", "--without-brotli", "--without-zstd",
            "--without-tpm", "--without-tpm2",
            "--disable-cxx", "--disable-doc", "--disable-tools", "--disable-tests",
            "--disable-guile", "--disable-nls", "--disable-libdane",
            "--disable-full-test-suite", "--disable-valgrind-tests",
        ], cwd=src, env=env)
        run(["make", f"-j{jobs}"], cwd=src, env=env)
        run(["make", "install"], cwd=src, env=env)
        save_config_artifact(artifacts, "gnutls/config.h", src / "config.h")
        mark_done(stamps, "gnutls", key_for("gmp", "nettle", "gnutls"))

    # 4. libunibreak 6.1
    if not step_done(stamps, "libunibreak", key_for("libunibreak")):
        log("\n==> [4/17] Building libunibreak 6.1...")
        src = extract_tarball(tb["libunibreak"], src_root / "libunibreak")
        run([
            "./configure", f"--prefix={prefix}", "--enable-static", "--disable-shared", "--with-pic",
        ], cwd=src, env=env)
        run(["make", f"-j{jobs}"], cwd=src, env=env)
        run(["make", "install"], cwd=src, env=env)
        mark_done(stamps, "libunibreak", key_for("libunibreak"))

    # 5. FreeType 2.14.3
    if not step_done(stamps, "freetype", key_for("freetype")):
        log("\n==> [5/17] Building freetype 2.14.3...")
        src = extract_tarball(tb["freetype"], src_root / "freetype")
        run([
            "./configure", f"--prefix={prefix}", "--enable-static", "--disable-shared", "--with-pic",
            "--with-zlib=yes", "--with-bzip2=no", "--with-png=no", "--with-harfbuzz=no", "--with-brotli=no",
        ], cwd=src, env=env)
        run(["make", f"-j{jobs}"], cwd=src, env=env)
        run(["make", "install"], cwd=src, env=env)
        mark_done(stamps, "freetype", key_for("freetype"))

    # 6. FriBidi 1.0.16
    if not step_done(stamps, "fribidi", key_for("fribidi")):
        log("\n==> [6/17] Building fribidi 1.0.16...")
        src = extract_tarball(tb["fribidi"], src_root / "fribidi")
        bld = src / "build"
        run(["meson", "setup", str(bld), *meson_env_flags(prefix, sdk_path),
             "-Ddocs=false", "-Dbin=false", "-Dtests=false", "-Ddeprecated=false"], cwd=src, env=env)
        run(["ninja", "-C", str(bld), f"-j{jobs}", "install"], cwd=src, env=env)
        mark_done(stamps, "fribidi", key_for("fribidi"))

    # 7. HarfBuzz 14.2.0
    if not step_done(stamps, "harfbuzz", key_for("harfbuzz")):
        log("\n==> [7/17] Building harfbuzz 14.2.0...")
        src = extract_tarball(tb["harfbuzz"], src_root / "harfbuzz")
        bld = src / "build"
        run(["meson", "setup", str(bld), *meson_env_flags(prefix, sdk_path),
             "-Dglib=disabled", "-Dgobject=disabled", "-Dcairo=disabled", "-Dicu=disabled",
             "-Dfreetype=disabled", "-Dcoretext=enabled", "-Dtests=disabled",
             "-Ddocs=disabled", "-Dutilities=disabled", "-Dintrospection=disabled"], cwd=src, env=env)
        run(["ninja", "-C", str(bld), f"-j{jobs}", "install"], cwd=src, env=env)
        mark_done(stamps, "harfbuzz", key_for("harfbuzz"))

    # 8. libass 0.17.5
    if not step_done(stamps, "libass", key_for("libunibreak", "freetype", "fribidi", "harfbuzz", "libass")):
        log("\n==> [8/17] Building libass 0.17.5...")
        src = extract_tarball(tb["libass"], src_root / "libass")
        run([
            "./configure", f"--prefix={prefix}", "--enable-static", "--disable-shared", "--with-pic",
            "--enable-coretext", "--enable-libunibreak",
            "--disable-fontconfig", "--disable-directwrite", "--disable-asm",
        ], cwd=src, env=env)
        run(["make", f"-j{jobs}"], cwd=src, env=env)
        run(["make", "install"], cwd=src, env=env)
        save_config_artifact(artifacts, "libass/config.h", src / "config.h")
        mark_done(stamps, "libass", key_for("libunibreak", "freetype", "fribidi", "harfbuzz", "libass"))

    # 9. uchardet 0.0.8
    if not step_done(stamps, "uchardet", key_for("uchardet")):
        log("\n==> [9/17] Building uchardet 0.0.8...")
        src = extract_tarball(tb["uchardet"], src_root / "uchardet")
        bld = src / "build"
        run(["cmake", "-S", str(src), "-B", str(bld), *cmake_common_args(prefix, sdk_path, tools),
             "-DBUILD_SHARED_LIBS=OFF", "-DBUILD_STATIC=ON", "-DBUILD_BINARY=OFF"], env=env)
        run(["cmake", "--build", str(bld), f"-j{jobs}"], env=env)
        run(["cmake", "--install", str(bld)], env=env)
        mark_done(stamps, "uchardet", key_for("uchardet"))

    # 10. lcms2 2.17
    if not step_done(stamps, "lcms2", key_for("lcms2")):
        log("\n==> [10/17] Building lcms2 2.17...")
        src = extract_tarball(tb["lcms2"], src_root / "lcms2")
        bld = src / "build"
        run(["meson", "setup", str(bld), *meson_env_flags(prefix, sdk_path),
             "-Dutils=false", "-Dfastfloat=false", "-Dthreaded=false"], cwd=src, env=env)
        run(["ninja", "-C", str(bld), f"-j{jobs}", "install"], cwd=src, env=env)
        mark_done(stamps, "lcms2", key_for("lcms2"))

    # 11. dav1d 1.5.3
    if not step_done(stamps, "dav1d", key_for("dav1d")):
        log("\n==> [11/17] Building dav1d 1.5.3...")
        src = extract_tarball(tb["dav1d"], src_root / "dav1d")
        bld = src / "build"
        run(["meson", "setup", str(bld), *meson_env_flags(prefix, sdk_path),
             "-Denable_tools=false", "-Denable_tests=false", "-Denable_examples=false", "-Denable_docs=false"],
            cwd=src, env=env)
        run(["ninja", "-C", str(bld), f"-j{jobs}", "install"], cwd=src, env=env)
        mark_done(stamps, "dav1d", key_for("dav1d"))

    # 12. libdovi 3.3.2 (pinned Cargo.lock + vendored Rust crates for complete corresponding source)
    if not offline and vendor_tarball.is_file():
        verify_vendor(vendor_tarball, manifest)
    if not vendor_tarball.is_file() or not step_done(stamps, "libdovi", key_for("libdovi")):
        log("\n==> [12/17] Building libdovi 3.3.2 (stable Rust, --locked, vendored crates)...")
        src = extract_tarball(tb["libdovi"], src_root / "libdovi")
        dovi_dir = src / "dolby_vision"
        vendor_dir = src / "vendor"
        e = env.copy()
        e["RUSTFLAGS"] = f"-C panic=abort --remap-path-prefix={work_root}=/lumino-build"
        e["CARGO_HOME"] = str(work_root / "cargo-home")
        if vendor_tarball.is_file():
            with tarfile.open(vendor_tarball, "r:gz") as tf:
                safe_extract_tar(tf, src)
        else:
            if offline:
                sys.exit(f"Missing {vendor_tarball} in --offline mode")
            run(["cargo", "vendor", "--locked", str(vendor_dir)], cwd=dovi_dir, env=e)
            tmp_v = tarballs_dir / "libdovi-3.3.2-vendor.tar.gz.tmp"
            write_source_tar(vendor_dir, tmp_v, "vendor")
            verify_vendor(tmp_v, manifest)
            tmp_v.rename(vendor_tarball)

        cargo_cfg_dir = dovi_dir / ".cargo"
        cargo_cfg_dir.mkdir(exist_ok=True)
        (cargo_cfg_dir / "config.toml").write_text(
            '[source.crates-io]\nreplace-with = "vendored-sources"\n\n'
            f'[source.vendored-sources]\ndirectory = {json.dumps(str(vendor_dir))}\n',
            encoding="utf-8",
        )
        run([
            "cargo", "cinstall", "--offline", "--locked", "--release",
            "--no-default-features", "--features=capi",
            "--library-type=staticlib", f"--prefix={prefix}",
            f"--manifest-path={dovi_dir / 'Cargo.toml'}",
        ], cwd=dovi_dir, env=e)
        save_config_artifact(artifacts, "libdovi/Cargo.lock", dovi_dir / "Cargo.lock")
        mark_done(stamps, "libdovi", key_for("libdovi"))

    # 13a. Vulkan-Headers + SPIRV-Headers + SPIRV-Tools + SPIRV-Cross
    spv_key = key_for("Vulkan-Headers", "SPIRV-Headers", "SPIRV-Tools", "SPIRV-Cross")
    if not step_done(stamps, "spirv-deps", spv_key):
        log("\n==> [13a/17] Building Vulkan-Headers, SPIRV-Headers, SPIRV-Tools & SPIRV-Cross...")
        vk_hdr_src = extract_tarball(tb["Vulkan-Headers"], src_root / "Vulkan-Headers")
        for sub in ("vulkan", "vk_video"):
            dst = prefix / "include" / sub
            if dst.exists():
                shutil.rmtree(dst)
            shutil.copytree(vk_hdr_src / "include" / sub, dst)

        spv_hdr_src = extract_tarball(tb["SPIRV-Headers"], src_root / "SPIRV-Headers")
        spv_hdr_bld = spv_hdr_src / "build"
        run(["cmake", "-S", str(spv_hdr_src), "-B", str(spv_hdr_bld), *cmake_common_args(prefix, sdk_path, tools),
             "-DSPIRV_HEADERS_ENABLE_TESTS=OFF", "-DSPIRV_HEADERS_ENABLE_INSTALL=ON"], env=env)
        run(["cmake", "--install", str(spv_hdr_bld)], env=env)

        spv_tools_src = extract_tarball(tb["SPIRV-Tools"], src_root / "SPIRV-Tools")
        spv_tools_bld = spv_tools_src / "build"
        run(["cmake", "-S", str(spv_tools_src), "-B", str(spv_tools_bld), *cmake_common_args(prefix, sdk_path, tools),
             "-DBUILD_SHARED_LIBS=OFF", "-DSPIRV_SKIP_EXECUTABLES=ON", "-DSPIRV_SKIP_TESTS=ON",
             "-DSPIRV_WERROR=OFF", f"-DSPIRV-Headers_SOURCE_DIR={spv_hdr_src}"], env=env)
        run(["cmake", "--build", str(spv_tools_bld), f"-j{jobs}"], env=env)
        run(["cmake", "--install", str(spv_tools_bld)], env=env)
        for stray_dylib in (prefix / "lib").glob("*.dylib"):
            stray_dylib.unlink()

        spv_cross_src = extract_tarball(tb["SPIRV-Cross"], src_root / "SPIRV-Cross")
        sc_obj_dir = src_root / "spirv-cross-objs"
        if sc_obj_dir.exists():
            shutil.rmtree(sc_obj_dir)
        sc_obj_dir.mkdir(parents=True)
        sc_files = [
            "spirv_cfg.cpp",
            "spirv_cross.cpp",
            "spirv_cross_parsed_ir.cpp",
            "spirv_cross_util.cpp",
            "spirv_glsl.cpp",
            "spirv_msl.cpp",
            "spirv_parser.cpp",
            "spirv_reflect.cpp",
        ]
        sc_flags = [
            "/usr/bin/clang++", "-arch", "arm64", f"-mmacosx-version-min={MIN_MACOS}",
            "-isysroot", sdk_path, "-O2", "-std=c++17", "-fPIC", "-fvisibility=hidden",
            "-DNDEBUG=1", "-DSPIRV_CROSS_NAMESPACE_OVERRIDE=MVK_spirv_cross",
            f"-I{spv_cross_src}",
        ]
        sc_objs = []
        sc_cmds = []
        for fname in sc_files:
            obj = sc_obj_dir / (fname + ".o")
            sc_objs.append(obj)
            sc_cmds.append([*sc_flags, "-c", str(spv_cross_src / fname), "-o", str(obj)])
        with ThreadPoolExecutor(max_workers=jobs) as ex:
            list(ex.map(lambda c: subprocess.run(c, check=True, env=env, stdout=sys.stderr), sc_cmds))
        spv_cross_lib = prefix / "lib" / "libSPIRVCross.a"
        spv_cross_lib.unlink(missing_ok=True)
        run(["/usr/bin/ar", "rcs", str(spv_cross_lib), *[str(o) for o in sc_objs]], env=env)
        mark_done(stamps, "spirv-deps", spv_key)

    # 13b. MoltenVK 1.4.2
    mvk_key = key_for("Vulkan-Headers", "SPIRV-Headers", "SPIRV-Tools", "SPIRV-Cross", "cereal", "MoltenVK")
    if not step_done(stamps, "moltenvk", mvk_key):
        log("\n==> [13b/17] Building MoltenVK 1.4.2...")
        spv_cross_src = extract_tarball(tb["SPIRV-Cross"], src_root / "SPIRV-Cross")
        cereal_src = extract_tarball(tb["cereal"], src_root / "cereal")
        mvk_src = extract_tarball(tb["MoltenVK"], src_root / "MoltenVK")

        mvk_inc_dst = prefix / "include" / "MoltenVK"
        if mvk_inc_dst.exists():
            shutil.rmtree(mvk_inc_dst)
        shutil.copytree(mvk_src / "MoltenVK" / "MoltenVK" / "API", mvk_inc_dst)

        mvk_obj_dir = src_root / "moltenvk-objs"
        if mvk_obj_dir.exists():
            shutil.rmtree(mvk_obj_dir)
        mvk_obj_dir.mkdir(parents=True)

        # Generate mvkGitRevDerived.h (upstream Templates/cmake/mvkGitRevDerived.h.in)
        (mvk_obj_dir / "mvkGitRevDerived.h").write_text(
            '// Auto-generated by MoltenVK\nstatic const char* mvkRevString = "v1.4.2";\n',
            encoding="utf-8",
        )

        mvk_includes = [
            mvk_obj_dir,
            mvk_src / "MoltenVK" / "MoltenVK" / "API",
            mvk_src / "MoltenVK" / "MoltenVK",
            mvk_src / "MoltenVK" / "MoltenVK" / "Commands",
            mvk_src / "MoltenVK" / "MoltenVK" / "GPUObjects",
            mvk_src / "MoltenVK" / "MoltenVK" / "Layers",
            mvk_src / "MoltenVK" / "MoltenVK" / "OS",
            mvk_src / "MoltenVK" / "MoltenVK" / "Utility",
            mvk_src / "MoltenVK" / "MoltenVK" / "Vulkan",
            mvk_src / "MoltenVKShaderConverter" / "include",
            mvk_src / "MoltenVKShaderConverter" / "include" / "MoltenVKShaderConverter",
            mvk_src / "MoltenVKShaderConverter",
            mvk_src / "MoltenVKShaderConverter" / "MoltenVKShaderConverter",
            mvk_src / "Common",
            cereal_src / "include",
            spv_cross_src,
            prefix / "include",
        ]
        inc_args = [f"-I{p}" for p in mvk_includes]
        mvk_sources = (
            sorted((mvk_src / "MoltenVK" / "MoltenVK").rglob("*.mm"))
            + sorted((mvk_src / "MoltenVK" / "MoltenVK").rglob("*.m"))
            + sorted((mvk_src / "MoltenVK" / "MoltenVK").rglob("*.cpp"))
            + sorted((mvk_src / "MoltenVKShaderConverter" / "MoltenVKShaderConverter").rglob("*.mm"))
            + sorted((mvk_src / "MoltenVKShaderConverter" / "MoltenVKShaderConverter").rglob("*.cpp"))
            + [mvk_src / "Common" / "MVKOSExtensions.mm"]
        )
        log(f"  Compiling {len(mvk_sources)} MoltenVK 1.4.2 translation units...")
        mvk_objs = []
        mvk_cmds = []
        for idx, sfile in enumerate(mvk_sources):
            obj = mvk_obj_dir / f"{idx:03d}_{sfile.name}.o"
            mvk_objs.append(obj)
            is_c_objc = sfile.suffix in (".m", ".c")
            compiler = "/usr/bin/clang" if is_c_objc else "/usr/bin/clang++"
            std_flag = "-std=gnu11" if is_c_objc else "-std=c++17"
            cmd = [
                compiler, "-arch", "arm64", f"-mmacosx-version-min={MIN_MACOS}",
                "-isysroot", sdk_path, "-O2", std_flag, "-fPIC", "-fvisibility=hidden",
                "-DNDEBUG=1", "-DSPIRV_CROSS_NAMESPACE_OVERRIDE=MVK_spirv_cross",
                "-DMVK_FRAMEWORK_VERSION=1.4.2",
                "-DMVK_CONFIG_LOG_LEVEL=3",
                "-DMVK_USE_METAL_PRIVATE_API=0",
                "-Wno-deprecated-declarations",
                "-Wno-vla-cxx-extension",
                *inc_args,
                "-c", str(sfile), "-o", str(obj),
            ]
            mvk_cmds.append(cmd)
        with ThreadPoolExecutor(max_workers=jobs) as ex:
            list(ex.map(lambda c: subprocess.run(c, check=True, env=env, stdout=sys.stderr), mvk_cmds))

        mvk_lib = prefix / "lib" / "libMoltenVK.a"
        mvk_lib.unlink(missing_ok=True)
        run(["/usr/bin/ar", "rcs", str(mvk_lib), *[str(o) for o in mvk_objs]], env=env)

        # Write vulkan.pc pointing to our static MoltenVK + SPIRV-Cross + SPIRV-Tools
        (prefix / "lib" / "pkgconfig" / "vulkan.pc").write_text(
            f"prefix={prefix}\n"
            "exec_prefix=${prefix}\n"
            "libdir=${exec_prefix}/lib\n"
            "includedir=${prefix}/include\n\n"
            "Name: Vulkan-MoltenVK\n"
            "Description: Static MoltenVK Vulkan 1.4 implementation for macOS\n"
            "Version: 1.4.309\n"
            "Libs: -L${libdir} -lMoltenVK -lSPIRVCross -lSPIRV-Tools-opt -lSPIRV-Tools -lc++ "
            "-framework Metal -framework QuartzCore -framework IOSurface -framework IOKit "
            "-framework AppKit -framework Foundation -framework CoreGraphics\n"
            "Cflags: -I${includedir}\n",
            encoding="utf-8",
        )
        mark_done(stamps, "moltenvk", mvk_key)

    # 14. glslang 16.2.0 (for libplacebo runtime GLSL->SPIR-V compilation: Anime4K + CAS + gpu-next)
    if not step_done(stamps, "glslang", key_for("glslang")):
        log("\n==> [14/17] Building glslang 16.2.0...")
        src = extract_tarball(tb["glslang"], src_root / "glslang")
        bld = src / "build"
        run(["cmake", "-S", str(src), "-B", str(bld), *cmake_common_args(prefix, sdk_path, tools),
             "-DBUILD_SHARED_LIBS=OFF", "-DENABLE_OPT=OFF", "-DENABLE_GLSLANG_BINARIES=OFF",
             "-DENABLE_CTEST=OFF", "-DENABLE_HLSL=OFF", "-DBUILD_EXTERNAL=OFF",
             "-DALLOW_EXTERNAL_SPIRV_TOOLS=OFF"], env=env)
        run(["cmake", "--build", str(bld), f"-j{jobs}"], env=env)
        run(["cmake", "--install", str(bld)], env=env)
        mark_done(stamps, "glslang", key_for("glslang"))

    # 15. libplacebo 7.387.0
    lp_patch_hash = sha256_file(LIBPLACEBO_PATCH_PATH)
    lp_key = hashlib.sha256((key_for(
        "lcms2", "libdovi", "glslang", "MoltenVK", "fast_float", "jinja",
        "markupsafe", "libplacebo-Vulkan-Headers", "libplacebo",
    ) + "|" + lp_patch_hash).encode()).hexdigest()
    if not step_done(stamps, "libplacebo", lp_key):
        log("\n==> [15/17] Building libplacebo 7.387.0...")
        src = extract_tarball(tb["libplacebo"], src_root / "libplacebo")
        run(["patch", "-p1", "-i", str(LIBPLACEBO_PATCH_PATH)], cwd=src, env=env)
        # Populate pinned 3rdparty submodules strictly from our verified tarballs
        for sub_name, comp_name in [
            ("fast_float", "fast_float"),
            ("jinja", "jinja"),
            ("markupsafe", "markupsafe"),
            ("Vulkan-Headers", "libplacebo-Vulkan-Headers"),
        ]:
            extracted = extract_tarball(tb[comp_name], src_root / f"lp-3rd-{sub_name}")
            dst = src / "3rdparty" / sub_name
            if dst.exists():
                shutil.rmtree(dst)
            shutil.copytree(extracted, dst)

        e = env.copy()
        e["PYTHONPATH"] = f"{src / '3rdparty' / 'jinja' / 'src'}:{src / '3rdparty' / 'markupsafe' / 'src'}"
        bld = src / "build"
        run([
            "meson", "setup", str(bld), *meson_env_flags(prefix, sdk_path),
            "-Dvulkan=enabled",
            "-Dvk-proc-addr=enabled",
            f"-Dvulkan-sdk={prefix}",
            "-Dprefer_static=true",
            f"-Dvulkan-registry={src / '3rdparty' / 'Vulkan-Headers' / 'registry' / 'vk.xml'}",
            "-Dopengl=disabled", "-Dd3d11=disabled",
            "-Dlcms=enabled", "-Ddovi=enabled", "-Dlibdovi=enabled",
            "-Dglslang=enabled", "-Dshaderc=disabled",
            "-Dxxhash=disabled", "-Dunwind=disabled",
            "-Ddemos=false", "-Dtests=false", "-Dbench=false", "-Dfuzz=false",
        ], cwd=src, env=e)
        run(["ninja", "-C", str(bld), f"-j{jobs}", "install"], cwd=src, env=e)
        save_config_artifact(artifacts, "libplacebo/config.h", bld / "src" / "include" / "libplacebo" / "config.h")
        mark_done(stamps, "libplacebo", lp_key)

    # 16. FFmpeg n9.1 (LGPL-3.0-or-later, VideoToolbox, dav1d, libass, libplacebo, GnuTLS; no uavs3d/OpenSSL)
    ff_key = key_for("gnutls", "libass", "lcms2", "dav1d", "libplacebo", "ffmpeg")
    if not step_done(stamps, "ffmpeg", ff_key):
        print("\n==> [16/17] Building FFmpeg n9.1 (LGPLv3, playback-focused)...", file=sys.stderr, flush=True)
        src = extract_tarball(tb["ffmpeg"], src_root / "ffmpeg")
        # Pin explicit release version so ffbuild/version.sh never inspects any outer git repository
        (src / "FF_VERSION").write_text("n9.1\n", encoding="utf-8")
        extra_fw = " ".join(f"-framework {fw}" for fw in SYSTEM_FRAMEWORKS)
        run([
            "./configure",
            f"--prefix={prefix}",
            "--arch=arm64",
            "--target-os=darwin",
            "--cc=/usr/bin/clang",
            "--cxx=/usr/bin/clang++",
            "--enable-static", "--disable-shared",
            "--enable-pic", "--enable-optimizations", "--enable-neon", "--enable-asm",
            "--enable-version3", "--disable-gpl", "--disable-nonfree",
            "--disable-programs", "--disable-doc", "--disable-debug", "--enable-stripping",
            "--disable-devices", "--disable-outdevs", "--disable-indevs",
            "--disable-encoders", "--disable-muxers",
            "--enable-network",
            "--enable-videotoolbox",
            "--enable-libxml2", "--enable-zlib", "--enable-bzlib", "--enable-iconv",
            "--enable-gmp", "--enable-gnutls",
            "--enable-libdav1d",
            "--enable-libass",
            "--enable-lcms2",
            "--enable-vulkan", "--enable-libplacebo",
            "--disable-openssl", "--disable-sdl2", "--disable-xlib", "--disable-libxcb",
            "--disable-vaapi", "--disable-vdpau", "--disable-amf",
            "--disable-d3d11va", "--disable-d3d12va", "--disable-dxva2",
            "--disable-lzma", "--disable-appkit", "--disable-avfoundation", "--disable-coreimage",
            "--pkg-config-flags=--static",
            f"--extra-cflags=-arch arm64 -mmacosx-version-min={MIN_MACOS} -isysroot {sdk_path} -I{prefix}/include",
            f"--extra-cxxflags=-arch arm64 -mmacosx-version-min={MIN_MACOS} -isysroot {sdk_path} -I{prefix}/include",
            f"--extra-ldflags=-arch arm64 -mmacosx-version-min={MIN_MACOS} -isysroot {sdk_path} -L{prefix}/lib",
            f"--extra-libs=-lc++ {extra_fw}",
        ], cwd=src, env=env)
        run(["make", f"-j{jobs}"], cwd=src, env=env)
        run(["make", "install"], cwd=src, env=env)
        save_config_artifact(artifacts, "ffmpeg/config.h", src / "config.h")
        mark_done(stamps, "ffmpeg", ff_key)

    # 17. mpv 0.42.0 (LGPL-2.1-or-later, MoltenVK CAMetalLayer + live resize patch, no LuaJIT/libbluray)
    patch_hash = sha256_file(MPV_PATCH_PATH)
    mpv_key = hashlib.sha256((key_for("ffmpeg", "libplacebo", "uchardet", "mpv") + "|" + patch_hash).encode()).hexdigest()
    if not step_done(stamps, "mpv", mpv_key):
        log("\n==> [17/17] Building mpv 0.42.0 (with source MoltenVK context & resize patch)...")
        src = extract_tarball(tb["mpv"], src_root / "mpv")
        run(["patch", "-p1", "-i", str(MPV_PATCH_PATH)], cwd=src, env=env)
        bld = src / "build"
        run([
            "meson", "setup", str(bld), *meson_env_flags(prefix, sdk_path),
            "-Dlibmpv=true", "-Dcplayer=false", "-Dgpl=false",
            "-Dvulkan=enabled", "-Dmoltenvk=enabled", "-Dvideotoolbox-pl=enabled",
            "-Dcoreaudio=enabled", "-Davfoundation=enabled",
            "-Duchardet=enabled", "-Diconv=enabled", "-Dlcms2=enabled",
            "-Dlua=disabled", "-Dlibbluray=disabled", "-Djavascript=disabled",
            "-Drubberband=disabled", "-Dzimg=disabled", "-Djpeg=disabled",
            "-Dvapoursynth=disabled", "-Dlibarchive=disabled",
            "-Dgl=disabled", "-Dcocoa=disabled", "-Dswift-build=disabled",
            "-Dmacos-cocoa-cb=disabled", "-Dmacos-media-player=disabled", "-Dmacos-touchbar=disabled",
            "-Dmanpage-build=disabled", "-Dhtml-build=disabled", "-Dpdf-build=disabled",
            "-Dtests=false",
        ], cwd=src, env=env)
        run(["ninja", "-C", str(bld), f"-j{jobs}", "install"], cwd=src, env=env)
        save_config_artifact(artifacts, "mpv/config.h", bld / "config.h")
        mark_done(stamps, "mpv", mpv_key)

    # 18. Link unified self-contained arm64 macOS 14.0+ libmpv.2.dylib
    log("\n==> Linking unified arm64 macOS 14.0+ libmpv.2.dylib...")
    libmpv_a = prefix / "lib" / "libmpv.a"
    if not libmpv_a.is_file():
        sys.exit(f"Missing {libmpv_a}")

    nm_out = run(["/usr/bin/nm", "-gU", str(libmpv_a)], capture=True)
    exports = sorted({
        parts[-1]
        for line in nm_out.splitlines()
        if (parts := line.split()) and parts[-1].startswith("_mpv_")
    })
    if "_mpv_create" not in exports or "_mpv_initialize" not in exports:
        sys.exit("Failed to collect public _mpv_* exports from libmpv.a")
    exports_path = out_dir / "mpv.exports"
    exports_path.write_text("\n".join(exports) + "\n", encoding="utf-8")

    # Explicit curated static library set (excludes unused harfbuzz-subset/gpu and spirv-tools cli libs)
    other_archives = []
    for name in LINKED_STATIC_ARCHIVES:
        p = prefix / "lib" / name
        if not p.is_file():
            sys.exit(f"Missing expected static archive: {p}")
        other_archives.append(p)
    link_map = out_dir / "libmpv.link.map"
    tmp_dylib = out_dir / "libmpv.2.dylib.tmp"
    dylib_path = out_dir / "libmpv.2.dylib"

    link_cmd = [
        "/usr/bin/clang++",
        "-arch", "arm64",
        f"-mmacosx-version-min={MIN_MACOS}",
        "-isysroot", sdk_path,
        "-dynamiclib",
        "-ObjC",
        "-install_name", "@rpath/libmpv.2.dylib",
        "-compatibility_version", "2.0.0",
        "-current_version", "2.0.0",
        "-Wl,-dead_strip",
        "-Wl,-exported_symbols_list", str(exports_path),
        f"-Wl,-map,{link_map}",
        "-Wl,-force_load", str(libmpv_a),
    ]
    link_cmd.extend(str(a) for a in other_archives)
    for fw in SYSTEM_FRAMEWORKS:
        link_cmd.extend(["-framework", fw])
    link_cmd.extend(SYSTEM_LIBS)
    link_cmd.extend(["-o", str(tmp_dylib)])

    run(link_cmd, env=env)
    tmp_dylib.rename(dylib_path)
    os.chmod(dylib_path, 0o755)

    symlink_path = out_dir / "libmpv.dylib"
    if symlink_path.exists() or symlink_path.is_symlink():
        symlink_path.unlink()
    os.symlink("libmpv.2.dylib", symlink_path)

    # Copy mpv public headers
    inc_dst = out_dir / "include" / "mpv"
    if inc_dst.exists():
        shutil.rmtree(inc_dst)
    shutil.copytree(prefix / "include" / "mpv", inc_dst)

    # Strict audit of the freshly linked libmpv.2.dylib
    audit_dylib(dylib_path)

    # Save link map & build metadata (sanitize absolute build-tree path for clean archival)
    meta = collect_build_metadata(manifest, dylib_path, link_map, vendor_tarball, sdk_path, env)
    (out_dir / "BUILD_METADATA.json").write_text(json.dumps(meta, indent=2) + "\n", encoding="utf-8")
    save_config_artifact(artifacts, "BUILD_METADATA.json", out_dir / "BUILD_METADATA.json")
    sanitized_map = (
        link_map.read_text(encoding="utf-8", errors="ignore")
        .replace(str(work_root), "<work-root>")
        .replace(str(PROJECT_DIR), "<lumino-root>")
    )
    map_dst = artifacts / "libmpv.link.map"
    map_dst.parent.mkdir(parents=True, exist_ok=True)
    map_dst.write_text(sanitized_map, encoding="utf-8")

    stamp_file.write_text(want_stamp + "\n", encoding="utf-8")

    sz_mb = dylib_path.stat().st_size / (1024 * 1024)
    log(f"\n==> SUCCESS: Built self-contained libmpv.2.dylib ({sz_mb:.2f} MiB) at {dylib_path}")
    return out_dir


def audit_dylib(dylib_path: Path):
    archs = subprocess.check_output(["lipo", "-archs", str(dylib_path)], text=True).strip().split()
    if archs != ["arm64"]:
        sys.exit(f"Unexpected archs on {dylib_path}: {archs}")
    otool_l = subprocess.check_output(["otool", "-l", str(dylib_path)], text=True)
    minos = None
    dylibs = []
    cur = None
    for line in otool_l.splitlines():
        s = line.strip()
        if s.startswith("cmd "):
            cur = s.split()[1]
        elif s.startswith("name ") and cur in ("LC_LOAD_DYLIB", "LC_LOAD_WEAK_DYLIB", "LC_REEXPORT_DYLIB"):
            dylibs.append(s[5:].split(" (offset")[0].strip())
        elif s.startswith("minos ") and cur == "LC_BUILD_VERSION":
            minos = s[6:].strip()
    if minos != "14.0":
        sys.exit(f"Unexpected minos on {dylib_path}: {minos} (expected 14.0)")
    bad = [d for d in dylibs if not (d.startswith("/System/") or d.startswith("/usr/lib/"))]
    if bad:
        sys.exit(f"Disallowed non-system dynamic dependencies in {dylib_path}: {bad}")
    if any("/usr/lib/libhvf.dylib" == d for d in dylibs):
        sys.exit(f"Found macOS 15.4+ libhvf.dylib in {dylib_path}")
    log(f"  Audit OK: arm64, minos={minos}, {len(dylibs)} system-only dynamic libs, ZERO /opt/homebrew refs.")


def collect_build_metadata(manifest, dylib_path: Path, link_map: Path, vendor_tarball: Path, sdk_path: str, env: dict):
    def tool_ver(cmd):
        try:
            return subprocess.check_output(cmd, env=env, text=True, stderr=subprocess.STDOUT).splitlines()[0].strip()
        except Exception:
            return "unknown"

    # Count retained archive members per .a from link map
    archive_members = {}
    in_symbols = False
    for line in link_map.read_text(encoding="utf-8", errors="ignore").splitlines():
        if line.startswith("# Object files:"):
            in_symbols = True
            continue
        if line.startswith("# Sections:"):
            break
        if in_symbols and ".a(" in line:
            part = line.split("]", 1)[-1].strip()
            a_name = os.path.basename(part.split(".a(", 1)[0] + ".a")
            member = part.split(".a(", 1)[1].rstrip(")")
            archive_members.setdefault(a_name, set()).add(member)

    return {
        "recipe_version": manifest["recipe_version"],
        "target": manifest["target"],
        "dylib_sha256": sha256_file(dylib_path),
        "dylib_size_bytes": dylib_path.stat().st_size,
        "libdovi_vendor_sha256": sha256_file(vendor_tarball) if vendor_tarball.is_file() else None,
        "recipe_digest": expected_output_stamp(),
        "host_arch": platform.machine(),
        "sdk_basename": os.path.basename(sdk_path),
        "tools": {
            "clang": tool_ver(["/usr/bin/clang", "--version"]),
            "meson": tool_ver(["meson", "--version"]),
            "ninja": tool_ver(["ninja", "--version"]),
            "cmake": tool_ver(["cmake", "--version"]),
            "rustc": tool_ver(["rustc", "--version"]),
            "cargo_c": tool_ver(["cargo-cinstall", "--version"]),
            "pkgconf": tool_ver([env["PKG_CONFIG"], "--version"]),
        },
        "retained_archive_member_counts": {k: len(v) for k, v in sorted(archive_members.items())},
        "components": manifest["components"],
    }


def archive_corresponding_source(work_root: Path, output_tar_gz: Path):
    """
    Create the complete GPLv3 / LGPL Corresponding Source bundle containing:
    - Clean Lumino source tree (via Scripts/source_release.py)
    - All 26 SHA-256-verified upstream source tarballs
    - libdovi vendored Rust crates tarball
    - Build metadata, generated config.h files, and link map
    """
    manifest, _ = load_manifest()
    tarballs_dir = work_root / "tarballs"
    artifacts_dir = work_root / "config-artifacts"
    vendor_tarball = tarballs_dir / "libdovi-3.3.2-vendor.tar.gz"
    if not vendor_tarball.is_file() or not (artifacts_dir / "libmpv.link.map").is_file():
        sys.exit("Missing vendor archive or build evidence; build first.")

    output_tar_gz = output_tar_gz.resolve()
    output_tar_gz.parent.mkdir(parents=True, exist_ok=True)

    with tempfile.TemporaryDirectory() as tmp:
        stage = Path(tmp) / output_tar_gz.name.removesuffix(".tar.gz")
        stage.mkdir(parents=True)

        # 1. Clean reviewed Lumino source
        run([sys.executable, str(SCRIPT_DIR / "source_release.py"), str(stage / "LuminoMac")])

        # 2. All verified upstream source tarballs + libdovi vendor crates
        up_dst = stage / "upstream-sources"
        up_dst.mkdir()
        for comp in manifest["components"]:
            src = ensure_tarball(comp, tarballs_dir, offline=True)
            shutil.copy2(src, up_dst / src.name)
        # Older local caches may have matching files but contain personal tar metadata.
        verify_vendor(vendor_tarball, manifest)
        with tempfile.TemporaryDirectory(dir=tmp) as vendor_tmp:
            with tarfile.open(vendor_tarball, "r:gz") as tf:
                safe_extract_tar(tf, Path(vendor_tmp))
            packaged_vendor = up_dst / vendor_tarball.name
            write_source_tar(Path(vendor_tmp) / "vendor", packaged_vendor, "vendor")
            verify_vendor(packaged_vendor, manifest)

        # 3. Build evidence & config.h artifacts (sanitize local build-root paths)
        ev_dst = stage / "build-evidence"
        if artifacts_dir.is_dir():
            shutil.copytree(artifacts_dir, ev_dst)
            meta_path = ev_dst / "BUILD_METADATA.json"
            meta = json.loads(meta_path.read_text(encoding="utf-8"))
            if meta["recipe_digest"] != expected_output_stamp() or meta["components"] != manifest["components"]:
                sys.exit("Build evidence is stale. Rebuild before archiving.")
            meta["libdovi_vendor_sha256"] = sha256_file(packaged_vendor)
            meta_path.write_text(json.dumps(meta, indent=2) + "\n", encoding="utf-8")
            root_str = str(PROJECT_DIR)
            work_str = str(work_root)
            for p in ev_dst.rglob("*"):
                if p.is_file() and p.suffix in (".h", ".map", ".json", ".txt"):
                    txt = p.read_text(encoding="utf-8", errors="ignore")
                    new_txt = txt.replace(work_str, "<work-root>").replace(root_str, "<lumino-root>")
                    if new_txt != txt:
                        p.write_text(new_txt, encoding="utf-8")

        # 4. Top-level instructions
        (stage / "README-CORRESPONDING-SOURCE.txt").write_text(
            "Lumino Complete Corresponding Source Archive (GPL-3.0-or-later)\n"
            "===============================================================\n\n"
            "Contents:\n"
            "  LuminoMac/         Complete Lumino Swift/AppKit source, build scripts,\n"
            "                     patches (Scripts/patches/), shaders, and LICENSES/.\n"
            "  upstream-sources/  All 26 SHA-256-verified upstream source tarballs plus\n"
            "                     libdovi-3.3.2-vendor.tar.gz (all vendored Rust crates).\n"
            "  build-evidence/    Exact compiler/tool versions, generated config.h files,\n"
            "                     link map, and final libmpv.2.dylib SHA-256.\n\n"
            "To rebuild libmpv.2.dylib completely offline from this archive on Apple Silicon macOS:\n"
            "  1. Copy upstream-sources/* into LuminoMac/.build/source-build/tarballs/\n"
            "  2. cd LuminoMac\n"
            "  3. python3 Scripts/build_libmpv_from_source.py --offline\n"
            "  4. CODESIGN_IDENTITY=- bash Scripts/bundle_app.sh --standalone ../Lumino.app\n",
            encoding="utf-8",
        )

        tmp_out = output_tar_gz.with_suffix(".gz.tmp")
        write_source_tar(stage, tmp_out, stage.name)
        tmp_out.rename(output_tar_gz)

    digest = sha256_file(output_tar_gz)
    output_tar_gz.with_suffix(".gz.sha256").write_text(f"{digest}  {output_tar_gz.name}\n", encoding="utf-8")
    sz_mb = output_tar_gz.stat().st_size / (1024 * 1024)
    log(f"==> Corresponding Source archive ready ({sz_mb:.1f} MiB): {output_tar_gz}")
    log(f"    SHA-256: {digest}")


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--work-dir", type=Path, default=PROJECT_DIR / ".build" / "source-build")
    parser.add_argument("--jobs", type=int, default=max(4, os.cpu_count() or 8))
    parser.add_argument("--archive-source", type=Path, default=None,
                        help="After building, package Complete Corresponding Source .tar.gz here")
    parser.add_argument("--archive-only", action="store_true",
                        help="Skip building and only package Complete Corresponding Source")
    parser.add_argument("--force", action="store_true",
                        help="Force re-linking even if output stamp matches")
    parser.add_argument("--offline", action="store_true",
                        help="Refuse network downloads; require all tarballs and libdovi vendor archive locally")
    args = parser.parse_args()

    if not args.archive_only:
        out_dir = build_all(args.work_dir.resolve(), args.jobs, force=args.force, offline=args.offline)
        if args.archive_source is None:
            print(out_dir)
    if args.archive_source is not None:
        archive_corresponding_source(args.work_dir.resolve(), args.archive_source)


if __name__ == "__main__":
    main()
