# Lumino 第三方软件声明

本文件与 [LICENSE](LICENSE)、[授权文本目录](docs/LICENSE_INDEX.md)、[组件及版本审计](docs/DEPENDENCY_AUDIT.md)、[构建记录](docs/BUILD_EVIDENCE.md) 一起阅读。版权属于各自权利人。引用产品名用于说明兼容性，不表示任何厂商支持或背书。

## 源码中随附

- [Anime4K](https://github.com/bloc97/Anime4K) 的五个 `Anime4K_*.glsl`（Clamp Highlights、Restore CNN M/S、Upscale CNN x2 M/S）保留文件内的 MIT 许可及 Copyright (c) 2019-2021 bloc97。见 [MIT 原文](LICENSES/Anime4K.txt)。
- `Lumino_RealVideo_CAS.glsl` 是为 Lumino 调整的锐化实现，基于 [AMD FidelityFX CAS](https://github.com/GPUOpen-Effects/FidelityFX-CAS)。保留 MIT 许可、Copyright (c) 2017-2019 Advanced Micro Devices, Inc. 及 Copyright (c) 2020 Advanced Micro Devices, Inc.，见[项目许可](LICENSES/AMD-CAS.txt)与[头文件声明](LICENSES/AMD-CAS-header.txt)。该着色器按 MIT 提供。
- `Scripts/patches/mpv-moltenvk-context.patch` 为 [mpv 0.42.0](https://github.com/mpv-player/mpv/tree/v0.42.0) 新增 `video/out/vulkan/context_moltenvk.m`（保留 LGPL-2.1-or-later 条款），并在 `moltenvk_control` 中集成 `VOCTRL_SET_UNFS_WINDOW_SIZE` 实时窗口缩放处理，同时在无 Cocoa 桥接构建下为 CoreAudio / AVFoundation 补全 `osdep/utils-mac.c`。保留 [mpv Copyright](LICENSES/mpv-Copyright.txt)、[vo.h](LICENSES/mpv-vo.txt) 和 [vo_gpu_next.c](LICENSES/mpv-gpu-next.txt) 条款。
- `Scripts/patches/libplacebo-glslang-dirs.patch` 为 [libplacebo 7.387.0](https://github.com/haasn/libplacebo/tree/v7.387.0) 修正 `src/glsl/meson.build` 在静态隔离前缀下查找 `libglslang.a` 与 `libglslang-default-resource-limits.a` 的目录参数（保留 LGPL-2.1-or-later 条款）。
- 许可证目录保存全部参与编译与链接项目的许可或授权声明文本，各文本自身的复制条件继续适用。

## 从官方源码全量自编译引入（libmpv.2.dylib）

自 `1.7.0` 起，Lumino 不再使用任何第三方预编译播放库，而是由 `Scripts/build_libmpv_from_source.py` 依据 [源码清单](Scripts/source-deps.json) 对 26 份官方上游源码包 + `libdovi` 锁定离线 Rust crate 归档逐一校验 SHA-256 后离线编译并静态链接为单个 `arm64` macOS 14+ 动态库 `libmpv.2.dylib`。本构建已剔除 Lumino 未使用的 `uavs3d`、`LuaJIT`、`libbluray`、`OpenSSL`、`shaderc` 与 `abseil`。涉及以下项目及其贡献者：

- **播放与解码核心**：[mpv](https://mpv.io/) 0.42.0（`-Dgpl=false`，LGPL-2.1-or-later）、[FFmpeg](https://ffmpeg.org/) n9.1（`--enable-version3 --disable-gpl --disable-nonfree`，七库均声明 LGPL-3.0-or-later）、[dav1d](https://code.videolan.org/videolan/dav1d) 1.5.3（BSD-2-Clause）、[uchardet](https://www.freedesktop.org/wiki/Software/uchardet/) 0.0.8（选 LGPL-2.1-or-later）。
- **GPU / HDR / 杜比视界渲染**：[libplacebo](https://code.videolan.org/videolan/libplacebo) 7.387.0（LGPL-2.1-or-later，内含 `fast_float` 头文件及构建期代码生成工具 `jinja`/`markupsafe`）、[MoltenVK](https://github.com/KhronosGroup/MoltenVK) 1.4.2（Apache-2.0，含 `SPIRV-Cross`、`SPIRV-Tools`、`SPIRV-Headers`、`Vulkan-Headers`、`cereal`）、[glslang](https://github.com/KhronosGroup/glslang) 16.2.0（BSD-3-Clause / MIT / Apache-2.0）、[Little CMS](https://www.littlecms.com/) 2.17（MIT）、[libdovi](https://github.com/quietvoid/dovi_tool) 3.3.2（MIT，含 `Cargo.lock` 锁定的 12 个 MIT/Apache-2.0 运行时 crate 及官方稳定版 Rust 标准库）。
- **字幕排版与字体**：[libass](https://github.com/libass/libass) 0.17.5（ISC）、[FreeType](https://freetype.org) 2.14.3（选 FTL）、[FriBidi](https://github.com/fribidi/fribidi) 1.0.16（LGPL-2.1-or-later）、[HarfBuzz](https://harfbuzz.github.io/) 14.2.0（Old MIT）、[libunibreak](https://github.com/adah1972/libunibreak) 6.1（Zlib）。Portions of this software are copyright © 1996–2002, 2006 The FreeType Project (https://freetype.org). All rights reserved. See the [FreeType Project License](LICENSES/FreeType-FTL.txt).
- **TLS 与密码学**：[GnuTLS](https://www.gnutls.org/) 3.8.11（LGPL-2.1-or-later，内含 `crau`、`inih`）、[Nettle / Hogweed](https://www.lysator.liu.se/~nisse/nettle/) 3.10（选 LGPL-3.0-or-later）、[GNU MP (GMP)](https://gmplib.org/) 6.3.0（选 LGPL-3.0-or-later）。

完整组件许可、逐项构建配置与对应源码归档说明见[依赖审计](docs/DEPENDENCY_AUDIT.md)、[构建证据](docs/BUILD_EVIDENCE.md)与[原文索引](docs/LICENSE_INDEX.md)。

## 文件级授权与再链接

安装包和对应源码均保留 [文件级许可与版权原文](LICENSES/notices/)，按上游项目名归档，来源与校验值见 [索引](docs/LICENSE_INDEX.md)。其中包括 FFmpeg 内的 WebRTC iLBC、Speex、HDCD、Ogg、图像滤镜及 Independent JPEG Group，GnuTLS 中 Andy Polyakov 的 ARM 实现及 CRYPTOGAMS 条款，以及 mpv 的 ISC 接口、dav1d、libass、HarfBuzz、glslang 等文件的独立署名。补充文本覆盖部分可选文件，实际链接对象以同版链接映射为准。

This software is based in part on the work of the Independent JPEG Group.

本软件使用 FFmpeg（LGPL-3.0-or-later）。各库保留其原许可。用户可按相应许可修改库、重新链接和调试修改后的程序。使用同版本完整对应源码，在 README 的离线构建步骤中解包、应用或调整补丁并重建播放库后，可用本地签名生成自己的应用。源码补丁基于 [MPVKit 的 MoltenVK 适配](https://github.com/mpvkit/MPVKit/blob/a828daa337ab42d15799443391cd9151bb9e9d47/Sources/BuildScripts/patch/libmpv/0001-player-add-moltenvk-context.patch)，新增文件中的 LGPL-2.1-or-later 声明和修改日期继续保留。Lumino 对自有部分采用 GPL-3.0-or-later，不改变第三方文件的原有授权。

## 可选工具与系统

[yt-dlp](https://github.com/yt-dlp/yt-dlp) 由用户独立安装，Lumino 仅在网页解析时以子进程调用，不随源码或应用安装包分发，见[上游许可说明](LICENSES/yt-dlp-external.txt)。

macOS、Apple Command Line Tools 和系统框架（AppKit、Metal、VideoToolbox、CoreAudio、AVFoundation、Security 等）由 Apple 另行授权，构建阶段使用本机 SDK，不在源码或安装包中再分发。应用图标由 `Scripts/generate_icon.swift` 生成。媒体内容、商标、服务器访问权限及编解码专利不因本项目许可而自动授予。
