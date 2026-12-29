#!/usr/bin/env bash
set -euo pipefail

PROJECT_DIR="$(cd "$(dirname "$0")/.." && pwd -P)"
STANDALONE=true
STRICT_MACOS14=true
CODESIGN_ID="${CODESIGN_IDENTITY:--}"

while [[ $# -gt 0 ]]; do
    case "$1" in
        --standalone)
            STANDALONE=true
            shift
            ;;
        --dev-linked)
            STANDALONE=false
            shift
            ;;
        --strict-macos14)
            STRICT_MACOS14=true
            shift
            ;;
        --)
            shift
            break
            ;;
        -*)
            echo "Unknown option: $1" >&2
            echo "Usage: $0 [--standalone|--dev-linked] [--strict-macos14] [/path/to/Lumino.app]" >&2
            exit 1
            ;;
        *)
            break
            ;;
    esac
done

APP_OUTPUT_RAW="${1:-$PROJECT_DIR/../Lumino.app}"
APP_OUTPUT_RAW="${APP_OUTPUT_RAW%/}"
APP_BASENAME="$(basename "$APP_OUTPUT_RAW")"
APP_PARENT_RAW="$(dirname "$APP_OUTPUT_RAW")"

# P0-07: Strictly validate output path so a mistyped argument can NEVER delete a workspace/home/Desktop directory
if [[ "$APP_BASENAME" != "Lumino.app" && "$APP_BASENAME" != "Lumino-Dev.app" ]]; then
    echo "ERROR: Output bundle name must be 'Lumino.app' or 'Lumino-Dev.app' (got '$APP_BASENAME')." >&2
    exit 1
fi
if [[ -L "$APP_OUTPUT_RAW" ]]; then
    echo "ERROR: Refusing to replace symlink target: $APP_OUTPUT_RAW" >&2
    exit 1
fi

mkdir -p "$APP_PARENT_RAW"
APP_PARENT="$(cd "$APP_PARENT_RAW" && pwd -P)"
APP_OUTPUT="${APP_PARENT}/${APP_BASENAME}"
if [[ -L "$APP_OUTPUT" ]]; then
    echo "ERROR: Refusing to replace symlink target: $APP_OUTPUT" >&2
    exit 1
fi

