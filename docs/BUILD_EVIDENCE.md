# 构建与链接证据 · macOS arm64（v1.7.2 全量源码自编译）

2026-12-29 · 配方 `lumino-source-arm64-macos14-v2` · 目标 `arm64-apple-macos14.0` · [源码清单](../Scripts/source-deps.json) · [依赖审计](DEPENDENCY_AUDIT.md)

本版本播放库 `libmpv.2.dylib` 由 `Scripts/build_libmpv_from_source.py` 在隔离前缀（`PKG_CONFIG_LIBDIR` 严格隔离，屏蔽 `/opt/homebrew` 与 `/usr/local` 依赖发现）中完全从官方上游源码包离线编译，并以 `-Wl,-force_load libmpv.a` + `-Wl,-dead_strip` + 显式 30 个静态归档白名单 + `-Wl,-exported_symbols_list`（仅导出 `_mpv_*` 公共 C API）链接生成。

## 最终产物与工具链指纹

项目 | 值
---|---
产物文件 | `libmpv.2.dylib`（`36,909,184` 字节 / `35.20 MiB`）
未签名前链接产物 SHA-256 | `61292652917880335895674e3b299fa324f415e821dbe0aba87633ff37d85826`（打包进 `Lumino.app` 后经 `codesign` 临时签名会更新 Mach-O 签名段）
架构与最低系统 | `arm64` · `minos 14.0` · `25` 个 Apple 系统动态库 · 零外部路径引用
运行时探针 | `mpv-version = mpv v0.42.0` · `ffmpeg-version = n9.1` · GnuTLS 默认根证书 `/etc/ssl/cert.pem`
构建主机与 SDK | Apple Silicon (`arm64`) · `MacOSX26.5.sdk`
C/C++/ObjC 编译器 | `Apple clang version 21.0.0 (clang-2100.4.1.1)`
构建工具 | `meson 1.13.1` · `ninja 1.13.2` · `cmake 4.5.1` · `pkgconf 3.0.11` · `rustc 1.101.0` · `cargo-c 0.10.28`
`libdovi` 离线依赖包 | `libdovi-3.3.2-vendor.tar.gz` · SHA-256 `a6690297a51cca207fe203815f2f406d3440ef61b79b62b15abb985d785dfb86`

## 26 份上游源码包校验值

