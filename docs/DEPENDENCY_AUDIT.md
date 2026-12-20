# MPVKit 1.1.1 依赖许可审计

2026-12-21 · Apple Silicon / macOS · [构建证据](BUILD_EVIDENCE.md) · [授权原文索引](LICENSE_INDEX.md) · [发布条件](RELEASING.md)

**源码可单独提供，现有 App / DMG 暂缓公开。** 源码仅带下载清单和脚本、适配代码、着色器、授权材料。以下判断限于 GPLv3 组合分发路径，不能替第三方授予未来版本的许可。未发现已证实的必然冲突。未能确认二进制对应源码、例外条款或完整归属的部分仍须解决。

## 读表方法

目标名严格按 [清单](../Scripts/mpvkit-1.1.1.json) 排列。版本链接指向对应发布标签的构建配方。授权链接指向本地授权文件，[索引](LICENSE_INDEX.md) 可追溯到许可原文。标有“实”的内容来自本机解包、字符串或重链。其余参数是配方声明，不能据此确认上游 CI 执行过每一项。保留成员计数见构建证据。

- **L** 表示 LGPL 路径可与 GPLv3 组合。保留原许可、告知与修改说明，提供对应源码，包括静态并入的部分。按相关版本满足修改、调试和重新链接条件，或依适用的 GPL 转换条款处理并记录选择。
- **P** 表示宽松许可路径兼容。保留作者、版权、许可、免责声明及各行特有条件。BSD-3-Clause 禁止暗示背书。Zlib 标识修改，勿冒称原作。
- **A** 表示 Apache-2.0 可用于 GPLv3 组合。附全文和适用的 NOTICE、保留归属，标明修改，遵守专利条款。[Apache 说明](https://www.apache.org/licenses/GPL-compatibility.html)。
- **待核** 表示额外的证据缺口，其他项也须执行通用分发检查。`+` 表示或以后版本。

## 29 个目标

目标 | 版本与配方 | 许可及判断 | 依据、依赖与补充义务
---|---|---|---
1. `Libmpv` | [0.42.0](https://github.com/mpvkit/MPVKit/blob/1.1.1/Sources/BuildScripts/XCFrameworkBuild/main.swift) | [L 待核 / 默认 GPL-2.0+](../LICENSES/mpv-Copyright.txt) | 实 `-Dgpl=false`、Vulkan/MoltenVK、LuaJIT、libbluray、uchardet、VideoToolbox。排除所有 GPL 专属文件才可称 LGPL-2.1+。需纳入 MPVKit 补丁与本地改动。
2. `Libavcodec` | [n9.1](https://github.com/mpvkit/MPVKit/blob/1.1.1/Sources/BuildScripts/XCFrameworkBuild/main.swift) | [L · LGPL-3.0+](../LICENSES/FFmpeg.txt) | 实 version3，无 gpl/nonfree。编解码，启用 dav1d、uavs3d、VideoToolbox。核对外部解码器及专利。
3. `Libavdevice` | [n9.1](https://github.com/mpvkit/MPVKit/blob/1.1.1/Sources/BuildScripts/XCFrameworkBuild/main.swift) | [L · LGPL-3.0+](../LICENSES/FFmpeg.txt) | 实 version3，无 gpl/nonfree。设备层。实保留 2 个成员，不能按无工具程序推定剔除。
4. `Libavfilter` | [n9.1](https://github.com/mpvkit/MPVKit/blob/1.1.1/Sources/BuildScripts/XCFrameworkBuild/main.swift) | [L · LGPL-3.0+](../LICENSES/FFmpeg.txt) | 实 version3，无 gpl/nonfree。滤镜含 ass、subtitles、libplacebo、Vulkan。另核着色器代码。
5. `Libavformat` | [n9.1](https://github.com/mpvkit/MPVKit/blob/1.1.1/Sources/BuildScripts/XCFrameworkBuild/main.swift) | [L · LGPL-3.0+](../LICENSES/FFmpeg.txt) | 实 version3，无 gpl/nonfree。封装与网络。启用 GnuTLS，禁用 libcurl。跟踪 TLS 依赖。
6. `Libavutil` | [n9.1](https://github.com/mpvkit/MPVKit/blob/1.1.1/Sources/BuildScripts/XCFrameworkBuild/main.swift) | [L · LGPL-3.0+](../LICENSES/FFmpeg.txt) | 实 version3，无 gpl/nonfree。实 n9.1。公共工具层，启用 GMP，核对外部数学库。
7. `Libswresample` | [n9.1](https://github.com/mpvkit/MPVKit/blob/1.1.1/Sources/BuildScripts/XCFrameworkBuild/main.swift) | [L · LGPL-3.0+](../LICENSES/FFmpeg.txt) | 实 version3，无 gpl/nonfree。音频重采样。保留配置和原始通知。
8. `Libswscale` | [n9.1](https://github.com/mpvkit/MPVKit/blob/1.1.1/Sources/BuildScripts/XCFrameworkBuild/main.swift) | [L · LGPL-3.0+](../LICENSES/FFmpeg.txt) | 实 version3，无 gpl/nonfree。像素缩放及转换。核对汇编和色彩相关代码。
9. `Libssl` | [3.3.5](https://github.com/mpvkit/openssl-build/blob/3.3.5/Sources/BuildScripts/XCFrameworkBuild/main.swift) | [A · Apache-2.0](../LICENSES/OpenSSL.txt) | no-shared、no-engine、no-dso。实重链 0 成员，保守列出，变更链接参数后重新确认。
10. `Libcrypto` | [3.3.5](https://github.com/mpvkit/openssl-build/blob/3.3.5/Sources/BuildScripts/XCFrameworkBuild/main.swift) | [A · Apache-2.0](../LICENSES/OpenSSL.txt) | 同一 OpenSSL 构建。实保留 7 个成员，含 ARM、AES、SHA 相关对象。须带 OpenSSL 归属。
11. `Libass` | [0.17.5](https://github.com/mpvkit/libass-build/blob/0.17.5/Sources/BuildScripts/XCFrameworkBuild/main.swift) | [P · ISC](../LICENSES/libass.txt) | CoreText、libunibreak 开启，fontconfig、DirectWrite、asm 关闭。字体排版依赖分列。
12. `Libfreetype` | [2.14.3](https://github.com/mpvkit/libass-build/blob/0.17.5/Sources/BuildScripts/XCFrameworkBuild/main.swift) | [P · 选 FTL](../LICENSES/FreeType.txt) | VER-2-14-3，zlib 开，HarfBuzz、PNG、bzip2、Brotli 关。上游另可选 GPL-2.0+。保留 FTL 署名与 BDF/PCF/hash 等许可。
13. `Libfribidi` | [1.0.16](https://github.com/mpvkit/libass-build/blob/0.17.5/Sources/BuildScripts/XCFrameworkBuild/main.swift) | [L · LGPL-2.1+](../LICENSES/FriBidi.txt) | v1.0.16，禁用 deprecated、文档、bin、tests。核对 Unicode 表。
14. `Libharfbuzz` | [14.2.0](https://github.com/mpvkit/libass-build/blob/0.17.5/Sources/BuildScripts/XCFrameworkBuild/main.swift) | [P · Old MIT](../LICENSES/HarfBuzz.txt) | 禁用 glib、freetype、文档与测试。单列 ms-use 和数据文件。
15. `MoltenVK` | [1.4.2](https://github.com/mpvkit/moltenvk-build/blob/1.4.2/Sources/BuildScripts/XCFrameworkBuild/main.swift) | [A · Apache-2.0](../LICENSES/MoltenVK.txt) | Package/Release/MoltenVK/static。实聚合为 1 个成员，仍需查内部 SPIRV-Cross 等。
16. `Libshaderc_combined` | [2025.5](https://github.com/mpvkit/libshaderc-build/blob/2025.5.0/Sources/BuildScripts/XCFrameworkBuild/main.swift) | [A + P 待核](../LICENSES/shaderc.txt) | 标签 2025.5.0 → v2025.5。静态 SPIRV-Tools，禁用测试、示例、glslang 二进制，跳过版权检查。须拆查 combined 内容。
17. `lcms2` | [2.17](https://github.com/mpvkit/lcms2-build/blob/2.17.0/Sources/BuildScripts/XCFrameworkBuild/main.swift) | [P · MIT](../LICENSES/LittleCMS.txt) | 标签 2.17.0 → lcms2.17，复用通用构建参数。由 FFmpeg 和 libplacebo 使用，核对实际启用的插件。
18. `Libplacebo` | [7.387.0](https://github.com/mpvkit/libplacebo-build/blob/7.387.0/Sources/BuildScripts/XCFrameworkBuild/main.swift) | [L · LGPL-2.1+](../LICENSES/libplacebo.txt) | OpenGL、Vulkan、shaderc、lcms，按依赖开启 dovi 和 libdovi。禁用 xxhash、直接 glslang。另查子模块。
19. `Libdovi` | [3.3.2](https://github.com/mpvkit/libdovi-build/blob/3.3.2/Sources/BuildScripts/XCFrameworkBuild/main.swift) | [P 待核 · MIT](../LICENSES/libdovi.txt) | dolby_vision 库的 capi，非整个 dovi_tool。cargo cinstall 重建 std、panic_abort。补锁定的 Rust 依赖与运行时。
20. `Libunibreak` | [6.1](https://github.com/mpvkit/libass-build/blob/0.17.5/Sources/BuildScripts/XCFrameworkBuild/main.swift) | [P · Zlib](../LICENSES/libunibreak.txt) | libunibreak_6_1，enable-static、disable-shared。保留变更说明，另核 Unicode 数据。
21. `gmp` | [6.2.1](https://github.com/mpvkit/gnutls-build/blob/3.8.11/Sources/BuildScripts/XCFrameworkBuild/main.swift) | [L · 选 LGPL-3.0+](../LICENSES/GMP-grant.txt) | alisw/GMP v6.2.1，静态、PIC、禁用 assembly。另可选 GPL-2.0+。FFmpeg、Hogweed 依赖。
22. `nettle` | [3.10](https://github.com/mpvkit/gnutls-build/blob/3.8.11/Sources/BuildScripts/XCFrameworkBuild/main.swift) | [L · 选 LGPL-3.0+](../LICENSES/Nettle-choice.txt) | nettle_3.10_release_20240616，静态，禁用 assembler 与 OpenSSL。另可选 GPL-2.0+。核对逐文件例外。
23. `hogweed` | [3.10](https://github.com/mpvkit/gnutls-build/blob/3.8.11/Sources/BuildScripts/XCFrameworkBuild/main.swift) | [L · 选 LGPL-3.0+](../LICENSES/Nettle-choice.txt) | 同一 Nettle 源码的公钥运算库，依赖 GMP、Nettle。单独列入可重链输入，核对例外。
24. `gnutls` | [3.8.11](https://github.com/mpvkit/gnutls-build/blob/3.8.11/Sources/BuildScripts/XCFrameworkBuild/main.swift) | [L · LGPL-2.1+](../LICENSES/GnuTLS.txt) | 主库含内置 libtasn1、unistring，禁用工具、OpenSSL 兼容、p11-kit、zlib、idn。另查 gnulib 等对象。
25. `Libdav1d` | [1.5.3](https://github.com/mpvkit/libdav1d-build/blob/1.5.3/Sources/BuildScripts/XCFrameworkBuild/main.swift) | [P · BSD-2-Clause](../LICENSES/dav1d.txt) | 实版本线索 b546257。禁用测试、工具、示例及 xxhash muxer。核对 ARM 汇编文件头。
26. `Libuavs3d` | [1.2.1-fix](https://github.com/mpvkit/libuavs3d-build/blob/1.2.1-fix/Sources/BuildScripts/XCFrameworkBuild/main.swift) | [待核 · BSD-3-Clause 参考](../LICENSES/uavs3d-reference.txt) | 实 1.2.1 release，配方 version 1.0，pullLatestVersion=true，10bit 和交叉编译补丁。精确提交未确认，阻断二进制。
27. `Libuchardet` | [0.0.8](https://github.com/mpvkit/libuchardet-build/blob/0.0.8/Sources/BuildScripts/XCFrameworkBuild/main.swift) | [L 待核 · 选 LGPL-2.1+](../LICENSES/uchardet-choice.txt) | BUILD_BINARY=0。按适用文件头选择，另有 GPL-2.0+ 或 MPL-1.1。保留三选一声明，核对每个编入文件。
28. `Libbluray` | [1.4.0](https://github.com/mpvkit/libbluray-build/blob/1.4.0/Sources/BuildScripts/XCFrameworkBuild/main.swift) | [libbluray · L LGPL-2.1+](../LICENSES/libbluray.txt) | 禁用 bdj_jar，启用 freetype、libxml2。含 libudfread，补丁涉及 DADisk、fork/exec，确认未附 BD-J JAR。
29. `Libluajit` | [v2.1 浮动](https://github.com/mpvkit/libluajit-build/blob/2.1.0-fix/Sources/BuildScripts/XCFrameworkBuild/main.swift) | [P 待核 · MIT](../LICENSES/LuaJIT.txt) | 标签 2.1.0-fix，make -j8，修改库名。实 2.1.1784580905，需固定提交并带 Lua 5.1 声明。

## 组合库与传递依赖

### 播放核心与本地修改

[MPVKit 许可说明](https://github.com/mpvkit/MPVKit/blob/1.1.1/README.md#license) 对普通包声明 LGPLv3。清单全部使用普通包。按 [mpv Copyright](../LICENSES/mpv-Copyright.txt)，仅靠构建开关不能断言整体为 LGPL。本次用 `ar -t` 对照其 GPL 专属文件列表，未见 jack、oss、DVB、CDDA、DVD、caca、Direct3D、VAAPI、VDPAU 或 X11 对应目标文件。仍需确认条件编译和补丁。

[上游补丁目录](https://github.com/mpvkit/MPVKit/tree/1.1.1/Sources/BuildScripts/patch/libmpv) 涉及 MoltenVK 后端（LGPL-2.1+）、静态构建、tvOS 音频及 TLS 默认值。Lumino 默认明确开启 tls-verify。2026-12-21 的本地集成保留后端实现，将 `video_out_vulkan_context_moltenvk.m.o` 从主库副本剥离，通过 `ld -r -alias` 改名描述符，用 `Scripts/moltenvk_resize.c` 包装 control，再用 `-force_load`、`-ObjC`、`-dead_strip` 合成 `libmpv.2.dylib`。按改动过的组合库准备源码和重链材料，保留上游权利。不得只提供未改版 mpv 的链接。

[FFmpeg n9.1 的许可说明](../LICENSES/FFmpeg.txt) 列明外部库条件。七库实测启用 version3、GMP、GnuTLS，未见 enable-openssl、enable-nonfree 或 enable-gpl。配置包含 ffplay、SDL2 选项，清单未提供这两项独立产物，需查实际 config.h、链接映射和动态载入。OpenSSL 3.3.5 的 libcrypto 仍有成员进入同一动态库，须按 Apache-2.0 处理，不能依旧版 OpenSSL 说明推定授权。另见 [FFmpeg 分发说明](https://ffmpeg.org/legal.html)。

### 图形、色彩及 Rust

- [MoltenVK 固定修订](https://github.com/KhronosGroup/MoltenVK/tree/v1.4.2/ExternalRevisions) 及其依赖涉及 SPIRV-Cross 6c09849、SPIRV-Headers 29981f6、SPIRV-Tools 0d6fd73、Vulkan-Headers e3b1eec、volk 7768933、cereal a56bad8。分别保留 Apache、Khronos、MIT、BSD 声明，复核各目录例外。libplacebo 的配方还引用 MoltenVK 1.4.1 和 SPIRV-Cross vulkan-sdk-1.4.309.0。清单最终链接 MoltenVK 1.4.2。两套头文件、内嵌代码和编译器工具需按实际编入情况区分。
- [shaderc DEPS](https://github.com/google/shaderc/blob/v2025.5/DEPS) 固定 glslang 7a47e25、SPIRV-Headers b824a46、SPIRV-Tools 262bdab、Abseil 1315c90。保留 [glslang 复合文本](../LICENSES/glslang.txt)，其中有 BSD、MIT、Apache 和带 Bison 例外条款的 GPL 文本。按实际解析器、预处理器和生成文件逐项判断。effcee、RE2、GoogleTest 属配方依赖，测试已禁用，尚不能据下载列表判定被分发。另核内嵌反射头文件、libplacebo 子模块与生成的 shader。
- [libdovi 清单](https://github.com/quietvoid/dovi_tool/blob/libdovi-3.3.2/dolby_vision/Cargo.toml) 和 [Cargo.lock](https://github.com/quietvoid/dovi_tool/blob/libdovi-3.3.2/Cargo.lock) 对应 capi 候选闭包为 anyhow 1.0.98、bitvec_helpers 3.1.6、bitstream-io 2.6.0、bitvec 1.0.1、crc 3.3.0、crc-catalog 2.4.0、funty 2.0.0、radium 0.7.0、tap 1.0.1、wyz 0.5.1、tinyvec 1.9.0、libc 0.2.172。可选 XML、serde 和 CLI 不据此计入。
- 库内路径另见 addr2line 0.25.1、gimli 0.32.3、hashbrown 0.16.1、memchr 2.7.6、miniz_oxide 0.8.9、object 0.37.3、rustc-demangle 0.1.26。已取这 19 个 crate 的 MIT 文本，详见[索引](LICENSE_INDEX.md)。构建没有显式 `--locked`，使用 `-Zbuild-std=std,panic_abort`。需上游提供精确 rustc/nightly 提交、标准库锁文件、实际 cargo tree、compiler-builtins 等归属及对应源码。Rust 主分支授权仅供对照。

### 字体、协议与解码

- FreeType 选 [FTL](../LICENSES/FreeType-FTL.txt)，依据[双授权说明](../LICENSES/FreeType.txt)可用于 GPLv3。另保留 BDF、PCF、hash、zlib 与 HarfBuzz、Microsoft USE 通知。核对不同 Unicode 数据表生成时所用版本。现行 Unicode 文本不能代替旧数据的许可。
- [GnuTLS 3.8.11 分项授权](https://github.com/gnutls/gnutls/blob/3.8.11/README.md#L188-L202) 区分主库、工具和文档。内置 minitasn1、unistring 有 LGPL-2.1+ 文件，另有 gnulib、inih（BSD）、crau（MIT）。核对实际保留的 gnulib 对象和逐文件例外。Nettle、Hogweed 和 GMP 均保留双授权依据。
- libbluray 的内置 libudfread 保留 LGPL-2.1 文本。ASM Java 归属备用，当前配方禁用 BD-J JAR。uchardet 0.0.8 检查 src 下 73 个 C++/头文件发现 LGPL 相关标记，附[三选一原文](../LICENSES/uchardet-choice.txt)和完整 MPL。不能仅按 MPL-1.1 合并，仍需逐编译单元复核。
- **uavs3d** 的版本串指向 `51f936c182afae3d58da9aa4871ad8a439db4494`。[上游仓库](https://github.com/uavs3/uavs3d)的对应提交及 COPYING 未能取回。现存 BSD 文本只证明所取分支快照。索取 CI 源树、交叉编译补丁和生成版本文件，或用可验证提交自行重建并更新全部受影响摘要。
- **LuaJIT** 的滚动版本时间戳对应[候选提交](https://github.com/LuaJIT/LuaJIT/commit/2460b3ff93a1c955de3d62cfc825de7d68dc272e)。时间匹配不足以确定源码。需核准提交、Makefile 修改以及 Lua 许可。
- 系统动态库包括 Apple 框架、libxml2、iconv、zlib 等，查 `Scripts/bundle_dylibs.py` 并对发布成品执行 `otool -L`。区分系统库、SDK 头和实际复制进去的运行时代码，特别是 Swift 兼容库。不要随源码打包 Apple SDK、系统字体、开发者证书或媒体。

上述为工程取证和发布检查。没有上游完整构建记录时，压缩包校验、符号和字符串无法证明所有静态代码来源，也不能确认专利或商标许可。