if [[ "$APP_OUTPUT" == "/" || "$APP_OUTPUT" == "$HOME" || "$APP_OUTPUT" == "$PROJECT_DIR" || "$PROJECT_DIR" == "$APP_OUTPUT"/* ]]; then
    echo "ERROR: Refusing unsafe output path: $APP_OUTPUT" >&2
    exit 1
fi

# Verify existing target belongs to Lumino (com.lumino.mac) before replacing
if [[ -e "$APP_OUTPUT" ]]; then
    EXISTING_PLIST="${APP_OUTPUT}/Contents/Info.plist"
    if [[ ! -f "$EXISTING_PLIST" ]]; then
        echo "ERROR: Existing path '$APP_OUTPUT' is not a valid .app bundle (missing Contents/Info.plist). Refusing to delete." >&2
        exit 1
    fi
    EXISTING_ID="$(/usr/libexec/PlistBuddy -c 'Print :CFBundleIdentifier' "$EXISTING_PLIST" 2>/dev/null || true)"
    if [[ "$EXISTING_ID" != "com.lumino.mac" ]]; then
        echo "ERROR: Existing bundle '$APP_OUTPUT' has CFBundleIdentifier='${EXISTING_ID:-<none>}', expected 'com.lumino.mac'. Refusing to overwrite." >&2
        exit 1
    fi
fi

if [[ -z "${SDKROOT:-}" || ! -d "${SDKROOT:-}" ]]; then
    if [[ -d "/Library/Developer/CommandLineTools/SDKs/MacOSX26.5.sdk" ]]; then
        SDKROOT="/Library/Developer/CommandLineTools/SDKs/MacOSX26.5.sdk"
    else
        SDKROOT="$(xcrun --show-sdk-path)"
    fi
    export SDKROOT
fi
CACHE_DIR="$PROJECT_DIR/.build/bundle-cache"
export TMPDIR="$CACHE_DIR/tmp"
export CLANG_MODULE_CACHE_PATH="$CACHE_DIR/clang"
mkdir -p "$TMPDIR" "$CLANG_MODULE_CACHE_PATH" "$CACHE_DIR/swiftpm"

echo "==> 1. Generating Lumino macOS App Icon..."
swift "$PROJECT_DIR/Scripts/generate_icon.swift" "$PROJECT_DIR/Resources/AppIcon.icns"

echo "==> 2. Building Lumino (Apple Silicon arm64 release)..."
cd "$PROJECT_DIR"
if [[ -z "${LUMINO_MPV_DIR:-}" ]]; then
    LUMINO_MPV_DIR="$(python3 Scripts/bundle_dylibs.py --prepare)"
fi
LUMINO_MPV_DIR="$(cd "$LUMINO_MPV_DIR" && pwd -P)"
export LUMINO_MPV_DIR
test -f "$LUMINO_MPV_DIR/libmpv.2.dylib"
test -f "$LUMINO_MPV_DIR/include/mpv/client.h"
export LUMINO_INCLUDE_DIR="$LUMINO_MPV_DIR/include"
export LUMINO_LINK_DIR="$PROJECT_DIR/.build/mpv-link"
mkdir -p "$LUMINO_LINK_DIR"
ln -sfn "$LUMINO_MPV_DIR/libmpv.2.dylib" "$LUMINO_LINK_DIR/libmpv.dylib"
ln -sfn "$LUMINO_MPV_DIR/libmpv.2.dylib" "$LUMINO_LINK_DIR/libmpv.2.dylib"
swift build -c release --cache-path "$CACHE_DIR/swiftpm" --disable-sandbox

BIN_PATH="$PROJECT_DIR/.build/release/Lumino"
if [[ ! -f "$BIN_PATH" ]]; then
    echo "Error: Built binary not found at $BIN_PATH" >&2
    exit 1
fi

# Assemble & sign inside a temporary sibling staging bundle before atomically swapping (P0-07)
STAGING_APP="$(mktemp -d "$APP_PARENT/.$APP_BASENAME.staging.XXXXXX")"
chmod 755 "$STAGING_APP"
cleanup_staging() {
    rm -rf "$STAGING_APP"
}
trap cleanup_staging EXIT

if [[ "$STANDALONE" == true ]]; then
    echo "==> 3. Assembling STANDALONE Lumino.app bundle into staging..."
else
    echo "==> 3. Assembling DEV Lumino.app bundle (links unified source-mpv-arm64 libmpv) into staging..."
fi

mkdir -p "$STAGING_APP/Contents/MacOS"
mkdir -p "$STAGING_APP/Contents/Resources/Shaders"
mkdir -p "$STAGING_APP/Contents/Frameworks"

cp "$BIN_PATH" "$STAGING_APP/Contents/MacOS/Lumino"
cp "$PROJECT_DIR/Resources/AppIcon.icns" "$STAGING_APP/Contents/Resources/AppIcon.icns"
cp "$PROJECT_DIR/Resources/Shaders/"*.glsl "$STAGING_APP/Contents/Resources/Shaders/"

# Include attribution in the signed resources. Only ship reviewed files.
LEGAL="$STAGING_APP/Contents/Resources/Legal"
python3 "$PROJECT_DIR/Scripts/source_release.py" --legal "$LEGAL"

# Keep the SwiftPM fallback version and the packaged app in lockstep.
VERSION_SOURCE="$PROJECT_DIR/Sources/Lumino/Models/AppModels.swift"
APP_VERSION="$(sed -nE 's/^    static let fallback = "([0-9]+\.[0-9]+\.[0-9]+)"$/\1/p' "$VERSION_SOURCE")"
APP_BUILD="$(sed -nE 's/^    static let build = ([0-9]+)$/\1/p' "$VERSION_SOURCE")"
[[ "$APP_VERSION" =~ ^[0-9]+\.[0-9]+\.[0-9]+$ && "$APP_BUILD" =~ ^[0-9]+$ ]] || {
    echo "Invalid LuminoVersion in AppModels.swift" >&2
    exit 1
}
cat > "$STAGING_APP/Contents/Info.plist" <<EOF
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
    <key>CFBundleName</key>
    <string>Lumino</string>
    <key>CFBundleDisplayName</key>
    <string>Lumino</string>
    <key>CFBundleIdentifier</key>
    <string>com.lumino.mac</string>
    <key>CFBundleVersion</key>
    <string>$APP_BUILD</string>
    <key>CFBundleShortVersionString</key>
    <string>$APP_VERSION</string>
    <key>CFBundlePackageType</key>
    <string>APPL</string>
    <key>CFBundleExecutable</key>
    <string>Lumino</string>
    <key>CFBundleIconFile</key>
    <string>AppIcon</string>
    <key>LSMinimumSystemVersion</key>
    <string>14.0</string>
    <key>LSApplicationCategoryType</key>
    <string>public.app-category.video</string>
    <key>NSHighResolutionCapable</key>
    <true/>
    <key>NSSupportsAutomaticGraphicsSwitching</key>
    <true/>
    <key>NSAppTransportSecurity</key>
    <dict>
        <key>NSAllowsArbitraryLoads</key>
        <true/>
    </dict>
    <key>CFBundleDocumentTypes</key>
    <array>
        <dict>
            <key>CFBundleTypeName</key>
            <string>Video File</string>
            <key>CFBundleTypeRole</key>
            <string>Viewer</string>
            <key>LSHandlerRank</key>
            <string>Alternate</string>
            <key>LSItemContentTypes</key>
            <array>
                <string>public.movie</string>
                <string>public.mpeg-4</string>
                <string>com.apple.quicktime-movie</string>
                <string>org.matroska.mkv</string>
                <string>public.avi</string>
                <string>org.webmproject.webm</string>
            </array>
            <key>CFBundleTypeExtensions</key>
            <array>
                <string>mkv</string>
                <string>mp4</string>
                <string>mov</string>
                <string>avi</string>
                <string>webm</string>
                <string>flv</string>
                <string>ts</string>
                <string>m2ts</string>
            </array>
        </dict>
    </array>
</dict>
</plist>
EOF

SIGN_ARGS=(--force --sign "$CODESIGN_ID")
if [[ "$CODESIGN_ID" != "-" ]]; then
    SIGN_ARGS+=(--options runtime --timestamp)
fi

if [[ "$STANDALONE" == true ]]; then
    echo "==> 4. Bundling & auditing standalone libmpv/FFmpeg dylibs..."
    DYLIB_ARGS=("$STAGING_APP")
    if [[ "$STRICT_MACOS14" == true ]]; then
        DYLIB_ARGS+=(--strict-macos14)
    fi
    python3 "$PROJECT_DIR/Scripts/bundle_dylibs.py" "${DYLIB_ARGS[@]}"

    echo "==> 5. Signing bundled Frameworks bottom-up (identity: ${CODESIGN_ID})..."
    while IFS= read -r -d '' dylib; do
        codesign "${SIGN_ARGS[@]}" "$dylib"
    done < <(find "$STAGING_APP/Contents/Frameworks" -type f -name "*.dylib" -print0)
fi

echo "==> Signing Lumino.app bundle (identity: ${CODESIGN_ID})..."
codesign "${SIGN_ARGS[@]}" "$STAGING_APP"
codesign --verify --deep --strict "$STAGING_APP"

# Atomic exchange leaves the old, validated bundle at the temporary path.
python3 - "$STAGING_APP" "$APP_OUTPUT" <<'PYTHON'
import ctypes, os, sys
src, dst = sys.argv[1:]
if os.path.lexists(dst):
    libc = ctypes.CDLL(None, use_errno=True)
    if libc.renamex_np(os.fsencode(src), os.fsencode(dst), 2):  # RENAME_SWAP
        raise OSError(ctypes.get_errno(), "Could not swap app bundles")
else:
    os.rename(src, dst)
PYTHON

if [[ "$STANDALONE" == true ]]; then
    echo "==> Done! Standalone app bundle ready at: $APP_OUTPUT"
else
    echo "==> Done! Dev app bundle (links unified source-mpv-arm64 libmpv) ready at: $APP_OUTPUT"
fi
