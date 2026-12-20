# Lumino 第三方软件声明

本文件与 [LICENSE](LICENSE)、[授权文本目录](docs/LICENSE_INDEX.md)、[组件及版本表](docs/DEPENDENCY_AUDIT.md)、[构建记录](docs/BUILD_EVIDENCE.md) 一起阅读。版权属于各自权利人。引用产品名用于说明兼容性，不表示任何厂商支持或背书。

## 源码中随附

- [Anime4K](https://github.com/bloc97/Anime4K) 的五个 `Anime4K_*.glsl`（Clamp Highlights、Restore CNN M/S、Upscale CNN x2 M/S）保留文件内的 MIT 许可及 Copyright (c) 2019-2021 bloc97。见 [MIT 原文](LICENSES/Anime4K.txt)。未将文件名当作上游提交证明。
- `Lumino_RealVideo_CAS.glsl` 是为 Lumino 调整的锐化实现，基于 [AMD FidelityFX CAS](https://github.com/GPUOpen-Effects/FidelityFX-CAS)。保留 MIT 许可、Copyright (c) 2017-2019 Advanced Micro Devices, Inc. 及 Copyright (c) 2020 Advanced Micro Devices, Inc.，见[项目许可](LICENSES/AMD-CAS.txt)与[头文件声明](LICENSES/AMD-CAS-header.txt)。该着色器按 MIT 提供。
- `Scripts/moltenvk_resize.c` 适配 [mpv 0.42.0](https://github.com/mpv-player/mpv/tree/v0.42.0/video/out) 的内部接口，参考 gpu/context.h、vo.h、vo_gpu_next.c。原接口材料保留 [mpv Copyright](LICENSES/mpv-Copyright.txt)、[vo.h](LICENSES/mpv-vo.txt) 和 [vo_gpu_next.c](LICENSES/mpv-gpu-next.txt) 的条款。Lumino 新增的窗口事件转发和链接逻辑按 GPL-3.0-or-later 提供。2026-12-21 的改动与重链方法见组件表。
- 许可证目录仅保存各项目的许可、授权段或相关说明。各文本自身的复制条件继续适用。

## 本地默认构建引入

[MPVKit 1.1.1](https://github.com/mpvkit/MPVKit/releases/tag/1.1.1) 及其配套项目提供预构建输入。Lumino 将 arm64 目标及本地适配对象重链进一个动态库。涉及以下项目及其贡献者。

- mpv、[FFmpeg](https://ffmpeg.org/)（本次七库均声明 LGPL v3 or later）、libplacebo、MoltenVK、shaderc、Little CMS、libdovi、dav1d、uavs3d、libbluray、uchardet 和 LuaJIT/Lua。
- libass、FreeType、FriBidi、HarfBuzz、libunibreak。Portions of this software are copyright © 1996–2002, 2006 The FreeType Project (https://freetype.org). All rights reserved. See the [FreeType Project License](LICENSES/FreeType-FTL.txt).
- OpenSSL（libcrypto 与 libssl 输入）、GnuTLS、GMP、Nettle/Hogweed。This product includes software developed by the OpenSSL Project for use in the OpenSSL Toolkit (https://www.openssl.org/).
- 相关 Khronos、Rust、字体与 Unicode 组件的授权及归属见[原文索引](docs/LICENSE_INDEX.md)。索引包含候选依赖，并列出未确认版本的参考文本。分发前按[发布检查](docs/RELEASING.md)补齐精确源码、归属和修改说明。

## 可选工具与系统

[yt-dlp](https://github.com/yt-dlp/yt-dlp) 由用户独立安装，Lumino 以子进程调用，不随源码或默认应用分发。[上游源代码许可](LICENSES/yt-dlp-external.txt) 不覆盖所有可执行包中的第三方组件。未来若内置，须重新检查具体包及其运行时。

macOS、Apple 开发工具和系统框架由 Apple 另行授权。构建阶段使用本地 SDK，不在源码中再分发。应用图标由项目脚本生成。媒体、商标、服务器内容、第三方服务访问权限及编解码专利不因本项目许可而自动授予。
