# 发布检查

## 仅提供源码

1. 核实原创部分的授权权利和每份外部材料的来源，保留 GPL-3.0-or-later 声明、完整 `LICENSE`、第三方原文、补丁与着色器文件头。核对[依赖审计](DEPENDENCY_AUDIT.md)和[源码清单](../Scripts/source-deps.json)。
2. 检查本次要公开的所有文件、提交作者和邮箱、消息、引用、历史路径及内容。公开仓库与本地开发仓库分离，仅同步经 `Scripts/source_release.py` 导出的审核白名单文件。
3. 从项目根目录执行 `python3 Scripts/source_release.py ../Lumino-source-clean`。脚本逐项复制[允许清单](../Scripts/source-files.txt)，校验 `LICENSES/` 全部文本 SHA-256，拒绝符号链接，不复制扩展属性或构建缓存。

## App / DMG 与完整对应源码发布

**当前状态（v1.7.0 起）：已满足 GPL-3.0-or-later / LGPL 对应源码合规条件，可公开分发独立 DMG 与完整对应源码归档。**

- [x] 所有 26 个上游源码包与 `libdovi` Rust 离线 crate 闭包均固定精确版本/提交与 SHA-256（`Scripts/source-deps.json` + `libdovi-3.3.2-vendor.tar.gz`），不再引入任何第三方预编译播放库；已移除 `uavs3d`、`LuaJIT`、`libbluray`、`OpenSSL`、`shaderc`、`abseil`。
- [x] 在隔离前缀中全量从源码编译并链接单一 `libmpv.2.dylib`，保存完整构建脚本、源码补丁、生成 `config.h`、链接映射（已脱敏构建机路径）、工具版本与产物 SHA-256（详见[构建证据](BUILD_EVIDENCE.md)）。
- [x] 通过 `python3 Scripts/build_libmpv_from_source.py --archive-only --archive-source <out.tar.gz>` 生成完整对应源码包 `Lumino-<version>-Corresponding-Source.tar.gz`（含干净的 `LuminoMac/`、全部 26 份上游源码包、`libdovi-3.3.2-vendor.tar.gz`、`build-evidence/` 与离线重建指南），与 DMG 同页发布于 GitHub Release，提供同等免费下载访问。
- [x] 应用包 `Contents/Resources/Legal/` 随附完整 `LICENSE`、`THIRD_PARTY_NOTICES.md`、`LICENSES/`、`Scripts/source-deps.json`、源码补丁与全部 `docs/`；DMG 内 `安装说明.txt` 与 Release 页面清晰标明对应源码下载地址及无担保声明。
- [x] 最终成品通过 `arm64`、`minos 14.0`、`otool -L`（零 `/opt/homebrew` / 零 `libhvf.dylib`）、`codesign --verify --deep --strict` 以及基础、回环网络、真实 Metal HDR10 渲染三套回归检查。
- [ ] **签名与公证说明（个人开源发布策略）**：当前 GitHub Release 的 DMG 采用本地临时自签名（`CODESIGN_IDENTITY=-`），未购买 Apple Developer ID 证书与 Apple 公证。首次打开需由用户在核对 SHA-256 后手动放行（详见 `README.md` 与 DMG 内 `安装说明.txt`）。若未来启用 Developer ID 签名与公证，设置 `CODESIGN_IDENTITY` 与 `NOTARY_PROFILE` 环境变量即可由 `Scripts/package_dmg.sh` 自动完成。

这是工程检查表。若未来涉及商业化、App Store 或特定法域的编解码专利合规要求，须另行评估。
