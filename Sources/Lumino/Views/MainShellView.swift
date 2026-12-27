import SwiftUI
import AppKit
import UniformTypeIdentifiers

struct MainShellView: View {
    @EnvironmentObject private var store: AppStore
    @Environment(\.colorScheme) private var systemScheme

    @Environment(\.accessibilityReduceTransparency) private var systemReduceTransparency
    private var effectiveReduceTransparency: Bool {
        systemReduceTransparency || store.preferences.reduceTransparency
    }

    @State private var isDropTargeted = false

    private var activeScheme: ColorScheme {
        store.preferences.themeMode.preferredColorScheme ?? systemScheme
    }

    private var palette: LuminoPalette {
        LuminoPalette.forScheme(activeScheme)
    }

    var body: some View {
        ZStack {
            if let playback = store.activePlayback {
                PlayerView(request: playback) {
                    withAnimation(.easeInOut(duration: 0.2)) {
                        if store.activePlayback?.id == playback.id {
                            store.cancelPlaybackLaunch()
                            store.activePlayback = nil
                        }
                    }
                }
                .id(playback.id)
                .transition(.opacity)
                .zIndex(50)
            } else {
                shellContent
                    .transition(.opacity)
            }

            // Playback preparation overlay (prevents double-click & shows immediate feedback)
            if store.isPreparingPlayback && store.activePlayback == nil {
                ZStack {
                    Color.black.opacity(0.38).ignoresSafeArea()
                    HStack(spacing: 12) {
                        ProgressView()
                            .controlSize(.small)
                            .tint(palette.foreground)
                        Text("正在解析播放地址...")
                            .font(.system(size: 13.5, weight: .semibold))
                            .foregroundStyle(palette.foreground)
                    }
                    .padding(.horizontal, 20)
                    .padding(.vertical, 13)
                    .luminoGlassCard(radius: 14, strong: true)
                }
                .transition(.opacity)
                .zIndex(95)
            }

            // Store recovery warning banner (prevents silent overwrite of corrupt store.json — P0-03)
            if let recoveryMsg = store.storeRecoveryMessage, store.activePlayback == nil {
                VStack {
                    HStack(spacing: 10) {
                        Image(systemName: "exclamationmark.shield.fill")
                            .foregroundStyle(palette.warning)
                        Text(recoveryMsg)
                            .font(.system(size: 12.5, weight: .medium))
                            .foregroundStyle(palette.foreground)
                            .lineLimit(2)
                        Spacer()
                        if store.isStoreWriteBlocked {
                            Button("重试读取") {
                                store.retryLoadStore()
                            }
                            .buttonStyle(LuminoGlassButtonStyle(compact: true))
                            Button("保留备份并重置") {
                                store.resetCorruptStoreKeepingBackup()
                            }
                            .buttonStyle(LuminoPrimaryButtonStyle(compact: true))
                        } else {
                            Button("知道了") {
                                store.storeRecoveryMessage = nil
                            }
                            .buttonStyle(LuminoGlassButtonStyle(compact: true))
                        }
                    }
                    .padding(.horizontal, 16)
                    .padding(.vertical, 10)
                    .luminoGlassCard(radius: 14, strong: true)
                    .padding(.horizontal, 24)
                    .padding(.top, 14)
                    Spacer()
                }
                .zIndex(92)
            }

            // Global floating toast
            if let toast = store.toastMessage {
                VStack {
                    Spacer()
                    Text(toast)
                        .font(.system(size: 13, weight: .semibold))
                        .foregroundStyle(palette.foreground)
                        .padding(.horizontal, 18)
                        .padding(.vertical, 10)
                        .luminoGlassCard(radius: 999, strong: true)
                        .padding(.bottom, 26)
                }
                .transition(.move(edge: .bottom).combined(with: .opacity))
                .zIndex(100)
                .allowsHitTesting(false)
            }

            // Drag & drop local video hint overlay
            if isDropTargeted && store.activePlayback == nil {
                ZStack {
                    Color.black.opacity(0.45).ignoresSafeArea()
                    VStack(spacing: 12) {
                        Image(systemName: "film.stack")
                            .font(.system(size: 42))
                            .foregroundStyle(palette.primary)
                        Text("松开鼠标即可直接播放本地视频")
                            .font(.system(size: 16, weight: .bold))
                            .foregroundStyle(.white)
                    }
                    .padding(32)
                    .luminoGlassCard(radius: 22, strong: true)
                }
                .zIndex(90)
                .allowsHitTesting(false)
            }
        }
        .environment(\.luminoPalette, palette)
        .environment(\.luminoReduceTransparency, effectiveReduceTransparency)
        .preferredColorScheme(store.preferences.themeMode.preferredColorScheme)
        .onDrop(of: [.fileURL], isTargeted: $isDropTargeted) { providers in
            handleDrop(providers)
        }
        .sheet(isPresented: $store.isOpenStreamSheetPresented) {
            OpenStreamSheet()
                .environmentObject(store)
                .environment(\.luminoPalette, palette)
                .environment(\.luminoReduceTransparency, effectiveReduceTransparency)
                .preferredColorScheme(activeScheme)
        }
        .task {
            if store.activeServer != nil && store.libraries.isEmpty {
                await store.refreshHome()
            }
        }
    }

