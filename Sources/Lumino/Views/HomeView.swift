import SwiftUI
import AppKit

struct HomeView: View {
    @EnvironmentObject private var store: AppStore
    @Environment(\.luminoPalette) private var palette

    @State private var heroIndex: Int = 0

    var body: some View {
        ScrollView {
            LazyVStack(alignment: .leading, spacing: 28) {
                if let server = store.activeServer {
                    if store.isLoadingHome && store.latestByLibrary.isEmpty && store.resumeItems.isEmpty {
                        loadingPlaceholder
                    } else if let err = store.homeError, store.latestByLibrary.isEmpty && store.resumeItems.isEmpty {
                        errorCard(err)
                    } else {
                        if let failure = store.homeError {
                            HStack {
                                Label(failure, systemImage: "wifi.exclamationmark").foregroundStyle(palette.warning)
                                Spacer()
                                Button("重试") { Task { await store.refreshHome() } }.disabled(store.isLoadingHome)
                            }
                        }
                        // Hero Spotlight Carousel
                        if !store.heroItems.isEmpty {
                            heroCarousel(items: store.heroItems, server: server)
                        }

                        // Continue Watching Row
                        if !store.resumeItems.isEmpty {
                            VStack(alignment: .leading, spacing: 14) {
                                SectionHeaderBar(title: "继续观看", subtitle: "云端续播进度同步", actionTitle: "观看历史") {
                                    store.selectedTab = .history
                                }
                                ScrollView(.horizontal, showsIndicators: false) {
                                    LazyHStack(spacing: 16) {
                                        ForEach(store.resumeItems) { item in
                                            ResumeLandscapeCard(
                                                item: item,
                                                server: server,
                                                onPlay: {
                                                    Task { await store.playEmbyItem(item, server: server) }
                                                },
                                                onDetail: {
                                                    store.openDetail(item)
                                                }
                                            )
                                        }
                                    }
                                    .padding(.vertical, 4)
                                }
                            }
                        }

                        // Latest per Library
                        ForEach(store.latestByLibrary, id: \.library.id) { section in
                            VStack(alignment: .leading, spacing: 14) {
                                SectionHeaderBar(
                                    title: "最新入库 · \(section.library.name)",
                                    actionTitle: "查看全部"
                                ) {
                                    store.selectedLibraryId = section.library.id
                                    store.selectedTab = .library
                                }
                                ScrollView(.horizontal, showsIndicators: false) {
                                    LazyHStack(spacing: 16) {
                                        ForEach(section.items) { item in
                                            PosterMediaCard(
                                                item: item,
                                                server: server,
                                                onTap: { store.openDetail(item) },
                                                onQuickPlay: {
                                                    Task { await store.playEmbyItem(item, server: server) }
                                                }
                                            )
                                        }
                                    }
                                    .padding(.vertical, 4)
                                }
                            }
                        }
                    }
                } else {
                    welcomeOnboardingView
                }

                // Local recent history when no Emby server or mixed use
                let localHistory = store.history.filter { $0.itemType == "Local" }
                if !localHistory.isEmpty {
                    VStack(alignment: .leading, spacing: 14) {
                        SectionHeaderBar(title: "最近播放的本地视频", actionTitle: "全部历史") {
                            store.selectedTab = .history
                        }
                        ScrollView(.horizontal, showsIndicators: false) {
                            LazyHStack(spacing: 14) {
                                ForEach(localHistory.prefix(10)) { entry in
                                    localRecentCard(entry)
                                }
                            }
                            .padding(.vertical, 4)
                        }
                    }
                }
            }
            .padding(.horizontal, 28)
            .padding(.top, 26)
            .padding(.bottom, 40)
        }
        .refreshable {
            await store.refreshHome()
        }
    }

    // MARK: - Hero Spotlight Carousel (SenPlayer + Lumino aesthetic)

