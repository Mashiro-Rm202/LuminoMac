#!/usr/bin/env bash
set -euo pipefail

PROJECT_DIR="$(cd "$(dirname "$0")/.." && pwd -P)"
STAGE_ONLY=false
STRICT_MACOS14=true

while [[ $# -gt 0 ]]; do
    case "$1" in
        --stage-only)
            STAGE_ONLY=true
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
            echo "Usage: $0 [--stage-only] [--strict-macos14] [dist_dir]" >&2
            exit 1
            ;;
        *)
            break
            ;;
    esac
done

DIST_DIR="${1:-$PROJECT_DIR/..}"
CODESIGN_ID="${CODESIGN_IDENTITY:--}"
NOTARY_PROF="${NOTARY_PROFILE:-}"

export TMPDIR="${TMPDIR:-$PROJECT_DIR/.build/dmg-tmp}"
mkdir -p "$TMPDIR"
mkdir -p "$DIST_DIR"
STAGE_DIR="$(mktemp -d "$TMPDIR/lumino-dmg-stage.XXXXXX")"
IMAGE_DIR="$(mktemp -d "$DIST_DIR/.lumino-image.XXXXXX")"
RELEASE_ROOT=""
cleanup() {
    rm -rf "$IMAGE_DIR"
    if [[ "$STAGE_ONLY" != true ]]; then rm -rf "$STAGE_DIR"; fi
    if [[ -n "$RELEASE_ROOT" ]]; then rm -rf "$RELEASE_ROOT"; fi
}
trap cleanup EXIT