    private var shellContent: some View {
        ZStack {
            palette.ambientBackground

            HStack(spacing: 0) {
                sidebar
                contentArea
            }
        }
    }

    // MARK: - Frosted Left Sidebar

    private var sidebar: some View {
        VStack(alignment: .leading, spacing: 0) {
            // Space for native macOS traffic lights + Clean minimal brand lockup
            HStack(spacing: 10) {
                ZStack {
                    RoundedRectangle(cornerRadius: 8.5, style: .continuous)
                        .fill(palette.isDark ? Color.white.opacity(0.12) : Color.black.opacity(0.09))
                        .overlay(
                            RoundedRectangle(cornerRadius: 8.5, style: .continuous)
                                .strokeBorder(palette.borderStrong, lineWidth: 0.75)
                        )
                        .frame(width: 28, height: 28)
                    Image(systemName: "play.fill")
                        .font(.system(size: 11.5, weight: .bold))
                        .foregroundStyle(palette.foreground)
                        .offset(x: 1)
                }
                Text("Lumino")
                    .font(.system(size: 15.5, weight: .bold, design: .rounded))
                    .foregroundStyle(palette.foreground)
                Spacer()
            }
            .padding(.top, 38)
            .padding(.horizontal, 16)
            .padding(.bottom, 16)

            // Active server switcher pill
            serverSwitcherPill
                .padding(.horizontal, 12)
                .padding(.bottom, 14)

            // Grouped Apple-style navigation items (SenPlayer style)
            ScrollView(showsIndicators: false) {
                VStack(alignment: .leading, spacing: 14) {
                    sidebarSection(title: "浏览", tabs: [.home, .library, .search])
                    sidebarSection(title: "我的", tabs: [.favorites, .history])
                    sidebarSection(title: "管理", tabs: [.sources, .settings])
                }
                .padding(.horizontal, 10)
            }

            Spacer(minLength: 8)

            // Quick open local video & network stream buttons
            VStack(spacing: 8) {
                Button {
                    openLocalVideoPicker()
                } label: {
                    HStack(spacing: 8) {
                        Image(systemName: "folder")
                            .font(.system(size: 12.5, weight: .semibold))
                        Text("打开本地视频")
                            .font(.system(size: 12.5, weight: .semibold))
                        Spacer()
                        Text("⌘O")
                            .font(.system(size: 10.5, weight: .medium, design: .monospaced))
                            .foregroundStyle(palette.tertiaryText)
                    }
                    .foregroundStyle(palette.foreground)
                    .padding(.horizontal, 12)
                    .padding(.vertical, 8.5)
                    .background(palette.surfaceSecondary, in: RoundedRectangle(cornerRadius: 9, style: .continuous))
                    .overlay(
                        RoundedRectangle(cornerRadius: 9, style: .continuous)
                            .strokeBorder(palette.border, lineWidth: 0.75)
                    )
                }
                .buttonStyle(.plain)

                Button {
                    store.isOpenStreamSheetPresented = true
                } label: {
                    HStack(spacing: 8) {
                        Image(systemName: "globe")
                            .font(.system(size: 12.5, weight: .semibold))
                        Text("打开网络流")
                            .font(.system(size: 12.5, weight: .semibold))
                        Spacer()
                        Text("⇧⌘O")
                            .font(.system(size: 10.5, weight: .medium, design: .monospaced))
                            .foregroundStyle(palette.tertiaryText)
                    }
                    .foregroundStyle(palette.foreground)
                    .padding(.horizontal, 12)
                    .padding(.vertical, 8.5)
                    .background(palette.surfaceSecondary, in: RoundedRectangle(cornerRadius: 9, style: .continuous))
                    .overlay(
                        RoundedRectangle(cornerRadius: 9, style: .continuous)
                            .strokeBorder(palette.border, lineWidth: 0.75)
                    )
                }
                .buttonStyle(.plain)

                HStack {
                    Text("Metal · VideoToolbox")
                        .font(.system(size: 10, weight: .medium))
                        .foregroundStyle(palette.tertiaryText)
                    Spacer()
                    if store.preferences.anime4KMode != .off {
                        Text(store.preferences.anime4KMode.sidebarTag)
                            .font(.system(size: 9.5, weight: .bold))
                            .foregroundStyle(palette.onPrimary)
                            .padding(.horizontal, 5.5)
                            .padding(.vertical, 1.5)
                            .background(palette.primary, in: Capsule())
                    }
                }
                .padding(.horizontal, 4)
            }
            .padding(12)
        }
        .frame(width: LuminoMetrics.sidebarWidth)
        .background {
            if effectiveReduceTransparency {
                palette.backgroundElevated
            } else {
                VisualEffectBlur(material: .sidebar, blendingMode: .behindWindow)
                    .overlay(palette.isDark ? Color.black.opacity(0.24) : Color.white.opacity(0.18))
            }
        }
        .overlay(alignment: .trailing) {
            Rectangle()
                .fill(palette.border)
                .frame(width: 0.75)
        }
        .ignoresSafeArea()
    }