    private func heroCarousel(items: [EmbyMediaItem], server: EmbyServer) -> some View {
        let safeIdx = min(heroIndex, max(0, items.count - 1))
        let item = items[safeIdx]

        return ZStack(alignment: .bottomLeading) {
            CachedRemoteImage(
                url: EmbyClient.shared.imageURL(server: server, item: item, kind: .backdrop, maxWidth: 1440),
                headers: EmbyClient.shared.imageAuthHeaders(for: server),
                allowInsecureTLS: server.allowInsecureTLS,
                contentMode: .fill,
                maxPixelSize: 1440
            ) {
                Rectangle().fill(palette.surface)
            }
            .frame(height: 360)
            .clipped()

            // Cinema vignette gradients
            LinearGradient(
                colors: [Color.black.opacity(0.10), Color.black.opacity(0.55), Color.black.opacity(0.92)],
                startPoint: .top,
                endPoint: .bottom
            )
            LinearGradient(
                colors: [Color.black.opacity(0.75), Color.clear],
                startPoint: .leading,
                endPoint: .center
            )

            // Hero text & CTA (SenPlayer / Apple TV style)
            HStack(alignment: .bottom) {
                VStack(alignment: .leading, spacing: 12) {
                    HStack(spacing: 8) {
                        heroMetaTag("精选推荐")

                        if let year = item.productionYear {
                            heroMetaTag(String(year))
                        }
                        if let rating = item.communityRating, rating > 0 {
                            HStack(spacing: 3) {
                                Image(systemName: "star.fill").foregroundStyle(palette.glow)
                                Text(String(format: "%.1f", rating))
                            }
                            .font(.system(size: 11.5, weight: .bold))
                            .foregroundStyle(.white)
                            .padding(.horizontal, 8)
                            .padding(.vertical, 3.5)
                            .background(.white.opacity(0.14), in: Capsule())
                        }
                        ForEach(item.genres.prefix(3), id: \.self) { g in
                            heroMetaTag(g)
                        }
                    }

                    Text(item.name)
                        .font(.system(size: 34, weight: .bold))
                        .foregroundStyle(.white)
                        .lineLimit(2)

                    if let overview = item.overview, !overview.isEmpty {
                        Text(overview)
                            .font(.system(size: 13.5))
                            .foregroundStyle(.white.opacity(0.78))
                            .lineLimit(2)
                            .frame(maxWidth: 560, alignment: .leading)
                    }

                    HStack(spacing: 12) {
                        Button {
                            Task { await store.playEmbyItem(item, server: server) }
                        } label: {
                            HStack(spacing: 8) {
                                Image(systemName: "play.fill")
                                Text(item.canResume ? "继续播放" : "立即播放")
                            }
                            .font(.system(size: 14, weight: .semibold))
                            .foregroundStyle(.black)
                            .padding(.horizontal, 22)
                            .padding(.vertical, 10)
                            .background(Color.white, in: RoundedRectangle(cornerRadius: 10, style: .continuous))
                            .shadow(color: .black.opacity(0.35), radius: 12, x: 0, y: 4)
                        }
                        .buttonStyle(.plain)

                        Button {
                            store.openDetail(item)
                        } label: {
                            HStack(spacing: 6) {
                                Image(systemName: "info.circle")
                                Text("查看详情")
                            }
                            .font(.system(size: 14, weight: .semibold))
                            .foregroundStyle(.white)
                            .padding(.horizontal, 16)
                            .padding(.vertical, 10)
                            .background(.ultraThinMaterial, in: RoundedRectangle(cornerRadius: 10, style: .continuous))
                            .overlay(
                                RoundedRectangle(cornerRadius: 10, style: .continuous)
                                    .strokeBorder(.white.opacity(0.22), lineWidth: 0.75)
                            )
                        }
                        .buttonStyle(.plain)

                        Button {
                            Task { await store.refreshHome() }
                        } label: {
                            Image(systemName: "arrow.clockwise")
                                .font(.system(size: 13.5, weight: .semibold))
                                .foregroundStyle(.white.opacity(0.85))
                                .frame(width: 38, height: 38)
                                .background(.ultraThinMaterial, in: Circle())
                                .overlay(Circle().strokeBorder(.white.opacity(0.18), lineWidth: 0.75))
                        }
                        .buttonStyle(.plain)
                        .help("刷新首页")
                    }
                    .padding(.top, 4)
                }

                Spacer()

                // Carousel dots & switcher
                if items.count > 1 {
                    HStack(spacing: 6) {
                        ForEach(0..<items.count, id: \.self) { idx in
                            Button {
                                withAnimation(.easeInOut(duration: 0.28)) {
                                    heroIndex = idx
                                }
                            } label: {
                                Capsule()
                                    .fill(idx == safeIdx ? Color.white : Color.white.opacity(0.32))
                                    .frame(width: idx == safeIdx ? 20 : 6, height: 6)
                            }
                            .buttonStyle(.plain)
                        }
                    }
                    .padding(.horizontal, 10)
                    .padding(.vertical, 6)
                    .background(.black.opacity(0.45), in: Capsule())
                }
            }
            .padding(28)
        }
        .frame(height: 360)
        .clipShape(RoundedRectangle(cornerRadius: 18, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 18, style: .continuous)
                .strokeBorder(palette.border, lineWidth: 0.75)
        )
        .shadow(color: palette.shadow, radius: 22, x: 0, y: 12)
    }

