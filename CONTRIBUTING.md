# 参与 Lumino

欢迎提交可复现的问题和小范围修复。注明 macOS 版本、芯片、播放方式、是否 HDR、操作步骤、预期与实际结果。请使用可公开的样例并先阅读[安全说明](SECURITY.md)。

- 维持 macOS 14+、Apple Silicon、SwiftPM 和 Command Line Tools 构建。配置模型变化须兼容旧版 store.json，避免丢失用户数据。
- 按 [README](README.md) 本地构建，运行 `bash Scripts/check.sh`。网络路径变化另跑 `bash Scripts/check.sh --network`，需允许本机回环连接，装有 ffmpeg 时可覆盖更多视频场景。渲染变化在可用图形会话执行 `bash Scripts/check.sh --render`，检查 SDR、HDR、快进、窗口缩放和退出。说明实际测试范围。
- 新增依赖应说明版本、来源、散列、许可、修改与传递依赖。更新 [第三方声明](THIRD_PARTY_NOTICES.md)、[许可索引](docs/LICENSE_INDEX.md) 和 [发布清单](Scripts/source-files.txt)。不提交编译产物、真实设置或未获许可的素材。
- 提交前确认有权按 GPL-3.0-or-later 提供自己的贡献。修改单独授权的文件时遵循该文件的许可并保留原声明。请勿夹带与这些条款冲突的代码。