    private var serverSwitcherPill: some View {
        Menu {
            if store.servers.isEmpty {
                Button("添加 Emby 服务器...") {
                    store.clearDetail()
                    store.selectedTab = .sources
                }
            } else {
                ForEach(store.servers) { srv in
                    Button {
                        store.selectServer(srv.id)
                    } label: {
                        HStack {
                            Text(srv.name)
                            if srv.id == store.activeServer?.id {
                                Image(systemName: "checkmark")
                            }
                        }
                    }
                }
                Divider()
                if let active = store.activeServer, active.allURLs.count > 1 {
                    Menu("切换线路") {
                        ForEach(Array(active.allURLs.enumerated()), id: \.offset) { idx, line in
                            Button {
                                store.switchServerLine(serverId: active.id, urlIndex: idx)
                            } label: {
                                HStack {
                                    Text(line)
                                    if idx == active.activeURLIndex {
                                        Image(systemName: "checkmark")
                                    }
                                }
                            }
                        }
                    }
                }
                Button("管理媒体源...") {
                    store.clearDetail()
                    store.selectedTab = .sources
                }
            }
        } label: {
            HStack(spacing: 8) {
                Circle()
                    .fill(store.activeServer != nil ? palette.success : palette.tertiaryText)
                    .frame(width: 8, height: 8)
                VStack(alignment: .leading, spacing: 1) {
                    Text(store.activeServer?.name ?? "未连接 Emby")
                        .font(.system(size: 12.5, weight: .semibold))
                        .foregroundStyle(palette.foreground)
                        .lineLimit(1)
                    Text(store.activeServer.flatMap { URL(string: $0.activeURL)?.host ?? "已连接" } ?? "点击添加服务器")
                        .font(.system(size: 10.5))
                        .foregroundStyle(palette.secondaryText)
                        .lineLimit(1)
                }
                Spacer()
                Image(systemName: "chevron.up.chevron.down")
                    .font(.system(size: 10, weight: .semibold))
                    .foregroundStyle(palette.secondaryText)
            }
            .padding(.horizontal, 10)
            .padding(.vertical, 8)
            .background(palette.surfaceSecondary, in: RoundedRectangle(cornerRadius: 11, style: .continuous))
            .overlay(
                RoundedRectangle(cornerRadius: 11, style: .continuous)
                    .strokeBorder(palette.border, lineWidth: 1)
            )
        }
        .menuStyle(.borderlessButton)
    }