    private func heroMetaTag(_ text: String) -> some View {
        Text(text)
            .font(.system(size: 11.5, weight: .medium))
            .foregroundStyle(.white.opacity(0.9))
            .padding(.horizontal, 8)
            .padding(.vertical, 3.5)
            .background(.white.opacity(0.14), in: Capsule())
    }

    // MARK: - Onboarding Welcome View

    private var welcomeOnboardingView: some View {
        VStack(alignment: .leading, spacing: 24) {
            ZStack(alignment: .leading) {
                RoundedRectangle(cornerRadius: 20, style: .continuous)
                    .fill(
                        LinearGradient(
                            colors: palette.isDark
                                ? [Color(red: 0.13, green: 0.13, blue: 0.145), Color(red: 0.085, green: 0.085, blue: 0.095)]
                                : [Color.white, Color(red: 0.955, green: 0.955, blue: 0.965)],
                            startPoint: .topLeading,
                            endPoint: .bottomTrailing
                        )
                    )
                    .overlay(
                        RoundedRectangle(cornerRadius: 20, style: .continuous)
                            .strokeBorder(palette.border, lineWidth: 0.75)
                    )
                    .shadow(color: palette.shadow, radius: 18, x: 0, y: 8)

                VStack(alignment: .leading, spacing: 14) {
                    HStack(spacing: 6) {
                        Image(systemName: "play.rectangle.fill")
                            .font(.system(size: 11.5))
                            .foregroundStyle(palette.secondaryText)
                        Text("Apple Silicon 原生影院播放器")
                            .font(.system(size: 12, weight: .semibold))
                            .foregroundStyle(palette.secondaryText)
                    }
                    .padding(.horizontal, 11)
                    .padding(.vertical, 4.5)
                    .background(palette.surfaceSecondary, in: Capsule())

                    Text("欢迎使用 Lumino")
                        .font(.system(size: 34, weight: .bold, design: .rounded))
                        .foregroundStyle(palette.foreground)

                    Text("连接你的 Emby 媒体服务器，或直接拖入本地视频，体验原生 VideoToolbox 硬件解码、Anime4K 实时超分辨率与高帧率弹幕。")
                        .font(.system(size: 14.5))
                        .foregroundStyle(palette.secondaryText)
                        .frame(maxWidth: 620, alignment: .leading)

                    HStack(spacing: 12) {
                        Button {
                            store.selectedTab = .sources
                        } label: {
                            HStack(spacing: 8) {
                                Image(systemName: "plus.circle.fill")
                                Text("添加 Emby 媒体源")
                            }
                        }
                        .buttonStyle(LuminoPrimaryButtonStyle())

                        Button {
                            let panel = NSOpenPanel()
                            panel.allowsMultipleSelection = true
                            panel.canChooseDirectories = false
                            if panel.runModal() == .OK {
                                store.playLocalFiles(panel.urls)
                            }
                        } label: {
                            HStack(spacing: 8) {
                                Image(systemName: "folder")
                                Text("直接打开本地视频")
                            }
                        }
                        .buttonStyle(LuminoGlassButtonStyle())
                    }
                    .padding(.top, 6)
                }
                .padding(32)
            }
            .frame(minHeight: 264)

            // Feature highlights
            LazyVGrid(columns: [GridItem(.flexible(), spacing: 16), GridItem(.flexible(), spacing: 16), GridItem(.flexible(), spacing: 16)], spacing: 16) {
                featureHighlightCard(
                    icon: "cpu",
                    title: "Apple Silicon 原生内核",
                    desc: "SwiftUI + libmpv + VideoToolbox 硬解，极低内存与功耗，流畅播放 4K HDR 与特效字幕。"
                )
                featureHighlightCard(
                    icon: "wand.and.stars",
                    title: "Anime4K v4 实时超分",
                    desc: "内置 5 个开源 Anime4K 着色器，支持性能/画质两档切换，4K 片源自动防掉帧。"
                )
                featureHighlightCard(
                    icon: "captions.bubble.fill",
                    title: "开箱即用多源弹幕",
                    desc: "内置 B站 / 腾讯公开搜索，支持弹弹play 兼容接口与本地 XML 导入，60/120Hz 顺滑滚动。"
                )
            }
        }
    }