# mpv embeds its configure prefix. Keep private home directories out of
# published binaries, even when the checkout itself is under ~/Desktop.
if [[ "$STAGE_ONLY" != true ]]; then
    if [[ -n "${LUMINO_MPV_DIR:-}" ]]; then
        echo "Use bundle_app.sh for custom libraries. Releases require matching build evidence." >&2
        exit 1
    fi
    if [[ "$PROJECT_DIR" == /Users/* || "$PROJECT_DIR" == "$HOME"/* ]]; then
        RELEASE_ROOT="$(mktemp -d /private/tmp/lumino-release.XXXXXX)"
        python3 "$PROJECT_DIR/Scripts/source_release.py" "$RELEASE_ROOT/LuminoMac"
        src="$PROJECT_DIR/.build/source-build/tarballs"
        dst="$RELEASE_ROOT/LuminoMac/.build/source-build/tarballs"
        mkdir -p "$dst"
        for archive in "$src"/*.tar.gz "$src"/*.tar.bz2 "$src"/*.tar.xz; do
            if [[ -f "$archive" && ! -L "$archive" ]]; then cp "$archive" "$dst/"; fi
        done
        PROJECT_DIR="$RELEASE_ROOT/LuminoMac"
    fi
fi

chmod 755 "$STAGE_DIR"
STAGE_APP="${STAGE_DIR}/Lumino.app"

echo "==> 1. Building unified STANDALONE Lumino.app into clean staging area..."
BUNDLE_FLAGS=(--standalone)
if [[ "$STRICT_MACOS14" == true ]]; then
    BUNDLE_FLAGS+=(--strict-macos14)
fi
CODESIGN_IDENTITY="$CODESIGN_ID" "$PROJECT_DIR/Scripts/bundle_app.sh" "${BUNDLE_FLAGS[@]}" "$STAGE_APP"

echo "==> 2. Preparing DMG contents (Lumino.app + Applications shortcut + Install Guide)..."
ln -s /Applications "${STAGE_DIR}/Applications"

VERSION="$(/usr/libexec/PlistBuddy -c 'Print :CFBundleShortVersionString' "$STAGE_APP/Contents/Info.plist")"
DMG_NAME="Lumino-${VERSION}-arm64.dmg"
DMG_OUTPUT="${DIST_DIR}/${DMG_NAME}"
MIN_OS="$(/usr/libexec/PlistBuddy -c 'Print :LSMinimumSystemVersion' "$STAGE_APP/Contents/Info.plist")"
OS_REQ_LINE="- macOS $MIN_OS 及以上版本"

cat > "${STAGE_DIR}/安装说明.txt" << EOF
Lumino for macOS ${VERSION} (Apple Silicon 原生独立版)
======================================================

系统要求：
- Apple Silicon (M1 / M2 / M3 / M4) Mac
${OS_REQ_LINE}
- 已内置从官方上游源码全量自编译的播放解码引擎与 Anime4K / CAS 着色器，无需安装 Homebrew 或其他依赖。

安装方式：
1. 将「Lumino.app」拖入右侧「Applications（应用程序）」文件夹即可。

首次打开
请核对发布来源及 SHA-256。本地临时签名版本未经 Apple 公证。
如果系统提示开发者无法验证，仅在已确认来源可信时，从「系统设置 → 隐私与安全性」选择「仍要打开」。
如文件损坏或系统检测到恶意软件，请停止安装。

许可与完整对应源码（GPL-3.0-or-later）：
- Lumino 原创代码、补丁、脚本与文档按 GNU GPL 第 3 版或以后版本提供，无任何担保。
- 内置 libmpv.2.dylib 由 26 份经 SHA-256 校验的官方上游源码包 + libdovi Rust 依赖包完全从源码编译链接，不含第三方预编译二进制。
- 使用 mpv 与 FFmpeg（LGPL-3.0-or-later 构建），保留各库许可，可用对应源码修改并重新链接。
- This software is based in part on the work of the Independent JPEG Group.
- 着色器包含 Anime4K 和基于 AMD FidelityFX CAS 的实现，保留各自 MIT 授权。
- 在 Finder 中对 Lumino.app 选择“显示包内容”，可查阅 Contents/Resources/Legal 下的完整许可文本、依赖审计与构建证据。
- 对应源码文件为 Lumino-${VERSION}-Corresponding-Source.tar.gz。正式发布后可在同一页面免费下载：
  https://github.com/Mashiro-Rm202/LuminoMac/releases/tag/v${VERSION}
EOF

if [[ "$STAGE_ONLY" == true ]]; then
    echo "==> Staging directory ready at: ${STAGE_DIR}"
    exit 0
fi

# Build and verify both halves before making either one available.
SOURCE_NAME="Lumino-${VERSION}-Corresponding-Source.tar.gz"
python3 -B "$PROJECT_DIR/Scripts/build_libmpv_from_source.py" --archive-only --archive-source "$IMAGE_DIR/$SOURCE_NAME"
python3 -B "$PROJECT_DIR/Scripts/verify_distribution.py" "$STAGE_APP" "$IMAGE_DIR/$SOURCE_NAME"

echo "==> 3. Creating compressed macOS DMG image: ${DMG_OUTPUT}"
FINAL_DMG="$DMG_OUTPUT"
DMG_OUTPUT="$IMAGE_DIR/$DMG_NAME"
hdiutil create \
    -volname "Lumino" \
    -srcfolder "$STAGE_DIR" \
    -ov \
    -format UDZO \
    -imagekey zlib-level=9 \
    "$DMG_OUTPUT"

# Optional Developer ID signing & Apple notarization when credentials are provided (D-02)
if [[ "$CODESIGN_ID" != "-" ]]; then
    echo "==> 4. Signing DMG with Developer ID (${CODESIGN_ID})..."
    codesign --force --sign "$CODESIGN_ID" --timestamp "$DMG_OUTPUT"
    if [[ -n "$NOTARY_PROF" ]]; then
        echo "==> 5. Submitting DMG for Apple Notarization (profile: ${NOTARY_PROF})..."
        xcrun notarytool submit "$DMG_OUTPUT" --keychain-profile "$NOTARY_PROF" --wait
        xcrun stapler staple "$DMG_OUTPUT"
    fi
fi

hdiutil verify "$DMG_OUTPUT"
(cd "$IMAGE_DIR" && shasum -a 256 "$DMG_NAME" > "$DMG_NAME.sha256")
mv -f "$IMAGE_DIR/$SOURCE_NAME" "$IMAGE_DIR/$SOURCE_NAME.sha256" "$IMAGE_DIR/$DMG_NAME.sha256" "$DIST_DIR/"
mv -f "$DMG_OUTPUT" "$FINAL_DMG"
DMG_OUTPUT="$FINAL_DMG"
echo "==> Done! Standalone DMG ready:"
ls -lh "$DMG_OUTPUT"