组件 | 版本 | 源码包文件名 | SHA-256
---|---|---|---
`gmp` | `6.3.0` | `gmp-6.3.0.tar.xz` | `a3c2b80201b89e68616f4ad30bc66aee4927c3ce50e33929ca819d5c43538898`
`nettle` | `3.10` | `nettle-3.10.tar.gz` | `b4c518adb174e484cb4acea54118f02380c7133771e7e9beb98a0787194ee47c`
`gnutls` | `3.8.11` | `gnutls-3.8.11.tar.xz` | `91bd23c4a86ebc6152e81303d20cf6ceaeb97bc8f84266d0faec6e29f17baa20`
`libunibreak` | `6.1` | `libunibreak-6.1.tar.gz` | `cc4de0099cf7ff05005ceabff4afed4c582a736abc38033e70fdac86335ce93f`
`freetype` | `2.14.3` | `freetype-2.14.3.tar.xz` | `36bc4f1cc413335368ee656c42afca65c5a3987e8768cc28cf11ba775e785a5f`
`fribidi` | `1.0.16` | `fribidi-1.0.16.tar.xz` | `1b1cde5b235d40479e91be2f0e88a309e3214c8ab470ec8a2744d82a5a9ea05c`
`harfbuzz` | `14.2.0` | `harfbuzz-14.2.0.tar.xz` | `94017020f96d025bb66ae91574e4cf334bcad23e8175a8a40565b3721bc2eaff`
`libass` | `0.17.5` | `libass-0.17.5.tar.xz` | `2dca25c0e0c837ddf00b52011b3f82cac1e4ddd3ad018227806b0c2288864acc`
`uchardet` | `0.0.8` | `uchardet-0.0.8.tar.xz` | `e97a60cfc00a1c147a674b097bb1422abd9fa78a2d9ce3f3fdcc2e78a34ac5f0`
`lcms2` | `2.17` | `lcms2-2.17.tar.gz` | `d11af569e42a1baa1650d20ad61d12e41af4fead4aa7964a01f93b08b53ab074`
`dav1d` | `1.5.3` | `dav1d-1.5.3.tar.bz2` | `e099f53253f6c247580c554d53a13f1040638f2066edc3c740e4c2f15174ce22`
`libdovi` | `3.3.2` | `dovi_tool-libdovi-3.3.2.tar.gz` | `8ccb1922d7dbb57bc4f2c15c10b90c462f7a5f292efe317c116db923728dd3f1`
`Vulkan-Headers` | `e3b1eec` | `Vulkan-Headers-e3b1eec.tar.gz` | `f492279345cbc10708b64fcd432b3ff6c8246a5837c4db2b649abba00cf82208`
`SPIRV-Headers` | `29981f6` | `SPIRV-Headers-29981f6.tar.gz` | `232899f1ad4104fb5bc377b94596c7621575eee62ad9a9e8f929b63a7dd8a7ad`
`SPIRV-Tools` | `0d6fd73` | `SPIRV-Tools-0d6fd73.tar.gz` | `20219c0962dffb0d7644bb3116a5923cfcf0526a569baa0b2a17343dd2fa6e5d`
`SPIRV-Cross` | `6c09849` | `SPIRV-Cross-6c09849.tar.gz` | `b81b9956289950570953738e666a031ca32ff64e4fc925eba89f227c42109518`
`cereal` | `a56bad8` | `cereal-a56bad8.tar.gz` | `12e10fb541270632f6683286ce8c7e8c321fe4addb53fa91ed498b95c1758f93`
`MoltenVK` | `1.4.2` | `MoltenVK-1.4.2.tar.gz` | `6864db532f1dbbdb621a8d0ec13f24edae318fd9269dd3dd0cdff791334bb1cb`
`glslang` | `16.2.0` | `glslang-16.2.0.tar.gz` | `01985335785c97906a91afe3cb5ee015997696181ec6c125bab5555602ba08e2`
`fast_float` | `97b54ca` | `fast_float-97b54ca.tar.gz` | `2b132274539286e41f37857cac22aa8441d21bd86d55de825a3342b149f66801`
`jinja` | `1520688` | `jinja-1520688.tar.gz` | `b88a20dcc2e34072fcf4159325bc6c34cd4b29a81a8b83d15d2f28ba561da296`
`markupsafe` | `297fc8e` | `markupsafe-297fc8e.tar.gz` | `da7c010c9c81a66ac73036558c1fcb6212b50482f43211cd1254035b94f82414`
`libplacebo-Vulkan-Headers` | `74d8a6c` | `libplacebo-Vulkan-Headers-74d8a6c.tar.gz` | `75967a8288ff16044a86d1af462b96d2e75c435937efb75f2bb4102ab0382f29`
`libplacebo` | `7.387.0` | `libplacebo-7.387.0.tar.gz` | `f9e62d3774a9c4cfd198ec3abaa88294aaade2e31c04d5ab02bcf4abc98b1df5`
`ffmpeg` | `n9.1` | `ffmpeg-n9.1.tar.gz` | `0ac7c9b9806b58eda00a528dcba316a2f33d291d949438900efa811d04b051bd`
`mpv` | `0.42.0` | `mpv-0.42.0.tar.gz` | `bcfebbfa2b65a6d88dc97ea18117831072373e38b5785a2afb874ed4df5070dd`

## 链接映射保留成员统计（`libmpv.link.map`）

从 `-Wl,-map` 统计最终进入 `libmpv.2.dylib` 的唯一静态归档对象成员数（共 27 个非空归档，完整映射文件与全部生成 `config.h` 均随附于对应源码包 `build-evidence/` 目录）：

