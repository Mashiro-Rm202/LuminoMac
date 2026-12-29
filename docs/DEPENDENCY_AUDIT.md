# 全量源码自编译依赖许可审计（v1.7.1）

2026-12-29 · Apple Silicon / macOS 14.0+ · [源码清单](../Scripts/source-deps.json) · [构建证据](BUILD_EVIDENCE.md) · [授权原文索引](LICENSE_INDEX.md) · [发布检查](RELEASING.md)

**结论：本版本（v1.7.1 / Build 21）内置播放引擎 `libmpv.2.dylib` 已 100% 由经 SHA-256 固定的官方上游源码包离线自编译生成，不再包含任何 MPVKit 预编译 XCFramework，且随 GitHub Release 同页免费提供完整对应源码归档（`Lumino-1.7.1-Corresponding-Source.tar.gz`），满足 GPL-3.0-or-later 组合二进制分发条件。**

相比此前依赖 MPVKit 1.1.1 的方案，本次从源码构建永久移除了 6 个 Lumino 不需要或存在溯源缺口的组件：`uavs3d`、`LuaJIT`、`libbluray`/`libudfread`、`OpenSSL`（改由单一 `GnuTLS` 承担全部 TLS）、`shaderc` 与 `abseil`（`libplacebo` 直接链接原生 `glslang 16.2.0`），并将窗口实时缩放逻辑从二进制 `ld -r -alias` 改写为公开透明的源码补丁（`Scripts/patches/mpv-moltenvk-context.patch`）。

## 许可组合路径说明

Lumino 整体按 **GPL-3.0-or-later** 分发，组合内置静态链接的第三方库时各许可路径均与 GPLv3 完全兼容：

