# Lumino for macOS

为 Apple Silicon 设计的原生视频播放器。支持 Emby / Jellyfin、打开本地视频、网络直链和直播流。播放界面支持字幕、弹幕、HDR、Anime4K 与真人视频锐化。使用 SwiftUI、AppKit、SwiftPM 和 libmpv。

**本仓库提供源码。** 构建脚本从公开的 MPVKit 系列仓库下载预编译组件。仓库不附播放库、应用安装包、媒体、账户或服务器。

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

## 1.5.1 更新记录（构建 16）

- 修复快进到片尾时可能漏掉或重复触发下一集的问题。分段读取失败后重试目标位置，定位期间暂停低速代理切换。
- 预加载按约 10 秒码率估算，正式接播前核对文件大小与强 ETag。下一集已有较远续播点时只预取 1 MiB 文件头。服务器无法证明文件版本一致时重新读取。
- 补全长剧分页和旧版服务器的播放信息回退。修正倍速与弹幕时钟同步、暂停后重新显示弹幕、迟到的搜索和详情请求覆盖新状态等问题。
- 首页分批加载片库，合并相同图片请求，限制并发数和单张下载大小。更换账号后隔离观看历史，配置缺少数据区时优先保护原件。

## 本地构建

需要 Apple Silicon Mac、macOS 14 或更高版本、带 Swift 5.10 或更新工具链的 Xcode Command Line Tools、Python 3 和可访问 GitHub Releases 的网络。Lumino 本身使用命令行工具构建。上游组件从源码重建可能需要其他工具。

在项目根目录执行以下命令。第一次运行会校验 29 个下载包并在 `.build` 下合成播放库。

```sh
unset LUMINO_MPV_DIR LUMINO_INCLUDE_DIR LUMINO_LINK_DIR
CODESIGN_IDENTITY=- bash Scripts/bundle_app.sh --standalone "$PWD/.build/local/Lumino.app"
```

生成的 `.build/local/Lumino.app` 使用本地临时签名。重复执行会替换该位置的同名 Lumino。单独准备依赖可用 `python3 Scripts/bundle_dylibs.py --prepare`。更换依赖或验证来源时，请使用新的源码目录和空构建缓存。

## 使用与隐私

可从侧栏添加自己的媒体库，或打开文件和网络链接。部分网页解析会调用本机另行安装的 [yt-dlp](https://github.com/yt-dlp/yt-dlp)，直链和本地播放不要求安装它。只访问有权使用的内容。

**弹幕与第三方服务**

首次使用联网匹配时，播放器会询问是否允许发送片名、集号或手动输入的搜索词。升级后也会询问。在选择前不会自动搜索。可以随时在「设置」的弹幕联网选项或播放器弹幕面板切换。选择「仅本地」后可以继续导入 XML 和 JSON，已发送的请求无法撤回。

联网时，内置源按开关查询哔哩哔哩和腾讯视频。选择弹弹play 兼容接口时，请求发往所填地址。播放匹配结果或手动解析 B 站链接会查询对应视频、分集与弹幕标识。服务提供方还可以看到请求的 IP 地址等连接信息。请遵守所选服务的使用条款。相关接口可能变化、限流或仅返回部分数据，显示数量只代表本次取得的内容。分段汇总最多保留 15 万条或 24 MiB 文本及标识，达到限制时会提示。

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

Lumino 原创代码、适配逻辑、脚本、测试和文档按 **GNU General Public License 第 3 版或由你选择的任何以后版本**（`GPL-3.0-or-later`）提供。你可以依此再分发和修改。本软件不提供任何担保，包括适销性或特定用途适用性的默示担保。详见 [LICENSE](LICENSE)。

Lumino is free software. You may redistribute it and/or modify it under the terms of the GNU General Public License as published by the Free Software Foundation, either version 3 of the License, or (at your option) any later version. Lumino comes WITHOUT ANY WARRANTY, including the implied warranties of MERCHANTABILITY or FITNESS FOR A PARTICULAR PURPOSE.

第三方作品、引用的上游接口及许可文件保留各自条款。详见[第三方声明](THIRD_PARTY_NOTICES.md)、[29 项审计](docs/DEPENDENCY_AUDIT.md)和[原文索引](docs/LICENSE_INDEX.md)。提供源码不代表预编译 App 或 DMG 已完成分发合规检查。
