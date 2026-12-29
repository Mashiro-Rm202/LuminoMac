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
trap 'rm -rf "$IMAGE_DIR"; if [[ "$STAGE_ONLY" != true ]]; then rm -rf "$STAGE_DIR"; fi' EXIT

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

首次打开提示（自签名版本）：
本版本使用本地临时自签名（未购买 Apple Developer ID 与公证）。
若 macOS 提示“无法验证开发者”或“已损坏，无法打开”，请确认您从官方 GitHub Release 下载并核对 SHA-256 后，按以下任一方式放行：
- 方式一（推荐）：打开「终端」，执行：
    xattr -cr /Applications/Lumino.app
  然后再双击打开。
- 方式二：双击后若被拦截，前往「系统设置 → 隐私与安全性」底部点击「仍要打开」。

许可与完整对应源码（GPL-3.0-or-later）：
- Lumino 原创代码、补丁、脚本与文档按 GNU GPL 第 3 版或以后版本提供，无任何担保。
- 内置 libmpv.2.dylib 由 26 份经 SHA-256 校验的官方上游源码包 + libdovi Rust 依赖包完全从源码编译链接，不含第三方预编译二进制。
- 着色器包含 Anime4K 和基于 AMD FidelityFX CAS 的实现，保留各自 MIT 授权。
- 在 Finder 中对 Lumino.app 选择“显示包内容”，可查阅 Contents/Resources/Legal 下的完整许可文本、依赖审计与构建证据。
- 本版本完整对应源码（Corresponding Source）及离线重建脚本与安装包同页免费提供：
  https://github.com/Mashiro-Rm202/LuminoMac/releases/tag/v${VERSION}
EOF

if [[ "$STAGE_ONLY" == true ]]; then
    echo "==> Staging directory ready at: ${STAGE_DIR}"
    exit 0
fi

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
mv -f "$DMG_OUTPUT" "$FINAL_DMG"
DMG_OUTPUT="$FINAL_DMG"
echo "==> Done! Standalone DMG ready:"
ls -lh "$DMG_OUTPUT"
