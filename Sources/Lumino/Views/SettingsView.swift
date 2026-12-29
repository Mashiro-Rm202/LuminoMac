import SwiftUI

struct SettingsView: View {
    @EnvironmentObject private var store: AppStore
    @Environment(\.luminoPalette) private var palette

    @State private var cacheSizeText: String = "计算中..."
    @State private var isClearingCache: Bool = false
    @State private var detectedHTTPProxy: String? = nil
    @State private var shaderReady: Bool = false
    @State private var confirmCredentialChange = false
    @State private var newBlacklistKeyword: String = ""
    @State private var newRegex = ""
    @State private var regexError: String?
    @State private var saveTask: Task<Void, Never>?

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 22) {
                VStack(alignment: .leading, spacing: 3) {
                    Text("设置")
                        .font(.system(size: 24, weight: .bold))
                        .foregroundStyle(palette.foreground)
                    Text("个性化你的外观、播放性能与弹幕偏好")
                        .font(.system(size: 12.5))
                        .foregroundStyle(palette.secondaryText)
                }

                // Appearance section
                settingsCard(title: "外观与视觉", icon: "paintpalette") {
                    HStack {
                        VStack(alignment: .leading, spacing: 2) {
                            Text("界面主题")
                                .font(.system(size: 13.5, weight: .semibold))
                            Text("影院炭黑与纯白浅色双主题，搭配 macOS 原生侧栏毛玻璃")
                                .font(.system(size: 12))
                                .foregroundStyle(palette.secondaryText)
                        }
                        Spacer()
                        Picker("", selection: $store.preferences.themeMode) {
                            ForEach(ThemeMode.allCases) { mode in
                                Text(mode.label).tag(mode)
                            }
                        }
                        .pickerStyle(.segmented)
                        .frame(width: 220)
                    }

                    Divider().overlay(palette.border)

                    Toggle(isOn: $store.preferences.reduceTransparency) {
                        VStack(alignment: .leading, spacing: 2) {
                            Text("减少透明与毛玻璃模糊")
                                .font(.system(size: 13.5, weight: .semibold))
                            Text("更省电，适合需要极致续航的场景")
                                .font(.system(size: 12))
                                .foregroundStyle(palette.secondaryText)
                        }
                    }
                    .toggleStyle(.switch)
                    .tint(palette.success)
                }

                // Playback & Anime4K section
                settingsCard(title: "播放引擎与超分辨率", icon: "play.circle") {
                    Toggle(isOn: $store.preferences.hardwareDecoding) {
                        VStack(alignment: .leading, spacing: 2) {
                            Text("Apple Silicon VideoToolbox 硬件解码")
                                .font(.system(size: 13.5, weight: .semibold))
                            Text("强烈建议保持开启，大幅降低 CPU 占用与发热")
                                .font(.system(size: 12))
                                .foregroundStyle(palette.secondaryText)
                        }
                    }
                    .toggleStyle(.switch)
                    .tint(palette.success)

                    Divider().overlay(palette.border)

                    Toggle(isOn: $store.preferences.enableHDRNativeOutput) {
                        VStack(alignment: .leading, spacing: 2) {
                            Text("HDR / 杜比视界原生 EDR 高亮直出 (Metal)")
                                .font(.system(size: 13.5, weight: .semibold))
                            Text("SDR 片源保持原色零开销；HDR10 / HLG / 杜比视界自动切换 16-bit Display P3 线性 EDR 实时跟随屏幕亮度余量点亮高光，关闭则转为 SDR 映射（下次开播生效）")
                                .font(.system(size: 12))
                                .foregroundStyle(palette.secondaryText)
                        }
                    }
                    .toggleStyle(.switch)
                    .tint(palette.success)

                    Divider().overlay(palette.border)

                    HStack {
                        VStack(alignment: .leading, spacing: 2) {
                            Text("默认实时超分辨率预设")
                                .font(.system(size: 13.5, weight: .semibold))
                            Text("真人实拍推荐「真人高清增强 (CAS)」；二次元番剧推荐 Anime4K 预设")
                                .font(.system(size: 12))
                                .foregroundStyle(palette.secondaryText)
                        }
                        Spacer()
                        Picker("", selection: $store.preferences.anime4KMode) {
                            ForEach(Anime4KMode.allCases) { mode in
                                Text(mode.title).tag(mode)
                            }
                        }
                        .labelsHidden()
                        .frame(width: 205)
                    }

                    Divider().overlay(palette.border)

                    Toggle(isOn: $store.preferences.autoSelectSubtitle) {
                        VStack(alignment: .leading, spacing: 2) {
                            Text("播放时自动开启字幕")
                                .font(.system(size: 13.5, weight: .semibold))
                            Text("开播自动匹配内嵌与外挂字幕，免去每次手动选择")
                                .font(.system(size: 12))
                                .foregroundStyle(palette.secondaryText)
                        }
                    }
                    .toggleStyle(.switch)
                    .tint(palette.success)

                    if store.preferences.autoSelectSubtitle {
                        HStack {
                            VStack(alignment: .leading, spacing: 2) {
                                Text("首选字幕语言")
                                    .font(.system(size: 13.5, weight: .semibold))
                                Text("存在多条字幕轨时按此偏好智能匹配")
                                    .font(.system(size: 12))
                                    .foregroundStyle(palette.secondaryText)
                            }
                            Spacer()
                            Picker("", selection: $store.preferences.preferredSubtitleLanguage) {
                                ForEach(SubtitleLanguagePreference.allCases) { pref in
                                    Text(pref.title).tag(pref)
                                }
                            }
                            .labelsHidden()
                            .frame(width: 170)
                        }
                    }

                    Divider().overlay(palette.border)

                    HStack {
                        VStack(alignment: .leading, spacing: 2) {
                            Text("字幕字体")
                                .font(.system(size: 13.5, weight: .semibold))
                            Text("支持本机所有系统字体与自行安装的字体")
                                .font(.system(size: 12))
                                .foregroundStyle(palette.secondaryText)
                        }
                        Spacer()
                        Picker("", selection: $store.preferences.subtitleFontName) {
                            ForEach(FontCatalog.availableOptions) { opt in
                                Text(opt.displayName).tag(opt.familyName)
                            }
                        }
                        .labelsHidden()
                        .frame(width: 220)
                    }

                    HStack {
                        VStack(alignment: .leading, spacing: 2) {
                            Text("字幕默认字号")
                                .font(.system(size: 13.5, weight: .semibold))
                            Text("当前：\(Int(store.preferences.subtitleFontSize))（标准推荐 42–50）")
                                .font(.system(size: 12))
                                .foregroundStyle(palette.secondaryText)
                        }
                        Spacer()
                        Slider(value: $store.preferences.subtitleFontSize, in: 24...72, step: 1)
                            .frame(width: 180)
                    }

                    Toggle(isOn: $store.preferences.overrideASSSubtitleFont) {
                        VStack(alignment: .leading, spacing: 2) {
                            Text("强制覆盖 ASS 特效字幕字体")
                                .font(.system(size: 13.5, weight: .semibold))
                            Text("开启后连内嵌 ASS 字幕也会强制使用上方所选字体；关闭则保留字幕组原有特效")
                                .font(.system(size: 12))
                                .foregroundStyle(palette.secondaryText)
                        }
                    }
                    .toggleStyle(.switch)
                    .tint(palette.success)

                    // Live subtitle font preview banner
                    HStack {
                        Spacer()
                        Text("字幕字体预览 · The quick brown fox 123")
                            .font(FontCatalog.swiftUIFont(
                                familyName: store.preferences.subtitleFontName,
                                size: 17,
                                weight: .medium
                            ))
                            .foregroundStyle(.white)
                            .shadow(color: .black.opacity(0.85), radius: 2, x: 1, y: 1)
                        Spacer()
                    }
                    .padding(.vertical, 10)
                    .background(Color.black.opacity(0.75), in: RoundedRectangle(cornerRadius: 10, style: .continuous))

                    Divider().overlay(palette.border)

                    Toggle(isOn: $store.preferences.liftSubtitleForHUD) {
                        VStack(alignment: .leading, spacing: 2) {
                            Text("控制栏显现时字幕平滑上移")
                                .font(.system(size: 13.5, weight: .semibold))
                            Text("底部进度条弹出时自动轻盈抬升字幕，避免遮挡台词")
                                .font(.system(size: 12))
                                .foregroundStyle(palette.secondaryText)
                        }
                    }
                    .toggleStyle(.switch)
                    .tint(palette.success)

                    Divider().overlay(palette.border)

                    Toggle(isOn: $store.preferences.autoPlayNextEpisode) {
                        VStack(alignment: .leading, spacing: 2) {
                            Text("剧集播完后自动连播下一集")
                                .font(.system(size: 13.5, weight: .semibold))
                            Text(store.preferences.prefetchNextEpisode ? "预加载开启时自动接播，可在片尾取消" : "结束时弹出 5 秒倒计时提示，可随时取消")
                                .font(.system(size: 12))
                                .foregroundStyle(palette.secondaryText)
                        }
                    }
                    .toggleStyle(.switch)
                    .tint(palette.success)

                    Divider().overlay(palette.border)
                    Toggle(isOn: $store.preferences.prefetchNextEpisode) {
                        VStack(alignment: .leading, spacing: 2) {
                            Text("片尾预加载下一集")
                            Text("最后 30 秒预取下一集开头约 10 秒，最多 64 MiB。开启自动连播时，片尾直接切集。")
                                .font(.system(size: 12)).foregroundStyle(palette.secondaryText)
                        }
                    }
                    .toggleStyle(.switch).tint(palette.success)

                    Divider().overlay(palette.border)
                    Toggle("跨视频记住倍速", isOn: $store.preferences.rememberSpeed)
                        .toggleStyle(.switch).tint(palette.success)
                    Text("关闭后，新打开的视频以原速播放，连续选集仍沿用本次倍速。")
                        .font(.caption).foregroundStyle(palette.secondaryText)
                    Divider().overlay(palette.border)
                    Toggle(isOn: $store.preferences.speedShortcuts) {
                        VStack(alignment: .leading, spacing: 2) {
                            Text("倍速快捷键")
                            Text("A 减速 · D 加速 · S 切换原速与上次倍速。开启后 D 不再切换弹幕。")
                                .font(.system(size: 12)).foregroundStyle(palette.secondaryText)
                        }
                    }
                    .toggleStyle(.switch).tint(palette.success)
                }

                // Danmaku section
                settingsCard(title: "弹幕引擎配置", icon: "captions.bubble") {
                    Toggle(isOn: $store.preferences.danmaku.enabled) {
                        VStack(alignment: .leading, spacing: 2) {
                            Text("默认启用弹幕")
                                .font(.system(size: 13.5, weight: .semibold))
                            Text("开播时自动按剧名与集数匹配并加载弹幕")
                                .font(.system(size: 12))
                                .foregroundStyle(palette.secondaryText)
                        }
                    }
                    .toggleStyle(.switch)
                    .tint(palette.success)

                    Divider().overlay(palette.border)

                    Text("联网匹配会把片名、集号或搜索词发给所选的第三方弹幕服务。仅本地模式仍可导入 XML 或 JSON。")
                        .font(.callout).foregroundStyle(palette.secondaryText)
                    Picker("弹幕联网", selection: $store.preferences.danmaku.onlineMatching) {
                        Text("使用前询问").tag(nil as Bool?)
                        Text("仅本地").tag(false as Bool?)
                        Text("允许联网匹配").tag(true as Bool?)
                    }
                    .pickerStyle(.segmented)

                    HStack {
                        VStack(alignment: .leading, spacing: 2) {
                            Text("弹幕获取模式")
                                .font(.system(size: 13.5, weight: .semibold))
                            Text("内置公开源开箱即用；也可切换为你自己的弹弹play 兼容接口")
                                .font(.system(size: 12))
                                .foregroundStyle(palette.secondaryText)
                        }
                        Spacer()
                        Picker("", selection: $store.preferences.danmaku.sourceMode) {
                            ForEach(DanmakuSourceMode.allCases) { mode in
                                Text(mode.title).tag(mode)
                            }
                        }
                        .labelsHidden()
                        .frame(width: 220)
                    }

                    if store.preferences.danmaku.sourceMode == .builtin {
                        HStack(spacing: 18) {
                            Toggle("B站公开源 (番剧/影视/视频)", isOn: $store.preferences.danmaku.enableBilibili)
                                .toggleStyle(.checkbox)
                            Toggle("腾讯视频公开源 (电视剧/电影/动漫)", isOn: $store.preferences.danmaku.enableTencent)
                                .toggleStyle(.checkbox)
                        }
                        .font(.system(size: 13))
                    } else {
                        VStack(alignment: .leading, spacing: 10) {
                            Text("弹弹play 兼容接口地址")
                                .font(.system(size: 12.5, weight: .semibold))
                                .foregroundStyle(palette.secondaryText)
                            if store.preferences.danmaku.needsOfficialCredentials {
                                Text("官方接口需要密钥，自建接口按服务端要求填写。")
                                    .font(.caption).foregroundStyle(palette.warning)
                            }
                            TextField("https://api.dandanplay.net 或自建服务地址", text: $store.preferences.danmaku.customApiURL)
                                .textFieldStyle(.roundedBorder)
                            if store.preferences.danmaku.validatedEndpointURL == nil {
                                Text("请填写有效的 HTTP 或 HTTPS 服务地址，不要包含账号、密码、查询参数或锚点。")
                                    .font(.caption).foregroundStyle(palette.warning)
                            } else if let host = store.preferences.danmaku.httpHost {
                                Toggle("此 HTTP 接口会明文传输搜索词和认证信息，仍允许连接", isOn: Binding(
                                    get: { store.preferences.danmaku.confirmedHTTPHost == host },
                                    set: { store.preferences.danmaku.confirmedHTTPHost = $0 ? host : nil }
                                )).toggleStyle(.checkbox).foregroundStyle(palette.warning)
                            }

                            HStack(spacing: 12) {
                                VStack(alignment: .leading, spacing: 4) {
                                    Text("AppId（官方必填）").font(.system(size: 11.5)).foregroundStyle(palette.secondaryText)
                                    TextField("官方开放平台 AppId", text: $store.preferences.danmaku.appId)
                                        .textFieldStyle(.roundedBorder)
                                }
                                VStack(alignment: .leading, spacing: 4) {
                                    Text("AppSecret（官方必填）").font(.system(size: 11.5)).foregroundStyle(palette.secondaryText)
                                    SecureField("官方开放平台 AppSecret", text: $store.preferences.danmaku.appSecret)
                                        .textFieldStyle(.roundedBorder)
                                }
                            }
                        }
                    }

                    Divider().overlay(palette.border)

                    // Danmaku font & weight selection
                    HStack {
                        VStack(alignment: .leading, spacing: 2) {
                            Text("弹幕字体")
                                .font(.system(size: 13.5, weight: .semibold))
                            Text("播放中也可在右侧弹幕面板实时切换")
                                .font(.system(size: 12))
                                .foregroundStyle(palette.secondaryText)
                        }
                        Spacer()
                        Picker("", selection: $store.preferences.danmaku.fontName) {
                            ForEach(FontCatalog.availableOptions) { opt in
                                Text(opt.displayName).tag(opt.familyName)
                            }
                        }
                        .labelsHidden()
                        .frame(width: 220)
                    }

                    HStack {
                        VStack(alignment: .leading, spacing: 2) {
                            Text("弹幕字重")
                                .font(.system(size: 13.5, weight: .semibold))
                            Text("调节弹幕线条粗细以提升明亮画面下的清晰度")
                                .font(.system(size: 12))
                                .foregroundStyle(palette.secondaryText)
                        }
                        Spacer()
                        Picker("", selection: $store.preferences.danmaku.fontWeight) {
                            ForEach(DanmakuFontWeight.allCases) { w in
                                Text(w.title).tag(w)
                            }
                        }
                        .pickerStyle(.segmented)
                        .frame(width: 220)
                    }

                    // Live danmaku font preview banner
                    HStack {
                        Spacer()
                        Text("前方高能！弹幕字体实时预览 2333")
                            .font(FontCatalog.swiftUIFont(
                                familyName: store.preferences.danmaku.fontName,
                                size: CGFloat(min(22, max(15, store.preferences.danmaku.fontSize * 0.8))),
                                weight: store.preferences.danmaku.fontWeight
                            ))
                            .foregroundStyle(.white.opacity(store.preferences.danmaku.opacity))
                            .shadow(color: .black.opacity(0.85), radius: 1.5, x: 1, y: 1)
                        Spacer()
                    }
                    .padding(.vertical, 10)
                    .background(Color.black.opacity(0.75), in: RoundedRectangle(cornerRadius: 10, style: .continuous))

                    Divider().overlay(palette.border)

                    // Keyword blacklist
                    VStack(alignment: .leading, spacing: 8) {
                        Text("弹幕正则屏蔽").font(.system(size: 13.5, weight: .semibold))
                        HStack {
                            TextField("最多 64 条，耗时过长的规则会跳过", text: $newRegex)
                                .textFieldStyle(.roundedBorder)
                                .onSubmit { addRegex() }
                            Button("添加规则") { addRegex() }
                                .buttonStyle(LuminoPrimaryButtonStyle(compact: true))
                        }
                        if let regexError { Text(regexError).font(.caption).foregroundStyle(palette.warning) }
                        if !store.preferences.danmaku.regexBlacklist.isEmpty {
                            Text("已保存的正则屏蔽规则").font(.subheadline)
                            ForEach(Array(store.preferences.danmaku.regexBlacklist.enumerated()), id: \.offset) { _, rule in
                                HStack {
                                    Text(rule).lineLimit(1)
                                    Spacer()
                                    Button("移除") { store.preferences.danmaku.regexBlacklist.removeAll { $0 == rule } }
                                }
                            }
                        }
                        Text("弹幕关键词屏蔽")
                            .font(.system(size: 13.5, weight: .semibold))
                        HStack(spacing: 8) {
                            TextField("输入要屏蔽的剧透词或关键词...", text: $newBlacklistKeyword)
                                .textFieldStyle(.roundedBorder)
                                .onSubmit { addKeyword() }
                            Button("添加") { addKeyword() }
                                .buttonStyle(LuminoPrimaryButtonStyle(compact: true))
                        }
                        if !store.preferences.danmaku.keywordBlacklist.isEmpty {
                            ScrollView(.horizontal, showsIndicators: false) {
                                HStack(spacing: 8) {
                                    ForEach(store.preferences.danmaku.keywordBlacklist, id: \.self) { kw in
                                        HStack(spacing: 5) {
                                            Text(kw).font(.system(size: 12))
                                            Button {
                                                store.preferences.danmaku.keywordBlacklist.removeAll { $0 == kw }
                                            } label: {
                                                Image(systemName: "xmark")
                                                    .font(.system(size: 9, weight: .bold))
                                            }
                                            .buttonStyle(.plain)
                                        }
                                        .padding(.horizontal, 10)
                                        .padding(.vertical, 5)
                                        .background(palette.surfaceSecondary, in: Capsule())
                                    }
                                }
                            }
                        }
                    }
                }

                // Network Proxy & Diagnostics
                settingsCard(title: "网络代理与诊断", icon: "network") {
                    Toggle(isOn: Binding(
                        get: { store.preferences.embyUseSystemProxy },
                        set: { enabled in
                            store.preferences.embyUseSystemProxy = enabled
                            if enabled {
                                store.preferences.embyAutoFallbackToSystemProxy = false
                            }
                            detectedHTTPProxy = SystemProxyDetector.mpvCompatibleHTTPProxy(SystemProxyDetector.currentProxyURL())
                        }
                    )) {
                        VStack(alignment: .leading, spacing: 2) {
                            Text("Emby 媒体与接口使用系统 HTTP 代理")
                                .font(.system(size: 13.5, weight: .semibold))
                            Text(
                                detectedHTTPProxy.map { "用于非局域网的视频、海报、字幕与接口请求（\(URL(string: $0)?.host ?? "已配置")）" }
                                ?? "未检测到兼容的 HTTP 代理，将使用直连。仅 SOCKS5 时请启用 HTTP 或混合端口"
                            )
                            .font(.system(size: 12))
                            .foregroundStyle(palette.secondaryText)
                        }
                    }
                    .toggleStyle(.switch)
                    .tint(palette.success)

                    Divider().overlay(palette.border)

                    Toggle(isOn: Binding(
                        get: {
                            store.preferences.embyUseSystemProxy
                                ? false
                                : store.preferences.embyAutoFallbackToSystemProxy
                        },
                        set: { enabled in
                            guard !store.preferences.embyUseSystemProxy else { return }
                            store.preferences.embyAutoFallbackToSystemProxy = enabled
                        }
                    )) {
                        VStack(alignment: .leading, spacing: 2) {
                            Text("直连失败或过慢时自动回落系统代理")
                                .font(.system(size: 13.5, weight: .semibold))
                            Text(
                                store.preferences.embyUseSystemProxy
                                ? "已开启「始终使用系统代理」，此项已自动关闭且不可更改"
                                : "默认优先直连省流量；遇到直连失败、10 秒无响应或持续低速缓冲时自动切换至系统代理重试"
                            )
                            .font(.system(size: 12))
                            .foregroundStyle(palette.secondaryText)
                        }
                    }
                    .toggleStyle(.switch)
                    .tint(palette.success)
                    .disabled(store.preferences.embyUseSystemProxy)
                    .opacity(store.preferences.embyUseSystemProxy ? 0.5 : 1.0)

                    Divider().overlay(palette.border)

                    HStack {
                        VStack(alignment: .leading, spacing: 2) {
                            Text("播放诊断日志")
                                .font(.system(size: 13.5, weight: .semibold))
                            Text("自动记录 libmpv / FFmpeg 加载错误（已脱敏，不含账号与 Token），上限 1 MB")
                                .font(.system(size: 12))
                                .foregroundStyle(palette.secondaryText)
                        }
                        Spacer()
                        Button("在访达中查看") {
                            PlaybackLogger.shared.openInFinder()
                        }
                        .buttonStyle(LuminoGlassButtonStyle(compact: true))
                    }
                }

                settingsCard(title: "登录凭证", icon: "key") {
                    Toggle("将服务器令牌与弹幕密钥存入钥匙串", isOn: Binding(
                        get: { store.protectsCredentials }, set: { _ in confirmCredentialChange = true }
                    ))
                    .toggleStyle(.switch)
                    .disabled(store.isStoreWriteBlocked)
                    .alert(store.protectsCredentials ? "恢复旧版兼容格式？" : "将登录凭证迁移至本机钥匙串？",
                           isPresented: $confirmCredentialChange) {
                        Button("取消", role: .cancel) {}
                        Button("确认") { store.setCredentialProtection(!store.protectsCredentials) }
                    } message: {
                        Text(store.protectsCredentials
                            ? "主配置和备份将重新以明文保存凭证。"
                            : "将验证钥匙串后再更新主配置和备份。其他 Mac 不能仅靠这两个文件恢复登录。历史故障副本不会被修改。")
                    }
                    Text("关闭时配置和备份明文保存凭证。开启后需允许访问本机登录钥匙串。如需使用 1.5.1 或更早版本，请先关闭此选项。")
                        .font(.caption).foregroundStyle(palette.secondaryText)
                }

                // Cache & About
                settingsCard(title: "缓存与关于", icon: "info.circle") {
                    HStack {
                        VStack(alignment: .leading, spacing: 2) {
                            Text("海报图片缓存")
                                .font(.system(size: 13.5, weight: .semibold))
                            Text("当前占用：\(cacheSizeText)")
                                .font(.system(size: 12))
                                .foregroundStyle(palette.secondaryText)
                        }
                        Spacer()
                        Button(isClearingCache ? "清理中..." : "清理缓存") {
                            guard !isClearingCache else { return }
                            isClearingCache = true
                            Task {
                                await LuminoImageCache.shared.clearDiskCacheAsync()
                                cacheSizeText = await LuminoImageCache.shared.diskCacheSizeStringAsync()
                                isClearingCache = false
                                store.showToast("已清理图片缓存")
                            }
                        }
                        .disabled(isClearingCache)
                        .buttonStyle(LuminoGlassButtonStyle(compact: true))
                    }

                    Divider().overlay(palette.border)

                    HStack {
                        VStack(alignment: .leading, spacing: 3) {
                            Text("Lumino for macOS · v\(LuminoVersion.current) (Apple Silicon)")
                                .font(.system(size: 13.5, weight: .semibold))
                            Text("使用 mpv、FFmpeg (LGPLv3+)、libplacebo、libdovi 与 Anime4K")
                                .font(.system(size: 12))
                                .foregroundStyle(palette.secondaryText)
                        }
                        Spacer()
                        Text(shaderReady ? "Anime4K 着色器就绪" : "未找到着色器")
                            .font(.system(size: 11.5, weight: .semibold))
                            .foregroundStyle(shaderReady ? palette.success : palette.warning)
                            .padding(.horizontal, 10)
                            .padding(.vertical, 4)
                            .background((shaderReady ? palette.success : palette.warning).opacity(0.15), in: Capsule())
                    }
                    HStack(spacing: 12) {
                        Text("GPLv3 或以后版本 · 不提供担保")
                            .foregroundStyle(palette.secondaryText)
                        Spacer()
                        if let legal = Bundle.main.url(forResource: "Legal", withExtension: nil) {
                            Button("开源许可与声明") { NSWorkspace.shared.open(legal) }
                                .buttonStyle(LuminoGlassButtonStyle(compact: true))
                        }
                        if let releases = URL(string: "https://github.com/Mashiro-Rm202/LuminoMac/releases/tag/v\(LuminoVersion.current)") {
                            Link("对应源码", destination: releases)
                        }
                    }
                    .font(.system(size: 12))
                }
            }
            .padding(28)
            .frame(maxWidth: 840, alignment: .leading)
        }
        .task {
            detectedHTTPProxy = SystemProxyDetector.mpvCompatibleHTTPProxy(SystemProxyDetector.currentProxyURL())
            shaderReady = Anime4KManager.locateShaderDirectory() != nil
            cacheSizeText = await LuminoImageCache.shared.diskCacheSizeStringAsync()
        }
        .onChange(of: store.preferences) { _, _ in
            saveTask?.cancel()
            saveTask = Task { @MainActor in
                do { try await Task.sleep(for: .milliseconds(400)) } catch { return }
                guard !Task.isCancelled else { return }
                store.saveToDisk()
                saveTask = nil
            }
        }
        .onDisappear {
            if let saveTask {
                saveTask.cancel()
                self.saveTask = nil
                store.saveToDisk()
            }
        }
    }

    private func settingsCard<Content: View>(title: String, icon: String, @ViewBuilder content: () -> Content) -> some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack(spacing: 8) {
                Image(systemName: icon)
                    .font(.system(size: 14, weight: .semibold))
                    .foregroundStyle(palette.primary)
                Text(title)
                    .font(.system(size: 15, weight: .bold))
                    .foregroundStyle(palette.foreground)
            }
            content()
        }
        .padding(18)
        .frame(maxWidth: .infinity, alignment: .leading)
        .luminoSurfaceCard(radius: 16)
    }

    private func addRegex() {
        let rule = newRegex.trimmingCharacters(in: .whitespacesAndNewlines)
        regexError = nil
        guard !rule.isEmpty else { return }
        guard rule.utf8.count <= 512, store.preferences.danmaku.regexBlacklist.count < 64 else {
            regexError = "最多保存 64 条规则，每条最多 512 字节。"
            return
        }
        guard (try? NSRegularExpression(pattern: rule, options: .caseInsensitive)) != nil else {
            regexError = "正则表达式格式有误。"
            return
        }
        if !store.preferences.danmaku.regexBlacklist.contains(rule) {
            store.preferences.danmaku.regexBlacklist.append(rule)
        }
        newRegex = ""
    }

    private func addKeyword() {
        let trimmed = newBlacklistKeyword.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        if !store.preferences.danmaku.keywordBlacklist.contains(trimmed) {
            store.preferences.danmaku.keywordBlacklist.append(trimmed)
        }
        newBlacklistKeyword = ""
    }
}
