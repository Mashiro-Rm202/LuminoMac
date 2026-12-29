# 授权文本来源与校验值

[Lumino GPLv3 全文](../LICENSE) 取自 [GNU](https://www.gnu.org/licenses/gpl-3.0.txt)，SHA-256 `3972dc9744f6499f0f9b2dbf76696f2ae7ad8af9b23dde66d6af86c9dfb36986`。下表摘要针对 `LICENSES/` 中保存的每一份上游许可或授权声明文件，与 [源码清单](../Scripts/source-deps.json) 精确对应。Rust 双授权 crate 选择 MIT 路径；`Scripts/source_release.py` 会在每次发布与打包时自动校验全部 SHA-256。

文件 | 上游与范围 | SHA-256
---|---|---
[AMD-CAS](../LICENSES/AMD-CAS.txt) | [上游](https://raw.githubusercontent.com/GPUOpen-Effects/FidelityFX-CAS/master/LICENSE.txt) | `e008031a95f6f655def9eaf914118531c9e1055b8ea201eb98b9f95f1af9bec4`
[AMD-CAS-header](../LICENSES/AMD-CAS-header.txt) | [ffx_cas.h 授权段](https://raw.githubusercontent.com/GPUOpen-Effects/FidelityFX-CAS/master/ffx-cas/ffx_cas.h#L9-L22) | `bfa3faebc400ab1ccb2394a2b7aaa338637efd314240c7aeddde42eda36af09e`
[Anime4K](../LICENSES/Anime4K.txt) | [Anime4K](https://github.com/bloc97/Anime4K) · 随附 GLSL 头部，去除注释前缀 | `7cd29c5f918f4e24b2ad4e8fbe27d7e98b010bc9aadd63e49bab51a78964cc3e`
[Apache-2.0](../LICENSES/Apache-2.0.txt) | [上游](https://www.apache.org/licenses/LICENSE-2.0.txt) | `cfc7749b96f63bd31c3c42b5c471bf756814053e847c10f3eb003417bc523d30`
[FFmpeg](../LICENSES/FFmpeg.txt) | [上游](https://raw.githubusercontent.com/FFmpeg/FFmpeg/n9.1/LICENSE.md) | `e6dc72d5665a1ebd6dcc841de59278dad4ca77ecc47b03f1064a55c3e9ea8bb8`
[FreeType](../LICENSES/FreeType.txt) | [上游](https://raw.githubusercontent.com/freetype/freetype/VER-2-14-3/LICENSE.TXT) | `bd36c8b474855fa294c2ec5c184544478ef3720aad37d65a6296a4f264fd2d3b`
[FreeType-BDF](../LICENSES/FreeType-BDF.txt) | [freetype-2.14.3.tar.xz](https://download.savannah.gnu.org/releases/freetype/freetype-2.14.3.tar.xz) `src/bdf/README` 授权段 | `c280503578456a8b68cbc340855335c8cfc64d9c60cd175ae486af21f2745555`
[FreeType-FTL](../LICENSES/FreeType-FTL.txt) | [上游](https://raw.githubusercontent.com/freetype/freetype/VER-2-14-3/docs/FTL.TXT) | `5a5ee54c5001bbad1cdc1a57cc3dd4c42199b2da09d39c7ee41fab002d02967f`
[FreeType-PCF](../LICENSES/FreeType-PCF.txt) | [freetype-2.14.3.tar.xz](https://download.savannah.gnu.org/releases/freetype/freetype-2.14.3.tar.xz) `src/pcf/README` 授权段 | `4edbe2807d46f6679bc214fbd6c96547b2ea4d2454e2d94152b1cc114545d20c`
[FreeType-hash](../LICENSES/FreeType-hash.txt) | [freetype-2.14.3.tar.xz](https://download.savannah.gnu.org/releases/freetype/freetype-2.14.3.tar.xz) `src/base/fthash.c` 授权段 | `180939ebfe3b23a864b4ed529b46fd81a200c6907454f7f99a370674a4f8bff6`
[FreeType-zlib](../LICENSES/FreeType-zlib.txt) | [freetype-2.14.3.tar.xz](https://download.savannah.gnu.org/releases/freetype/freetype-2.14.3.tar.xz) `src/gzip/zlib.h` 授权段 | `02421fcfbfb1d656ef0b6ff4cd3c39f2946f08c3219fa42db482add7ce1f53ea`
[FriBidi](../LICENSES/FriBidi.txt) | [上游](https://raw.githubusercontent.com/fribidi/fribidi/v1.0.16/COPYING) | `32434afcc8666ba060e111d715bfdb6c2d5dd8a35fa4d3ab8ad67d8f850d2f2b`
[GMP](../LICENSES/GMP.txt) | [gmp-6.3.0.tar.xz](https://ftpmirror.gnu.org/gnu/gmp/gmp-6.3.0.tar.xz) `COPYING.LESSERv3` | `a853c2ffec17057872340eee242ae4d96cbf2b520ae27d903e1b2fef1a5f9d1c`
[GMP-grant](../LICENSES/GMP-grant.txt) | [gmp-6.3.0.tar.xz](https://ftpmirror.gnu.org/gnu/gmp/gmp-6.3.0.tar.xz) `README` 开头双授权声明 | `91391bf43eb676884863c0248c6862279db1d285272e3fdcfbb44bc0726daa00`
[GPL-2.0](../LICENSES/GPL-2.0.txt) | [上游](https://www.gnu.org/licenses/old-licenses/gpl-2.0.txt) | `edaef632cbb643e4e7a221717a6c441a4c1a7c918e6e4d56debc3d8739b233f6`
[GnuTLS](../LICENSES/GnuTLS.txt) | [gnutls-3.8.11.tar.xz](https://www.gnupg.org/ftp/gcrypt/gnutls/v3.8/gnutls-3.8.11.tar.xz) `COPYING.LESSERv2` | `20e50fe7aae3e56378ebf0417d9de904f55a0e61e4df315333e632a4d3555d95`
[HarfBuzz](../LICENSES/HarfBuzz.txt) | [上游](https://raw.githubusercontent.com/harfbuzz/harfbuzz/14.2.0/COPYING) | `ba8f810f2455c2f08e2d56bb49b72f37fcf68f1f4fade38977cfd7372050ad64`
[HarfBuzz-ms-use](../LICENSES/HarfBuzz-ms-use.txt) | [harfbuzz-14.2.0.tar.xz](https://github.com/harfbuzz/harfbuzz/releases/download/14.2.0/harfbuzz-14.2.0.tar.xz) `src/ms-use/COPYING` | `c2cfccb812fe482101a8f04597dfc5a9991a6b2748266c47ac91b6a5aae15383`
[LGPL-2.0](../LICENSES/LGPL-2.0.txt) | [上游](https://www.gnu.org/licenses/old-licenses/lgpl-2.0.txt) | `cc535c21133c895b56b374c8a1dc1eb948d99003ed2b47372069456b62f42b24`
[LGPL-2.1](../LICENSES/LGPL-2.1.txt) | [上游](https://www.gnu.org/licenses/old-licenses/lgpl-2.1.txt) | `20e50fe7aae3e56378ebf0417d9de904f55a0e61e4df315333e632a4d3555d95`
[LGPL-3.0](../LICENSES/LGPL-3.0.txt) | [上游](https://www.gnu.org/licenses/lgpl-3.0.txt) | `e3a994d82e644b03a792a930f574002658412f62407f5fee083f2555c5f23118`
[LittleCMS](../LICENSES/LittleCMS.txt) | [上游](https://raw.githubusercontent.com/mm2/Little-CMS/lcms2.17/LICENSE) | `6dbd60437f8ef91d8de1f08ad75882547fd4931bfcc3566a0735f28db1484d31`
[MoltenVK](../LICENSES/MoltenVK.txt) | [上游](https://raw.githubusercontent.com/KhronosGroup/MoltenVK/v1.4.2/LICENSE) | `cfc7749b96f63bd31c3c42b5c471bf756814053e847c10f3eb003417bc523d30`
[MoltenVK-Vulkan-Headers](../LICENSES/MoltenVK-Vulkan-Headers.txt) | [上游](https://raw.githubusercontent.com/KhronosGroup/Vulkan-Headers/e3b1eec08173d6b825cd3ac88c885a63b621504a/LICENSE.md) | `95ad366d23fadf701d355bc45fb8b82ae2d700239471d35d41286ac3b08ff903`
[Nettle](../LICENSES/Nettle.txt) | [nettle-3.10.tar.gz](https://ftpmirror.gnu.org/gnu/nettle/nettle-3.10.tar.gz) `COPYING.LESSERv3` | `a853c2ffec17057872340eee242ae4d96cbf2b520ae27d903e1b2fef1a5f9d1c`
[Nettle-choice](../LICENSES/Nettle-choice.txt) | [nettle-3.10.tar.gz](https://ftpmirror.gnu.org/gnu/nettle/nettle-3.10.tar.gz) `aes.h` 授权段 | `e021a909f4fd6b2db925a7a2da213ad18fe0d4a1d8a5a1b7ef6c314613a45614`
[Rust-Apache](../LICENSES/Rust-Apache.txt) | [上游](https://raw.githubusercontent.com/rust-lang/rust/master/LICENSE-APACHE) | `62c7a1e35f56406896d7aa7ca52d0cc0d272ac022b5d2796e7d6905db8a3636a`
[Rust-MIT](../LICENSES/Rust-MIT.txt) | [上游](https://raw.githubusercontent.com/rust-lang/rust/master/LICENSE-MIT) | `b71bd43a069ca0641a9ecfe585ca7b3c53b5cc1608f8b68321168698e28b5ea1`
[SPIRV-Cross](../LICENSES/SPIRV-Cross.txt) | [上游](https://raw.githubusercontent.com/KhronosGroup/SPIRV-Cross/6c09849fe88c48eaed08413aa022aaa136a3a057/LICENSE) | `cfc7749b96f63bd31c3c42b5c471bf756814053e847c10f3eb003417bc523d30`
[SPIRV-Headers](../LICENSES/SPIRV-Headers.txt) | [上游](https://raw.githubusercontent.com/KhronosGroup/SPIRV-Headers/29981f65241605e08b0ede4cfeb999fe3b723c6a/LICENSE) | `ea43b1de38a6f90c488800d66dec1ed671e68cda530266bc96951fb5b6307613`
[SPIRV-Tools](../LICENSES/SPIRV-Tools.txt) | [上游](https://raw.githubusercontent.com/KhronosGroup/SPIRV-Tools/0d6fd73ca73830ccab5fa1f00ed5ed40124e2c55/LICENSE) | `cfc7749b96f63bd31c3c42b5c471bf756814053e847c10f3eb003417bc523d30`
[Unicode](../LICENSES/Unicode.txt) | [上游](https://www.unicode.org/license.txt) | `e7a93b009565cfce55919a381437ac4db883e9da2126fa28b91d12732bc53d96`
[Vulkan-Headers](../LICENSES/Vulkan-Headers.txt) | [上游](https://raw.githubusercontent.com/KhronosGroup/Vulkan-Headers/74d8a6cb930c68ef617b202c3ff3c59d919e086b/LICENSE.md) | `ac24e5ea920e4318e4d02c4086ae51f53cfb03feed06c18df1019e7ada1ec7bc`
[cereal](../LICENSES/cereal.txt) | [上游](https://raw.githubusercontent.com/USCiLab/cereal/a56bad8bbb770ee266e930c95d37fff2a5be7fea/LICENSE) | `58604a126af6a671ea390ee3d5b3e42228aa59b2858fb7af1d5b20b31739ccbb`
[crau](../LICENSES/crau.txt) | [gnutls-3.8.11.tar.xz](https://www.gnupg.org/ftp/gcrypt/gnutls/v3.8/gnutls-3.8.11.tar.xz) `lib/crau/LICENSE` | `b3c9aed2f5750f6bf698c74916d675d1734e12455b96bfdf6f90e23ab01595cd`
[dav1d](../LICENSES/dav1d.txt) | [上游](https://raw.githubusercontent.com/videolan/dav1d/1.5.3/COPYING) | `dd92c3c2247c5651606fc23a5e2d6a1ebc5ace9a3e49cbde0e12f05ad1cb1ee5`
[fast_float](../LICENSES/fast_float.txt) | [fast_float 97b54ca](https://github.com/fastfloat/fast_float/blob/97b54ca9e75f5303507699d27c6b4f4efe4641a1/LICENSE-MIT) · Apache-2.0 OR MIT OR BSL-1.0 | `e562f3f974ced7e69dd1db77b820b36bcf8f30377f1aa105723fba449c53c4e6`
[glslang](../LICENSES/glslang.txt) | [glslang 16.2.0](https://raw.githubusercontent.com/KhronosGroup/glslang/16.2.0/LICENSE.txt) | `17e70c676e1521ff3e4686f04a2053d93a7e28a33be8de7ec37ab0ff72feb677`
[inih](../LICENSES/inih.txt) | [gnutls-3.8.11.tar.xz](https://www.gnupg.org/ftp/gcrypt/gnutls/v3.8/gnutls-3.8.11.tar.xz) `lib/inih/LICENSE.txt` | `9ae3b39e83e9158e44b67733baa3bb2d84e80efdcfb14a5820210a42c7abdf7f`
[jinja](../LICENSES/jinja.txt) | [jinja 1520688](https://github.com/pallets/jinja/blob/15206881c006c79667fe5154fe80c01c65410679/LICENSE.txt) · BSD-3-Clause（仅构建期代码生成） | `3b49dcee4105eb37bac10faf1be260408fe85d252b8e9df2e0979fc1e094437b`
[libass](../LICENSES/libass.txt) | [上游](https://raw.githubusercontent.com/libass/libass/0.17.5/COPYING) | `f7e30699d02798351e7f839e3d3bfeb29ce65e44efa7735c225464c4fd7dfe9c`
[libdovi](../LICENSES/libdovi.txt) | [上游](https://raw.githubusercontent.com/quietvoid/dovi_tool/libdovi-3.3.2/dolby_vision/LICENSE) | `f35d4515dd8d81c7996af2b20e9605561d1af0c21bc12ba7cc4fa4c60aed2178`
[libplacebo](../LICENSES/libplacebo.txt) | [上游](https://raw.githubusercontent.com/haasn/libplacebo/v7.387.0/LICENSE) | `b3aa400aca6d2ba1f0bd03bd98d03d1fe7489a3bbb26969d72016360af8a5c9d`
[libunibreak](../LICENSES/libunibreak.txt) | [上游](https://raw.githubusercontent.com/adah1972/libunibreak/libunibreak_6_1/LICENCE) | `0c57e2ec42ece17791a75d2f9b2f8e0663181be008667a507f765b3ef22522db`
[markupsafe](../LICENSES/markupsafe.txt) | [markupsafe 297fc8e](https://github.com/pallets/markupsafe/blob/297fc8e356e6836a62087949245d09a28e9f1b13/LICENSE.txt) · BSD-3-Clause（仅构建期代码生成） | `489a8e1108509ed98a37bb983e11e0f7e1d31f0bd8f99a79c8448e7ff37d07ea`
[mpv-Copyright](../LICENSES/mpv-Copyright.txt) | [上游](https://raw.githubusercontent.com/mpv-player/mpv/v0.42.0/Copyright) | `bfe9ee4cceabcb8ecbfadf208d04156f73d801e6a57369a5606bb8341e204a23`
[mpv-gpu-next](../LICENSES/mpv-gpu-next.txt) | [mpv-0.42.0.tar.gz](https://github.com/mpv-player/mpv/archive/refs/tags/v0.42.0.tar.gz) `video/out/vo_gpu_next.c` 授权段 | `8a6a657525279c59e83257bca266383896ea65c8a7f6efa69a9e84e86709665b`
[mpv-vo](../LICENSES/mpv-vo.txt) | [mpv-0.42.0.tar.gz](https://github.com/mpv-player/mpv/archive/refs/tags/v0.42.0.tar.gz) `video/out/vo.h` 授权段 | `97343625517d382fcf29c61058e39ce31d709568724d88f89771468a4af29b62`
[rust/addr2line-0.27.1](../LICENSES/rust/addr2line-0.27.1.txt) | [crate](https://static.crates.io/crates/addr2line/addr2line-0.27.1.crate) `LICENSE-MIT` · Apache-2.0 OR MIT | `e99d88d232bf57d70f0fb87f6b496d44b6653f99f8a63d250a54c61ea4bcde40`
[rust/anyhow-1.0.98](../LICENSES/rust/anyhow-1.0.98.txt) | [crate](https://static.crates.io/crates/anyhow/anyhow-1.0.98.crate) `LICENSE-MIT` · MIT OR Apache-2.0 | `23f18e03dc49df91622fe2a76176497404e46ced8a715d9d2b67a7446571cca3`
[rust/bitstream-io-2.6.0](../LICENSES/rust/bitstream-io-2.6.0.txt) | [crate](https://static.crates.io/crates/bitstream-io/bitstream-io-2.6.0.crate) `LICENSE-MIT` · MIT/Apache-2.0 | `7a65c85c057a5538fdd8215b7aa2f3e0353f3b07c3e00bb409070b2b81375895`
[rust/bitvec-1.0.1](../LICENSES/rust/bitvec-1.0.1.txt) | [crate](https://static.crates.io/crates/bitvec/bitvec-1.0.1.crate) `LICENSE.txt` · MIT | `411781fd38700f2357a14126d0ab048164ab881f1dcb335c1bb932e232c9a2f5`
[rust/bitvec_helpers-3.1.6](../LICENSES/rust/bitvec_helpers-3.1.6.txt) | [crate](https://static.crates.io/crates/bitvec_helpers/bitvec_helpers-3.1.6.crate) `LICENSE` · MIT | `0f72e611b9a0336174789cdeb94ef2c6e6b9f6e317e168307fc28fc0d9bf3c3e`
[rust/crc-3.3.0](../LICENSES/rust/crc-3.3.0.txt) | [crate](https://static.crates.io/crates/crc/crc-3.3.0.crate) `LICENSE-MIT` · MIT OR Apache-2.0 | `3488679340a49ecc34d342c4009d2dabf76f4a21f12aec2ca99b15805d656544`
[rust/crc-catalog-2.4.0](../LICENSES/rust/crc-catalog-2.4.0.txt) | [crate](https://static.crates.io/crates/crc-catalog/crc-catalog-2.4.0.crate) `LICENSES/MIT.txt` · MIT OR Apache-2.0 | `5ef8fcfb6cccec8fcae043c834099a60c8b7406408db576e026d2b7e67dc5cf5`
[rust/funty-2.0.0](../LICENSES/rust/funty-2.0.0.txt) | [crate](https://static.crates.io/crates/funty/funty-2.0.0.crate) `LICENSE.txt` · MIT | `f790cc576999f5998c766d3d26d7d64dc368e805a98461484f65e8d961ec6d9f`
[rust/gimli-0.34.0](../LICENSES/rust/gimli-0.34.0.txt) | [crate](https://static.crates.io/crates/gimli/gimli-0.34.0.crate) `LICENSE-MIT` · MIT OR Apache-2.0 | `7b63ecd5f1902af1b63729947373683c32745c16a10e8e6292e2e2dcd7e90ae0`
[rust/hashbrown-0.17.1](../LICENSES/rust/hashbrown-0.17.1.txt) | [crate](https://static.crates.io/crates/hashbrown/hashbrown-0.17.1.crate) `LICENSE-MIT` · MIT OR Apache-2.0 | `ff8f68cb076caf8cefe7a6430d4ac086ce6af2ca8ce2c4e5a2004d4552ef52a2`
[rust/libc-0.2.172](../LICENSES/rust/libc-0.2.172.txt) | [crate](https://static.crates.io/crates/libc/libc-0.2.172.crate) `LICENSE-MIT` · MIT OR Apache-2.0 | `a8d47ff51ca256f56a8932dba07660672dbfe3004257ca8de708aac1415937a1`
[rust/memchr-2.8.3](../LICENSES/rust/memchr-2.8.3.txt) | [crate](https://static.crates.io/crates/memchr/memchr-2.8.3.crate) `LICENSE-MIT` · Unlicense OR MIT | `0f96a83840e146e43c0ec96a22ec1f392e0680e6c1226e6f3ba87e0740af850f`
[rust/miniz_oxide-0.9.1](../LICENSES/rust/miniz_oxide-0.9.1.txt) | [crate](https://static.crates.io/crates/miniz_oxide/miniz_oxide-0.9.1.crate) `LICENSE-MIT.md` · MIT OR Zlib OR Apache-2.0 | `799e9ca9d179295ef372f25d3769cdda7d25bb2668add6a6a1e22d1e4c678b8d`
[rust/object-0.39.1](../LICENSES/rust/object-0.39.1.txt) | [crate](https://static.crates.io/crates/object/object-0.39.1.crate) `LICENSE-MIT` · Apache-2.0 OR MIT | `0b74dfa0bcee5c420c6b7f67b4b2658f9ab8388c97b8e733975f2cecbdd668a6`
[rust/radium-0.7.0](../LICENSES/rust/radium-0.7.0.txt) | [crate](https://static.crates.io/crates/radium/radium-0.7.0.crate) `LICENSE.txt` · MIT | `13f4cc9fbc8d4a447b28aa84019c10ad4abf4b5f6919db061bf6690ccc23bc02`
[rust/rustc-demangle-0.1.28](../LICENSES/rust/rustc-demangle-0.1.28.txt) | [crate](https://static.crates.io/crates/rustc-demangle/rustc-demangle-0.1.28.crate) `LICENSE-MIT` · MIT/Apache-2.0 | `378f5840b258e2779c39418f3f2d7b2ba96f1c7917dd6be0713f88305dbda397`
[rust/tap-1.0.1](../LICENSES/rust/tap-1.0.1.txt) | [crate](https://static.crates.io/crates/tap/tap-1.0.1.crate) `LICENSE.txt` · MIT | `8b4e95f5cf0dc40269c99f7b787203ffe04ded245ca2427422c196efa2b2f42a`
[rust/tinyvec-1.9.0](../LICENSES/rust/tinyvec-1.9.0.txt) | [crate](https://static.crates.io/crates/tinyvec/tinyvec-1.9.0.crate) `LICENSE-MIT.md` · Zlib OR Apache-2.0 OR MIT | `4736b5d379253afa45744afc79ddb475912b213e939bdf7cb97d9a8b6f700e5f`
[rust/wyz-0.5.1](../LICENSES/rust/wyz-0.5.1.txt) | [crate](https://static.crates.io/crates/wyz/wyz-0.5.1.txt) `LICENSE.txt` · MIT | `411781fd38700f2357a14126d0ab048164ab881f1dcb335c1bb932e232c9a2f5`
[uchardet-MPL](../LICENSES/uchardet-MPL.txt) | [uchardet-0.0.8.tar.xz](https://www.freedesktop.org/software/uchardet/releases/uchardet-0.0.8.tar.xz) `COPYING` | `107a29ccdd2d778aa2df5462f85dddfa099059abd22e064e07ec2cc9bafc37cd`
[uchardet-choice](../LICENSES/uchardet-choice.txt) | [uchardet-0.0.8.tar.xz](https://www.freedesktop.org/software/uchardet/releases/uchardet-0.0.8.tar.xz) `src/uchardet.cpp` 授权段 | `ecee5662ab874693bf13ea0193fb53eac82ac72367d4eea29c9d740390fbe683`
[yt-dlp-external](../LICENSES/yt-dlp-external.txt) | [上游](https://raw.githubusercontent.com/yt-dlp/yt-dlp/master/LICENSE) | `7e12e5df4bae12cb21581ba157ced20e1986a0508dd10d0e8a4ab9a4cf94e85c`

## 补充文件级声明

从下列固定版本源码提取的许可与版权声明按文件路径分组，相同原文合并。覆盖相关头文件及同一上游包的部分可选实现，实际链接范围见对应源码的 build-evidence/libmpv.link.map。GnuTLS 另附 ARM 汇编文件引用的 lib/accelerated/x86/license.txt。

文件 | 上游归档 | SHA-256
---|---|---
[SPIRV-Cross 附加声明](../LICENSES/notices/SPIRV-Cross.txt) | [SPIRV-Cross-6c09849.tar.gz](https://github.com/KhronosGroup/SPIRV-Cross/archive/6c09849fe88c48eaed08413aa022aaa136a3a057.tar.gz) | `33e2e0a5adff916c13c61ef04ac2c057caeafed6604ff985d281732777626573`
[cereal 附加声明](../LICENSES/notices/cereal.txt) | [cereal-a56bad8.tar.gz](https://github.com/USCiLab/cereal/archive/a56bad8bbb770ee266e930c95d37fff2a5be7fea.tar.gz) | `6a8e6243bd207b6c1335b5a69793b7184f406d2ca9d2c2879fcf2169d3bdaf75`
[dav1d 附加声明](../LICENSES/notices/dav1d.txt) | [dav1d-1.5.3.tar.bz2](https://code.videolan.org/videolan/dav1d/-/archive/1.5.3/dav1d-1.5.3.tar.bz2) | `b7452cfe2361c066bf49f6fd58716f542d0f1a7b0bea3bf53c65677c34a641ce`
[ffmpeg 附加声明](../LICENSES/notices/ffmpeg.txt) | [ffmpeg-n9.1.tar.gz](https://github.com/FFmpeg/FFmpeg/archive/refs/tags/n9.1.tar.gz) | `2907e4126fce1dc4a5dfe44bfd518c5b08612cde2c8c2571dd314d3b852a8fd9`
[freetype 附加声明](../LICENSES/notices/freetype.txt) | [freetype-2.14.3.tar.xz](https://download.savannah.gnu.org/releases/freetype/freetype-2.14.3.tar.xz) | `c5ecf47137320f0644c7438c754b2df04fd057c1f30dc1cce3bd822f5bd1efb7`
[glslang 附加声明](../LICENSES/notices/glslang.txt) | [glslang-16.2.0.tar.gz](https://github.com/KhronosGroup/glslang/archive/refs/tags/16.2.0.tar.gz) | `0621cc3e665cb0a5609213f7ea94a3d89a01f1b10f27ca246e48c6f064e51a5f`
[gnutls 附加声明](../LICENSES/notices/gnutls.txt) | [gnutls-3.8.11.tar.xz](https://www.gnupg.org/ftp/gcrypt/gnutls/v3.8/gnutls-3.8.11.tar.xz) | `69aa184a8db5f96c4d2883ed040813951dcd81a4ae2dd56708dcef8c2f497fc0`
[harfbuzz 附加声明](../LICENSES/notices/harfbuzz.txt) | [harfbuzz-14.2.0.tar.xz](https://github.com/harfbuzz/harfbuzz/releases/download/14.2.0/harfbuzz-14.2.0.tar.xz) | `ad176decd26b7e9919a780da7c7d3ab819f3dcbec2f8dfca64c106a445243250`
[lcms2 附加声明](../LICENSES/notices/lcms2.txt) | [lcms2-2.17.tar.gz](https://github.com/mm2/Little-CMS/releases/download/lcms2.17/lcms2-2.17.tar.gz) | `816619172262b26506cbf5f2260c23a8122fbce93d4babe5f09e1ee16c3d4b25`
[libass 附加声明](../LICENSES/notices/libass.txt) | [libass-0.17.5.tar.xz](https://github.com/libass/libass/releases/download/0.17.5/libass-0.17.5.tar.xz) | `b172aafd62b2d9ea5b91090d6db3536f812fcd2a4e592bf586ec86fd2fd71272`
[libplacebo 附加声明](../LICENSES/notices/libplacebo.txt) | [libplacebo-7.387.0.tar.gz](https://github.com/haasn/libplacebo/archive/refs/tags/v7.387.0.tar.gz) | `bc3452fe6575ae1b46edc70a8978ec8ca7e27c8767ba70b616d4fa71f61437b7`
[libunibreak 附加声明](../LICENSES/notices/libunibreak.txt) | [libunibreak-6.1.tar.gz](https://github.com/adah1972/libunibreak/releases/download/libunibreak_6_1/libunibreak-6.1.tar.gz) | `204f2a2e41d76977d5ae4c08dfd11414b3d09ccb778e919408b2064a4ea1f58d`
[mpv 附加声明](../LICENSES/notices/mpv.txt) | [mpv-0.42.0.tar.gz](https://github.com/mpv-player/mpv/archive/refs/tags/v0.42.0.tar.gz) | `2700523729ea7ef9e25e3cff22643e6c04c79007dc5df052ef0200aa266ab363`
[nettle 附加声明](../LICENSES/notices/nettle.txt) | [nettle-3.10.tar.gz](https://ftpmirror.gnu.org/gnu/nettle/nettle-3.10.tar.gz) | `a882ee6e5c73c2543e823b82b7dc4fde7dbb407a6ed10d6767284a69f45e0976`
