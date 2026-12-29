<div align="center">
  <img src="docs/assets/icon.png" width="88" height="88" alt="Lumino 图标">
  <h1>Lumino</h1>
  <p><strong>Mac 上的开源 4K HDR 播放器</strong></p>
  <p>Emby · Jellyfin · 本地视频 · 网络直链 · 直播流</p>
  <p>
    <a href="https://github.com/Mashiro-Rm202/LuminoMac/releases/latest"><strong>下载 DMG</strong></a> · <a href="https://mashiro-rm202.github.io/LuminoMac/">官网</a> · <a href="docs/GUIDE.md">使用指南</a> · <a href="https://github.com/Mashiro-Rm202/LuminoMac/releases">更新记录</a>
  </p>
  <p><img src="docs/assets/status.svg" width="328" alt="v1.7.2 · macOS 14+ · Apple Silicon · GPL-3.0-or-later"></p>
</div>

[![Lumino 播放窗口](docs/assets/player.webp)](docs/assets/player.webp)

## 安装

从 [GitHub Releases](https://github.com/Mashiro-Rm202/LuminoMac/releases/latest) 下载以 `-arm64.dmg` 结尾的文件。打开后，把 **Lumino** 拖进「应用程序」。播放引擎已内置，无需安装 Homebrew。

当前版本尚未经过 Apple 公证。第一次打开时如果遇到提示，见[安装说明](docs/GUIDE.md#首次打开)。

## 开始播放

- **本地视频**　把文件拖进窗口，或按 <kbd>⌘ O</kbd> 选择文件。一次打开多个视频，会按顺序播放。
- **Emby 和 Jellyfin**　在侧栏的「媒体源」添加服务器。以后从首页的「继续观看」就能接着看。
- **直播和直链**　按 <kbd>⌘ ⇧ O</kbd> 粘贴地址。部分网页视频需要另装 [yt-dlp](https://github.com/yt-dlp/yt-dlp)。

[![媒体库里的精选推荐和继续观看](docs/assets/library.webp)](docs/assets/library.webp)

## 播放时

- **选集**　按 <kbd>E</kbd> 打开剧集列表或本地播放列表。看 Emby 或 Jellyfin 剧集时，可以分别开启自动连播和片尾预加载。
- **画质**　支持 HDR10、HLG 和杜比视界片源。看动画可选 Anime4K 超分，实拍影片可选 CAS 锐化。
- **字幕**　按首选语言自动选轨。调出控制栏时，字幕可以跟着上移。
- **弹幕**　支持 B 站、腾讯视频和弹弹play 兼容接口。选择「仅本地」也能导入 XML 或 JSON 文件。

<p align="center">
  <a href="docs/assets/queue.webp"><img src="docs/assets/queue.webp" width="49%" alt="播放列表"></a>
  <a href="docs/assets/danmaku.webp"><img src="docs/assets/danmaku.webp" width="49%" alt="弹幕设置"></a>
</p>

<details>
<summary><strong>播放快捷键</strong></summary>

- <kbd>空格</kbd> 暂停或继续，<kbd>F</kbd> 切换全屏，<kbd>M</kbd> 静音。
- <kbd>←</kbd> / <kbd>→</kbd> 前后跳 5 秒，按住 <kbd>Shift</kbd> 跳 30 秒。播放栏的按钮每次跳 10 秒。
- <kbd>↑</kbd> / <kbd>↓</kbd> 调节音量，每次 5%。
- <kbd>E</kbd> 打开选集，<kbd>D</kbd> 开关弹幕。
- 开启「倍速快捷键」后，<kbd>A</kbd> 减慢 0.1 倍，<kbd>D</kbd> 加快 0.1 倍，<kbd>S</kbd> 在原速和上次倍速之间切换。此时 D 不再控制弹幕。

</details>

<details>
<summary><strong>播放引擎与源码构建</strong></summary>

Lumino 使用 SwiftUI 和 AppKit，播放引擎由 libmpv、FFmpeg 和 libplacebo 等组件编译而成。视频通过 VideoToolbox 硬解，HDR 画面经 Metal 输出到支持 EDR 的显示器。普通显示器上自动映射到 SDR。

[本地构建与离线重建](docs/GUIDE.md#本地从源码构建) · [依赖清单](docs/DEPENDENCY_AUDIT.md) · [构建记录](docs/BUILD_EVIDENCE.md)

</details>

## 开源与贡献

Lumino 采用 [GPL-3.0-or-later](LICENSE)，使用 FFmpeg（LGPL-3.0-or-later）。在[对应版本的发布页](https://github.com/Mashiro-Rm202/LuminoMac/releases)下载文件名带 `Corresponding-Source` 的归档，里面有完整源码、依赖、补丁和构建脚本。

[参与贡献](CONTRIBUTING.md) · [隐私说明](docs/GUIDE.md#使用与隐私) · [安全反馈](SECURITY.md) · [第三方许可](THIRD_PARTY_NOTICES.md) · [图片来源](docs/CREDITS.md)
