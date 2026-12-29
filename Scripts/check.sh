#!/usr/bin/env bash
set -euo pipefail
ORIG_PWD="$PWD"
cd "$(dirname "$0")/.."
mkdir -p .build
work="$(mktemp -d "$PWD/.build/regression.XXXXXX")"
trap 'rm -rf "$work"' EXIT

MODE="regression"
LIB_ARG=""
BUILD_ONLY_OUT=""
while [[ $# -gt 0 ]]; do
    case "$1" in
        --network)
            MODE="network"
            shift
            ;;
        --render)
            MODE="render"
            shift
            ;;
        --build-only)
            if [[ $# -lt 2 ]]; then
                echo "ERROR: --build-only requires an output path" >&2
                exit 1
            fi
            BUILD_ONLY_OUT="$2"
            shift 2
            ;;
        *)
            if [[ -z "$LIB_ARG" ]]; then
                LIB_ARG="$1"
            fi
            shift
            ;;
    esac
done

if [[ -n "$LIB_ARG" ]]; then
    if [[ -d "$LIB_ARG" ]]; then
        libs="$(cd "$LIB_ARG" && pwd -P)"
    else
        libs="$(cd "$ORIG_PWD/$LIB_ARG" && pwd -P)"
    fi
else
    libs="$(python3 Scripts/bundle_dylibs.py --prepare)"
fi

mpv="$libs/libmpv.2.dylib"
test -f "$mpv"
inc_dir="$libs/include"
if [[ ! -f "$inc_dir/mpv/client.h" ]]; then
    inc_dir="$PWD/.build/source-mpv-arm64/include"
fi
test -f "$inc_dir/mpv/client.h"
sources=()
while IFS= read -r -d '' file; do sources+=("$file"); done < <(find Sources/Lumino -name '*.swift' -print0)
ln -s "$mpv" "$work/libmpv.dylib"
sdk="${SDKROOT:-}"
if [[ -z "$sdk" || ! -d "$sdk" ]]; then
    if [[ -d "/Library/Developer/CommandLineTools/SDKs/MacOSX26.5.sdk" ]]; then
        sdk="/Library/Developer/CommandLineTools/SDKs/MacOSX26.5.sdk"
    else
        sdk="$(xcrun --show-sdk-path)"
    fi
fi
test_args=(-D LUMINO_CHECKS Tests/Regression.swift Tests/DanmakuRegression.swift)
if [[ "$MODE" == "network" ]]; then test_args=(-D LUMINO_CHECKS Tests/NetworkCheck.swift); fi
if [[ "$MODE" == "render" ]]; then test_args=(-D LUMINO_RENDER_CHECKS Tests/RenderCheck.swift); fi
OUT_BIN="$work/checks"
if [[ -n "$BUILD_ONLY_OUT" ]]; then
    if [[ "$BUILD_ONLY_OUT" = /* ]]; then
        OUT_BIN="$BUILD_ONLY_OUT"
    else
        OUT_BIN="$ORIG_PWD/$BUILD_ONLY_OUT"
    fi
fi
swiftc -swift-version 5 -parse-as-library -module-name LuminoChecks \
  -target arm64-apple-macosx14.0 -sdk "$sdk" -module-cache-path "$PWD/.build/check-module-cache" \
  -I Sources/CLibMPV -I "$inc_dir" -L "$work" -lmpv -Xlinker -rpath -Xlinker "$libs" \
  "${sources[@]}" "${test_args[@]}" -o "$OUT_BIN"
if [[ -z "$BUILD_ONLY_OUT" ]]; then
    if [[ "$MODE" == "network" ]]; then
        python3 -B Tests/range_server.py "$OUT_BIN"
    elif [[ "$MODE" == "render" ]] && command -v ffmpeg >/dev/null 2>&1; then
        python3 -B Tests/range_server.py "$OUT_BIN" --window
    else
        "$OUT_BIN"
    fi
fi