- **L（LGPL-2.1+ / LGPL-3.0+）**：与 GPLv3 组合兼容；保留原许可、修改说明与构建配置，并在同发布页提供完整对应源码、补丁与重建脚本。
- **P（MIT / BSD-2-Clause / BSD-3-Clause / ISC / Zlib / FTL）**：宽松许可，与 GPLv3 兼容；保留版权声明、许可原文及特定归属条款（如 FreeType FTL）。
- **A（Apache-2.0）**：与 GPLv3 单向兼容（依 [Apache 官方说明](https://www.apache.org/licenses/GPL-compatibility.html)）；保留 Apache-2.0 全文、归属与修改说明。

## 26 项固定上游源码与 Rust 依赖闭包

序号 | 组件 | 版本 / 提交 | 选用许可路径 | 链接角色与审计结论
---|---|---|---|---
1 | `gmp` | `6.3.0` | [L · LGPL-3.0+](../LICENSES/GMP.txt)（双授权见 [GMP-grant](../LICENSES/GMP-grant.txt)） | 静态 `libgmp.a`（203 成员）；供 Nettle/Hogweed 与 FFmpeg 使用。
2 | `nettle` | `3.10` | [L · LGPL-3.0+](../LICENSES/Nettle.txt)（[选择声明](../LICENSES/Nettle-choice.txt)） | 静态 `libnettle.a`（135）+ `libhogweed.a`（104）；禁用 OpenSSL 与汇编。
3 | `gnutls` | `3.8.11` | [L · LGPL-2.1+](../LICENSES/GnuTLS.txt)（含 [crau](../LICENSES/crau.txt)、[inih](../LICENSES/inih.txt)） | 静态 `libgnutls.a`（298）；内置 libtasn1/unistring，信任根指向 `/etc/ssl/cert.pem`。
4 | `libunibreak` | `6.1` | [P · Zlib](../LICENSES/libunibreak.txt)（含 [Unicode](../LICENSES/Unicode.txt)） | 静态 `libunibreak.a`（5）；供 libass 断行使用。
5 | `freetype` | `2.14.3` | [P · FTL](../LICENSES/FreeType-FTL.txt)（含 [BDF/PCF/hash/zlib](../LICENSES/FreeType.txt)） | 静态 `libfreetype.a`（27）；启用系统 zlib，禁用 HarfBuzz/PNG/Brotli。
6 | `fribidi` | `1.0.16` | [L · LGPL-2.1+](../LICENSES/FriBidi.txt) | 静态 `libfribidi.a`（9）；双向字幕排版。
7 | `harfbuzz` | `14.2.0` | [P · Old MIT](../LICENSES/HarfBuzz.txt)（含 [ms-use](../LICENSES/HarfBuzz-ms-use.txt)） | 静态 `libharfbuzz.a`（52）；启用 CoreText，仅链接主库。
8 | `libass` | `0.17.5` | [P · ISC](../LICENSES/libass.txt) | 静态 `libass.a`（25）；启用 CoreText 与 libunibreak，禁用 fontconfig/asm。
9 | `uchardet` | `0.0.8` | [L · LGPL-2.1+](../LICENSES/uchardet-choice.txt)（含 [MPL](../LICENSES/uchardet-MPL.txt)） | 静态 `libuchardet.a`（50）；字幕编码检测，`BUILD_BINARY=OFF`。
10 | `lcms2` | `2.17` | [P · MIT](../LICENSES/LittleCMS.txt) | 静态 `liblcms2.a`（21）；色彩管理，供 libplacebo 与 FFmpeg 使用。
11 | `dav1d` | `1.5.3` | [P · BSD-2-Clause](../LICENSES/dav1d.txt) | 静态 `libdav1d.a`（58）；AV1 8/10-bit 软解（含 ARM64 NEON 优化）。
12 | `libdovi` | `3.3.2` | [P · MIT](../LICENSES/libdovi.txt) + 12 个 MIT/Apache-2.0 crate | 静态 `libdovi.a`（32）；使用官方稳定版 `rustc 1.101.0` + `cargo-c` + `--offline --locked --no-default-features --features=capi` 构建，全部依赖见 `libdovi-3.3.2-vendor.tar.gz`。
13 | `Vulkan-Headers` | `e3b1eec` | [A · Apache-2.0](../LICENSES/MoltenVK-Vulkan-Headers.txt) | MoltenVK 1.4.2 固定修订头文件。
14 | `SPIRV-Headers` | `29981f6` | [P · MIT](../LICENSES/SPIRV-Headers.txt) | MoltenVK / SPIRV-Tools 固定修订头文件。
15 | `SPIRV-Tools` | `0d6fd73` | [A · Apache-2.0](../LICENSES/SPIRV-Tools.txt) | 静态 `libSPIRV-Tools.a`（18）；供 MoltenVK 使用，不产出动态库。
16 | `SPIRV-Cross` | `6c09849` | [A · Apache-2.0](../LICENSES/SPIRV-Cross.txt) | 静态 `libSPIRVCross.a`（7）；SPIR-V 到 MSL 转换，供 MoltenVK 使用。
17 | `cereal` | `a56bad8` | [P · BSD-3-Clause](../LICENSES/cereal.txt) | 纯头文件序列化库，供 MoltenVK 管线缓存使用。
18 | `MoltenVK` | `1.4.2` | [A · Apache-2.0](../LICENSES/MoltenVK.txt) | 静态 `libMoltenVK.a`（51）；52 个编译单元直接编译，`MVK_USE_METAL_PRIVATE_API=0`。
19 | `glslang` | `16.2.0` | [P+A · 复合许可](../LICENSES/glslang.txt) | 静态 `libglslang.a`（35）+ `libglslang-default-resource-limits.a`（1）；实时编译 Anime4K / CAS / `gpu-next` 着色器，`ENABLE_OPT=OFF`。
20 | `fast_float` | `97b54ca` | [P · MIT](../LICENSES/fast_float.txt) | libplacebo 固定 3rdparty 头文件库。
21 | `jinja` | `1520688` | [P · BSD-3-Clause](../LICENSES/jinja.txt) | 仅构建期用于生成 libplacebo Vulkan 调度代码，不进入二进制。
22 | `markupsafe` | `297fc8e` | [P · BSD-3-Clause](../LICENSES/markupsafe.txt) | 仅构建期随 `jinja` 使用，不进入二进制。
23 | `libplacebo-Vulkan-Headers` | `74d8a6c` | [A · Apache-2.0](../LICENSES/Vulkan-Headers.txt) | libplacebo 固定 3rdparty `vk.xml` 注册表与头文件。
24 | `libplacebo` | `7.387.0` | [L · LGPL-2.1+](../LICENSES/libplacebo.txt) | 静态 `libplacebo.a`（46）；启用 Vulkan、glslang、lcms2、dovi/libdovi；含 1 处 Meson 静态库查找补丁。
25 | `ffmpeg` | `n9.1` | [L · LGPL-3.0+](../LICENSES/FFmpeg.txt) | 静态七库 `libavcodec`/`libavdevice`/`libavfilter`/`libavformat`/`libavutil`/`libswresample`/`libswscale`；实测 `CONFIG_GPL=0`、`CONFIG_NONFREE=0`、`CONFIG_VERSION3=1`、`CONFIG_OPENSSL=0`、`CONFIG_GNUTLS=1`。
26 | `mpv` | `0.42.0` | [L · LGPL-2.1+](../LICENSES/mpv-Copyright.txt) | 静态 `libmpv.a`（220）；实测 `HAVE_GPL=0`、`HAVE_LUA=0`、`HAVE_LIBBLURAY=0`、`HAVE_MOLTENVK=1`、`HAVE_VIDEOTOOLBOX_PL=1`；含源码级 MoltenVK 上下文与缩放补丁。

## `libdovi` Rust 编译闭包验证

在 `dolby_vision/` 目录下使用 `--offline --locked --no-default-features --features=capi` 运行 `cargo tree`，实际进入 `libdovi.a` 的全部非 dev 运行时 crate 共 12 个，均已收录 MIT 许可原文于 `LICENSES/rust/`：

`anyhow 1.0.98`、`bitvec 1.0.1`、`bitvec_helpers 3.1.6`、`bitstream-io 2.6.0`、`crc 3.3.0`、`crc-catalog 2.4.0`、`funty 2.0.0`、`libc 0.2.172`、`radium 0.7.0`、`tap 1.0.1`、`tinyvec 1.9.0`、`wyz 0.5.1`。

工具链标准库采用稳定版 `rustc 1.101.0`（保留 [Rust-MIT](../LICENSES/Rust-MIT.txt)、[Rust-Apache](../LICENSES/Rust-Apache.txt) 及标准库回溯依赖 `addr2line 0.27.1`、`gimli 0.34.0`、`hashbrown 0.17.1`、`memchr 2.8.3`、`miniz_oxide 0.9.1`、`object 0.39.1`、`rustc-demangle 0.1.28` 许可文本）。所有 vendored crate 源码完整随附于对应源码包的 `upstream-sources/libdovi-3.3.2-vendor.tar.gz`。

## 本项目源码补丁清单

1. [`Scripts/patches/mpv-moltenvk-context.patch`](../Scripts/patches/mpv-moltenvk-context.patch)：向 `mpv 0.42.0` 添加 `video/out/vulkan/context_moltenvk.m`（LGPL-2.1-or-later，支持通过 `WinID` 绑定 AppKit `CAMetalLayer` 并响应 `VOCTRL_SET_UNFS_WINDOW_SIZE` 动态调整交换链尺寸），并在 `-Dcocoa=disabled` 时为 CoreAudio/AVFoundation 启用 `osdep/utils-mac.c`。
2. [`Scripts/patches/libplacebo-glslang-dirs.patch`](../Scripts/patches/libplacebo-glslang-dirs.patch)：修正 `libplacebo 7.387.0` 的 `src/glsl/meson.build`，使 `-Dprefer_static=true -Dvulkan-sdk=<prefix>` 能正确定位隔离前缀下的 `libglslang.a` 与 `libglslang-default-resource-limits.a`。

## 系统动态库边界

对最终 `libmpv.2.dylib` 与 `Lumino` 主程序执行 `otool -L` 确认：二者均为纯 `arm64`、`minos 14.0`，仅动态链接 Apple 系统框架（`/System/Library/Frameworks/*.framework`）与 macOS 系统库（`/usr/lib/libSystem.B.dylib`、`libc++.1.dylib`、`libobjc.A.dylib`、`libbz2.1.0.dylib`、`libiconv.2.dylib`、`libxml2.2.dylib`、`libz.1.dylib`、`libresolv.9.dylib`），**零 `/opt/homebrew`、零 `/usr/local`、零 `libhvf.dylib`（macOS 15.4+）、零 `libswiftCompatibility`**。
