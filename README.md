# Lumino for macOS

为 Apple Silicon 设计的原生视频播放器。支持 Emby / Jellyfin、打开本地视频、网络直链和直播流。播放界面支持字幕、弹幕、HDR10 / 杜比视界（Display P3 线性 EDR）、Anime4K 超分与真人视频锐化（CAS）。使用 SwiftUI、AppKit、SwiftPM 和全量源码自编译 `libmpv`。

## 下载与安装（GitHub Releases）

前往本仓库的 [Releases 页面](https://github.com/Mashiro-Rm202/LuminoMac/releases) 下载对应版本的 `Lumino-<版本>-arm64.dmg`（附 `.sha256` 校验文件及 GPLv3 完整对应源码归档 `Lumino-<版本>-Corresponding-Source.tar.gz`）。

- **系统要求**：Apple Silicon（M1 / M2 / M3 / M4）Mac，macOS 14.0 及以上。内置独立播放引擎与着色器，无需安装 Homebrew 或任何运行依赖。
- **安装方式**：打开 DMG，将 `Lumino.app` 拖入「Applications（应用程序）」文件夹。
- **首次打开**采用本地临时签名，未经 Developer ID 签名和 Apple 公证。请先核对发布来源和 SHA-256。仅在确认来源可信且系统提供相应选项时，通过「系统设置 → 隐私与安全性」允许打开。若提示损坏或检测到恶意软件，请停止安装。
- 本软件使用 FFmpeg（LGPL-3.0-or-later）。请在同一发布页下载文件名包含 Corresponding-Source 的同版本归档，内含依赖、补丁和重建脚本。第三方条款见 [THIRD_PARTY_NOTICES.md](THIRD_PARTY_NOTICES.md)。

## 1.7.2 更新记录（构建 22）

- 海报按登录凭证隔离，切换系统代理时保留排队中的请求，取消自动连播后不再恢复旧倒计时。
- B 站和腾讯弹幕单段触及上限时提示内容不完整，继续读取其余分段。限制超长 XML 弹幕，保留后续有效条目。
- 设置内可查看第三方授权和对应源码。补充文件级声明，校验 Rust 离线依赖的文件路径和内容，清理发布归档的本机身份信息。

## 1.7.1 更新记录（构建 21）

- **播放与渲染稳定性修复**：
  - 修复 `RangeStreamRegistry` 在 `stream_cb` `cancel_fn` 与 `close_fn` 并发触发时的潜在悬空指针竞态，改用带锁强引用句柄表安全派发。
  - 修复关闭播放器时 `MPVMetalHostNSView`（`NSView`）可能经 MoltenVK `MVKBlockObserver` 在后台线程析构的风险，确保视图与 Metal 层均在 `mpv_terminate_destroy` 完成后回到主线程释放。
  - 修复命中预加载种子后 13 秒以上首次网络读取误报超时的边界；修复刚开播时首次字幕防遮挡上移丢失的问题；修复片尾重播定位期间结束控制栏残留重叠、系统媒体键未取消自动连播倒计时以及字幕语言评分的子串误判（如 `"Description"` / `"Dutch"` / `"Bengali"`）。
- **网络、弹幕与安全加固**：
  - 扩展私网/回环识别以覆盖 `inet_aton` 非规范 IPv4（如 `127.1`、`0177.0.0.1`、`0x7f.0.0.1`），并在 `yt-dlp` 解析结果与 Emby 绝对流/字幕地址上补齐公网→内网 SSRF 边界校验。
  - 修复 B 站 WBI 签名对含 `:`、`/`、`;`、`+`、`,` 等字符片名（如 `Re:Zero`、`Fate/stay night`、`Steins;Gate`）的 RFC 3986 编码偏差；弹幕请求改为临时会话（不落盘 Cookie/缓存），限制分段 protobuf 与腾讯弹幕流式解码峰值内存，容错跳过弹弹play JSON 单条坏记录。
  - `EmbyClient.requestJSON` 接入响应体体积上限，海报与同源外挂字幕 URL 移除冗余 `?api_key=`（改由请求头鉴权）；修复 `yt-dlp` 超时/取消时孙进程占用管道导致挂起及缓存多持有 30 秒问题；完善钥匙串旧条目按需清理与只读校验。
- **页面体验与离线构建兼容**：
  - 修复详情页选集重试竞态/切季失败残留旧季剧集、搜索页部分分区失败告警被吞与切换范围闪现空状态、片库页取消任务未复位加载态且缺重试按钮、设置页同步 IPC/文件系统探测与浅色悬停边框问题。
  - 修复 `Package.swift` 默认路径、`bundle_app.sh --dev-linked` 软链、Apple 系统 Python 3.9 离线解包、`rustup` 路径保留、`--prepare` 输出流分离、`--offline` 严格离线模式，并同步 7 份 Rust 标准库许可至 `rustc 1.101.0` 对应版本。

## 1.7.0 更新记录（构建 20）

- **全量官方源码自编译精简播放引擎**：完全替代原 MPVKit 预编译 XCFramework，由 `Scripts/build_libmpv_from_source.py` 依据 26 份 SHA-256 固定官方源码包 + `libdovi` 锁定离线 Rust 依赖归档在隔离环境中离线编译为单个 `arm64` macOS 14+ `libmpv.2.dylib`（`mpv 0.42.0`、`FFmpeg n9.1`、`libplacebo 7.387.0`、`MoltenVK 1.4.2`、`glslang 16.2.0`、`libdovi 3.3.2`、`dav1d 1.5.3`、`libass 0.17.5`、`GnuTLS 3.8.11`）。
- **依赖大幅精简**：移除 Lumino 未使用的 `uavs3d`、`LuaJIT`、`libbluray`、`OpenSSL`、`shaderc` 与 `abseil`，完整保留全部硬件解码、HDR10 / 杜比视界线性 EDR、Anime4K / CAS、ASS 字幕与 TLS 功能，零 Homebrew 运行依赖。
- **源码级 MoltenVK 缩放集成**：将原二进制 `ld -r -alias` 适配替换为公开源码补丁 `Scripts/patches/mpv-moltenvk-context.patch`，直接集成至 `mpv` 上下文实现。
- **完整 GPLv3 对应源码归档**：同步产出 `Lumino-1.7.0-Corresponding-Source.tar.gz`（含全部上游源码包、Rust 离线依赖包、补丁、构建证据与离线重建脚本），支持独立 DMG 公开分发。
- **细节加固**：未核验的残缺/高版本旧备份在隔离时保留原件（`store.unverified-backup.*`）供排查；移除弹幕解码中的强制解包。

## 1.6.2 更新记录（构建 19）

- 修复片尾重播卡在第 0 秒或定位超时的问题。重试同一视频会保留已导入的弹幕。直播重连时保留连接状态提示。
- 修复旧备份的钥匙串条目失效导致正常配置无法加载的问题。恢复配置时仍核验凭证，保留原有配置格式和历史。
- 收藏页可查看合集，修复合集翻页取消后的加载状态。主界面和侧栏跟随系统的「降低透明度」设置。
- 改进带字幕组标签、四位集数和发行组后缀的文件名识别。大弹幕文件达到容量限制时保留已解析的内容并提示。
- 支持更多内网地址的同主机 HTTP 跨端口跳转。加强网页探测、代理和自建弹幕接口的请求检查。

## 1.6.1 更新记录（构建 18）

- 快进失败后手动重试会回到目标时间，并保留暂停状态。直播正常结束后可以重新连接。保留原有 HDR、SDR 映射和四种画质模式。
- 改进字幕组文件名的片名和集号识别。滚动和固定弹幕会互相避让。首次联网匹配前可选择仅使用本地弹幕。
- 更换账号后，失去关联的观看进度移至历史页的「查看已归档」。清空当前列表只影响确认时列出的记录。修复钥匙串模式下配置缺少数据区时的恢复问题。
- 首页和详情页显示加载失败的栏目，支持重试。合集支持继续加载，片库和搜索加入普通视频。播放控制栏响应降低透明度设置。
- 完善系统代理例外和内网地址识别。新增 HTTP 风险确认，隔离网页解析器的用户配置，限制分段弹幕和解析器输出的大小。

## 1.6.0 更新记录（构建 17）

- 真人增强保留 HDR 高光与宽色域颜色。识别裁边的宽银幕 4K 片源，跳过多余的锐化或超分处理。保留原有 Display P3 线性 EDR、实时亮度适配和 SDR 映射。
- 打开多个本地视频可按传入顺序切换和接播。新增全屏隐藏光标、系统媒体控制和倍速记忆开关。原有配置默认记忆倍速，关闭后每次进入播放器从 1 倍开始。
- Emby / Jellyfin 上报播放方式和会话编号。加强网络定位恢复，重试期间保留最后确认的进度。修正选集搜索、收藏分页、片库跳转及服务器线路编辑。
- 修正字幕组文件名的集号和片名识别，限制弹幕解压体积，支持管理正则屏蔽规则。清空历史和删除服务器需要确认，剪贴板只在主动粘贴时读取。
- 默认生成内置播放库的本机应用。仅在调试时使用 `--dev-linked`，该模式依赖构建目录。

## 本地从源码构建

需要 Apple Silicon Mac、macOS 14 或更高版本、Xcode Command Line Tools（Swift 5.10+）、Python 3，以及编译期构建工具（仅用于编译阶段，成品应用不依赖 Homebrew）：

```sh
brew install meson ninja pkgconf nasm autoconf automake cmake rust cargo-c
```

在项目根目录执行以下命令。首次运行会按 `Scripts/source-deps.json` 下载并校验全部 26 份官方上游源码包，在 `.build/source-build` 离线编译全部静态库并链接 `.build/source-mpv-arm64/libmpv.2.dylib`，随后打包独立应用：

```sh
unset LUMINO_MPV_DIR LUMINO_INCLUDE_DIR LUMINO_LINK_DIR
CODESIGN_IDENTITY=- bash Scripts/bundle_app.sh --standalone "$PWD/.build/local/Lumino.app"
```

如需从 Release 随附的 `Lumino-<版本>-Corresponding-Source.tar.gz` **完全离线重建**：

```sh
mkdir -p LuminoMac/.build/source-build/tarballs
cp upstream-sources/* LuminoMac/.build/source-build/tarballs/
cd LuminoMac
python3 Scripts/build_libmpv_from_source.py --offline
CODESIGN_IDENTITY=- bash Scripts/bundle_app.sh --standalone "$PWD/.build/local/Lumino.app"
```

生成的 `.build/local/Lumino.app` 使用本地临时签名。发布时请查看[发布检查](docs/RELEASING.md)，安装镜像与完整对应源码应成对提供。也可使用 `Scripts/package_dmg.sh` 生成压缩 DMG，或使用 `python3 Scripts/build_libmpv_from_source.py --archive-only --archive-source <out.tar.gz>` 打包完整对应源码归档。

## 使用与隐私

可从侧栏添加自己的媒体库，或打开文件和网络链接。部分网页解析会调用本机另行安装的 [yt-dlp](https://github.com/yt-dlp/yt-dlp)，直链和本地播放不要求安装它。只访问有权使用的内容。

**弹幕与第三方服务**

首次使用联网匹配时，播放器会询问是否允许发送片名、集号或手动输入的搜索词。升级后也会询问。在选择前不会自动搜索。可以随时在「设置」的弹幕联网选项或播放器弹幕面板切换。选择「仅本地」后可以继续导入 XML 和 JSON，已发送的请求无法撤回。

联网时，内置源按开关查询哔哩哔哩和腾讯视频。选择弹弹play 兼容接口时，请求发往所填地址。播放匹配结果或手动解析 B 站链接会查询对应视频、分集与弹幕标识。服务提供方还可以看到请求的 IP 地址等连接信息。请遵守所选服务的使用条款。相关接口可能变化、限流或仅返回部分数据，显示数量只代表本次取得的内容。分段汇总、XML 和弹弹play 格式 JSON 每次最多保留 15 万条或 24 MiB 文本及标识，达到限制时会提示。自建接口请填写 HTTP 或 HTTPS 基础地址，可含子路径，不能包含账号、密码、查询参数或锚点。

**本地数据与连接**

配置与历史保存在 `~/Library/Application Support/Lumino/store.json`。请勿公开此文件、带签名的播放地址、完整日志或未打码截图。联网功能可能向所选媒体服务器、弹幕服务或解析服务发送请求。优先使用 HTTPS 和有效证书。

默认沿用明文凭证格式，主文件与备份都需要妥善保管。设置中可将服务器令牌与弹弹play AppSecret 迁入本机登录钥匙串。迁移会更新主配置与备份，历史故障副本不受影响。开启后请妥善保管钥匙串，单独复制 JSON 无法迁移登录状态。临时签名变化时系统可能再次要求授权。要使用旧版或迁到其他机器，请先在可访问钥匙串时关闭该选项，并妥善保护恢复为明文的文件。媒体地址、观看历史及其他偏好仍保存在本地配置中。

历史页显示当前账号和本地记录，切换服务器可以查看其他已连接账号。移除服务器或换成另一账号后，未关联的历史保留在本机归档，不可直接播放。归档仍可由同一 macOS 用户查看。播放进度按账号及本地视频分别保留最近 120 项。

Emby 优先直放，接受服务器已提供的播放地址。客户端不会在弱网时主动请求降码率转码。添加或修改 HTTP 主地址和备用地址、使用未加密的自定义弹幕接口时，请留意明文传输警告。已连接的媒体服务器继续沿用原有线路。网页解析器使用独立参数，忽略用户的 yt-dlp 配置，依赖外部 Cookie 或自定义解析设置的链接可能无法播放。

Emby 默认直连，可为非局域网服务器启用系统 HTTP 代理。仅有 SOCKS 端口时需要提供 HTTP 或混合端口。自动回落仅针对播放连接。显式代理选择会跳过常见局域网地址、系统例外列表和 NO_PROXY 匹配项，未实现完整 PAC 脚本解析。只有可信的备用线路才应使用同一登录令牌。播放标题会在系统“正在播放”中显示。

## 检查与协作

```sh
bash Scripts/check.sh
bash Scripts/check.sh --network
bash Scripts/check.sh --render
```

网络检查使用本机回环服务。装有 ffmpeg 时，渲染检查也会启用回环服务验证选集和接播。音视频检查需要相应的本地环境，详见 [贡献说明](CONTRIBUTING.md)。另见[安全报告](SECURITY.md)和[发布检查](docs/RELEASING.md)。

## 授权

Copyright © 2026 Lumino contributors

Lumino 原创代码、补丁、脚本、测试和文档按 **GNU General Public License 第 3 版或由你选择的任何以后版本**（`GPL-3.0-or-later`）提供。你可以依此再分发和修改。本软件不提供任何担保，包括适销性或特定用途适用性的默示担保。详见 [LICENSE](LICENSE)。

Lumino is free software. You may redistribute it and/or modify it under the terms of the GNU General Public License as published by the Free Software Foundation, either version 3 of the License, or (at your option) any later version. Lumino comes WITHOUT ANY WARRANTY, including the implied warranties of MERCHANTABILITY or FITNESS FOR A PARTICULAR PURPOSE.

第三方作品、上游源码包及许可文件保留各自条款。详见[第三方声明](THIRD_PARTY_NOTICES.md)、[依赖审计](docs/DEPENDENCY_AUDIT.md)、[构建证据](docs/BUILD_EVIDENCE.md)和[原文索引](docs/LICENSE_INDEX.md)。