    private func sidebarSection(title: String, tabs: [SidebarTab]) -> some View {
        VStack(alignment: .leading, spacing: 3) {
            Text(title)
                .font(.system(size: 11, weight: .semibold))
                .foregroundStyle(palette.tertiaryText)
                .padding(.horizontal, 10)
                .padding(.bottom, 2)
            ForEach(tabs) { tab in
                sidebarRow(tab)
            }
        }
    }

    private func sidebarRow(_ tab: SidebarTab) -> some View {
        let isSelected = store.selectedDetailItem == nil && store.selectedTab == tab
        return Button {
            withAnimation(.easeOut(duration: 0.14)) {
                store.clearDetail()
                store.selectedTab = tab
            }
        } label: {
            HStack(spacing: 10) {
                Image(systemName: tab.systemImage)
                    .font(.system(size: 13.5, weight: isSelected ? .semibold : .regular))
                    .foregroundStyle(isSelected ? palette.foreground : palette.secondaryText)
                    .frame(width: 18)
                Text(tab.title)
                    .font(.system(size: 13, weight: isSelected ? .semibold : .medium))
                    .foregroundStyle(isSelected ? palette.foreground : palette.secondaryText)
                Spacer()
            }
            .padding(.horizontal, 10)
            .padding(.vertical, 7.5)
            .background(
                RoundedRectangle(cornerRadius: 8.5, style: .continuous)
                    .fill(isSelected ? palette.surfaceTertiary : Color.clear)
            )
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }

    // MARK: - Main Content Area

    @ViewBuilder
    private var contentArea: some View {
        if let detailItem = store.selectedDetailItem, let server = store.activeServer {
            DetailView(item: detailItem, server: server)
                .id(detailItem.id)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
        } else {
            Group {
                switch store.selectedTab {
                case .home:
                    HomeView()
                case .library:
                    LibraryView().id(store.serverRevision)
                case .search:
                    SearchView(session: store.searchSession)
                case .favorites:
                    FavoritesView()
                case .history:
                    HistoryView()
                case .sources:
                    SourcesView()
                case .settings:
                    SettingsView()
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
    }

    // MARK: - Local file picking & drag-drop

    private func openLocalVideoPicker() {
        let panel = NSOpenPanel()
        panel.allowsMultipleSelection = true
        panel.canChooseDirectories = false
        panel.title = "选择要播放的视频文件"
        panel.allowedContentTypes = [.movie, .video, .mpeg4Movie, .quickTimeMovie, .avi, .data]
        if panel.runModal() == .OK {
            store.playLocalFiles(panel.urls)
        }
    }

    private func handleDrop(_ providers: [NSItemProvider]) -> Bool {
        let files = providers.filter { $0.hasItemConformingToTypeIdentifier(UTType.fileURL.identifier) }
        guard !files.isEmpty else { return false }
        Task { @MainActor in
            var urls: [URL] = []
            for provider in files {
                let item = try? await provider.loadItem(forTypeIdentifier: UTType.fileURL.identifier, options: nil)
                if let data = item as? Data, let url = URL(dataRepresentation: data, relativeTo: nil) {
                    urls.append(url)
                } else if let url = item as? URL {
                    urls.append(url)
                }
            }
            store.playLocalFiles(urls)
        }
        return true
    }
}