    private func featureHighlightCard(icon: String, title: String, desc: String) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            Image(systemName: icon)
                .font(.system(size: 20, weight: .semibold))
                .foregroundStyle(palette.primary)
                .frame(width: 40, height: 40)
                .background(palette.primarySoft, in: RoundedRectangle(cornerRadius: 11, style: .continuous))
            Text(title)
                .font(.system(size: 15, weight: .bold))
                .foregroundStyle(palette.foreground)
            Text(desc)
                .font(.system(size: 12.5))
                .foregroundStyle(palette.secondaryText)
                .fixedSize(horizontal: false, vertical: true)
        }
        .padding(18)
        .frame(maxWidth: .infinity, alignment: .leading)
        .luminoSurfaceCard()
    }

    private func localRecentCard(_ entry: WatchHistoryEntry) -> some View {
        Button {
            if let path = entry.localFilePath {
                store.playLocalFile(URL(fileURLWithPath: path))
            }
        } label: {
            VStack(alignment: .leading, spacing: 8) {
                HStack {
                    Image(systemName: "film.fill")
                        .font(.system(size: 18))
                        .foregroundStyle(palette.primary)
                    Spacer()
                    Text("\(Int(entry.progress * 100))%")
                        .font(.system(size: 11, weight: .bold, design: .monospaced))
                        .foregroundStyle(palette.secondaryText)
                }
                Text(entry.title)
                    .font(.system(size: 13.5, weight: .semibold))
                    .foregroundStyle(palette.foreground)
                    .lineLimit(1)
                let frac = max(0, min(1, entry.progress))
                ZStack(alignment: .leading) {
                    Capsule().fill(palette.borderStrong)
                    Capsule()
                        .fill(palette.primary)
                        .scaleEffect(x: frac, y: 1, anchor: .leading)
                }
                .frame(height: 3.5)
            }
            .padding(14)
            .frame(width: 228)
            .luminoSurfaceCard()
        }
        .buttonStyle(.plain)
    }

    private var loadingPlaceholder: some View {
        VStack(spacing: 14) {
            ProgressView()
                .controlSize(.large)
                .tint(palette.primary)
            Text("正在同步 Emby 媒体库...")
                .font(.system(size: 14, weight: .medium))
                .foregroundStyle(palette.secondaryText)
        }
        .frame(maxWidth: .infinity)
        .padding(.vertical, 120)
    }

    private func errorCard(_ message: String) -> some View {
        VStack(spacing: 14) {
            Image(systemName: "wifi.exclamationmark")
                .font(.system(size: 34))
                .foregroundStyle(palette.warning)
            Text("首页未能加载")
                .font(.system(size: 16, weight: .bold))
                .foregroundStyle(palette.foreground)
            Text(message)
                .font(.system(size: 13))
                .foregroundStyle(palette.secondaryText)
                .multilineTextAlignment(.center)
            HStack(spacing: 12) {
                Button("重新加载") {
                    Task { await store.refreshHome() }
                }
                .buttonStyle(LuminoPrimaryButtonStyle(compact: true))
                Button("检查服务器配置") {
                    store.selectedTab = .sources
                }
                .buttonStyle(LuminoGlassButtonStyle(compact: true))
            }
        }
        .padding(28)
        .frame(maxWidth: .infinity)
        .luminoSurfaceCard()
    }
}