静态归档 | 保留成员 | 静态归档 | 保留成员
---|---:|---|---:
`libavcodec.a` | 925 | `libdav1d.a` | 58
`libavformat.a` | 428 | `libharfbuzz.a` | 52
`libavfilter.a` | 426 | `libMoltenVK.a` | 51
`libgnutls.a` | 299 | `libuchardet.a` | 50
`libmpv.a` | 220 | `libplacebo.a` | 46
`libgmp.a` | 203 | `libglslang.a` | 35
`libnettle.a` | 135 | `libswscale.a` | 35
`libhogweed.a` | 104 | `libdovi.a` | 32
`libavutil.a` | 97 | `libfreetype.a` | 27
`libass.a` | 25 | `liblcms2.a` | 21
`libSPIRV-Tools.a` | 18 | `libswresample.a` | 12
`libfribidi.a` | 9 | `libSPIRVCross.a` | 7
`libunibreak.a` | 5 | `libavdevice.a` | 2
`libglslang-default-resource-limits.a` | 1 | |

## 核心构建配置摘要

### mpv 0.42.0（`mpv/config.h` 实测）

```text
-Dlibmpv=true -Dcplayer=false -Dgpl=false
-Dvulkan=enabled -Dmoltenvk=enabled -Dvideotoolbox-pl=enabled
-Dcoreaudio=enabled -Davfoundation=enabled -Duchardet=enabled -Diconv=enabled -Dlcms2=enabled
-Dlua=disabled -Dlibbluray=disabled -Djavascript=disabled -Drubberband=disabled
-Dzimg=disabled -Djpeg=disabled -Dvapoursynth=disabled -Dlibarchive=disabled
-Dgl=disabled -Dcocoa=disabled -Dswift-build=disabled
```

实测宏：`HAVE_GPL=0`、`HAVE_LUA=0`、`HAVE_LIBBLURAY=0`、`HAVE_MOLTENVK=1`、`HAVE_VULKAN=1`、`HAVE_VIDEOTOOLBOX_PL=1`、`HAVE_COREAUDIO=1`、`HAVE_AVFOUNDATION=1`、`HAVE_UCHARDET=1`、`HAVE_LCMS2=1`。

### FFmpeg n9.1（`ffmpeg/config.h` 实测）

```text
--arch=arm64 --target-os=darwin --enable-static --disable-shared --enable-pic
--enable-optimizations --enable-neon --enable-asm
--enable-version3 --disable-gpl --disable-nonfree
--disable-programs --disable-doc --disable-debug --enable-stripping
--disable-devices --disable-outdevs --disable-indevs --disable-encoders --disable-muxers
--enable-network --enable-videotoolbox --enable-libxml2 --enable-zlib --enable-bzlib --enable-iconv
--enable-gmp --enable-gnutls --enable-libdav1d --enable-libass --enable-lcms2
--enable-vulkan --enable-libplacebo --disable-openssl --disable-coreimage
```

实测宏：`CONFIG_GPL=0`、`CONFIG_NONFREE=0`、`CONFIG_VERSION3=1`、`CONFIG_OPENSSL=0`、`CONFIG_GNUTLS=1`、`CONFIG_GMP=1`、`CONFIG_LIBDAV1D=1`、`CONFIG_LIBASS=1`、`CONFIG_LIBPLACEBO=1`、`CONFIG_VIDEOTOOLBOX=1`、`CONFIG_VULKAN=1`。

## 校验范围

上表记录本次构建样本。不同构建目录、工具链与签名可改变字节摘要。实际发行包以同版归档内 build-evidence/BUILD_METADATA.json 和随包 SHA-256 为准。Rust vendor 校验按每个相对路径与文件内容计算，固定值见 Scripts/source-deps.json。发布时重新写入不含本机属主和时间戳的归档，并记录其文件摘要。
