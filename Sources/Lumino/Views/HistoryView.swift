import SwiftUI

struct HistoryView: View {
    @EnvironmentObject private var store: AppStore
    @Environment(\.luminoPalette) private var palette

    @State private var confirmClear = false
    @State private var pendingRemoval: Set<String> = []
    @State private var showArchive = false

    var body: some View {
        let entries = store.historyEntries(archived: showArchive)
        VStack(spacing: 0) {
            HStack {
                VStack(alignment: .leading, spacing: 3) {
                    Text("观看历史")
                        .font(.system(size: 24, weight: .bold))
                        .foregroundStyle(palette.foreground)
                    Text(showArchive ? "已移除或更换账号的记录，保留原进度，无法直接播放" : "当前账号和本地视频，切换服务器可查看其他账号")
                        .font(.system(size: 12.5))
                        .foregroundStyle(palette.secondaryText)
                }
                Spacer()
                if showArchive || !store.historyEntries(archived: true).isEmpty {
                    Button(showArchive ? "返回历史" : "查看已归档") { showArchive.toggle() }
                        .buttonStyle(LuminoGlassButtonStyle(compact: true))
                }
                if !entries.isEmpty {
                    Button {
                        pendingRemoval = Set(entries.map(\.id))
                        confirmClear = true
                    } label: {
                        HStack(spacing: 5) {
                            Image(systemName: "trash")
                            Text("清空当前列表")
                        }
                        .foregroundStyle(palette.danger)
                    }
                    .buttonStyle(LuminoGlassButtonStyle(compact: true))
                }
            }
            .padding(.horizontal, 26)
            .padding(.top, 26)
            .padding(.bottom, 16)

            Divider().overlay(palette.border)

            if entries.isEmpty {
                VStack(spacing: 12) {
                    Image(systemName: "clock.arrow.circlepath")
                        .font(.system(size: 38))
                        .foregroundStyle(palette.tertiaryText)
                    Text("暂无播放记录")
                        .font(.system(size: 15, weight: .semibold))
                        .foregroundStyle(palette.foreground)
                    Text("播放过的 Emby 影视和本地视频都会自动记录进度。")
                        .font(.system(size: 13))
                        .foregroundStyle(palette.secondaryText)
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                ScrollView {
                    LazyVStack(spacing: 12) {
                        ForEach(entries) { entry in
                            historyRow(entry)
                        }
                    }
                    .padding(26)
                }
            }
        }
        .onChange(of: store.serverRevision) { _, _ in
            showArchive = false
            confirmClear = false
            pendingRemoval = []
        }
        .alert("清空当前列表？", isPresented: $confirmClear) {
            Button("取消", role: .cancel) {}
            Button("清空记录", role: .destructive) {
                store.clearHistory(ids: pendingRemoval)
                store.showToast("已清空当前列表")
            }
        } message: {
            Text(showArchive ? "将删除 \(pendingRemoval.count) 条归档记录。当前账号与本地进度不受影响。" : "将删除当前账号和本地视频的 \(pendingRemoval.count) 条记录。其他账号、归档和云端记录不受影响。")
        }
    }

    private func historyRow(_ entry: WatchHistoryEntry) -> some View {
        let matchedServer = entry.serverId.flatMap { sid in store.servers.first(where: { $0.id == sid }) }
        let artworkURL: URL? = {
            guard let server = matchedServer else { return nil }
            if let itemId = entry.embyItemId {
                return EmbyClient.shared.imageURL(server: server, itemId: itemId, kind: .backdrop, maxWidth: 420)
                    ?? EmbyClient.shared.imageURL(server: server, itemId: itemId, kind: .primary, maxWidth: 420)
            }
            return nil
        }()
        let authHeaders = matchedServer.map { EmbyClient.shared.imageAuthHeaders(for: $0) } ?? [:]

        return HStack(spacing: 14) {
            ZStack {
                if let url = artworkURL, let server = matchedServer {
                    CachedRemoteImage(
                        url: url,
                        headers: authHeaders,
                        allowInsecureTLS: server.allowInsecureTLS,
                        contentMode: .fill,
                        maxPixelSize: 320
                    ) {
                        ZStack {
                            palette.surface
                            Image(systemName: "tv")
                                .font(.system(size: 18))
                                .foregroundStyle(palette.tertiaryText)
                        }
                    }
                } else {
                    ZStack {
                        palette.surface
                        Image(systemName: entry.itemType == "Local" ? "film" : "tv")
                            .font(.system(size: 20))
                            .foregroundStyle(palette.primary)
                    }
                }
            }
            .frame(width: 124, height: 70)
            .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))

            VStack(alignment: .leading, spacing: 6) {
                HStack(spacing: 8) {
                    Text(entry.title)
                        .font(.system(size: 14.5, weight: .semibold))
                        .foregroundStyle(palette.foreground)
                        .lineLimit(1)
                    if let sub = entry.subtitle {
                        Text(sub)
                            .font(.system(size: 10.5, weight: .semibold))
                            .foregroundStyle(palette.primary)
                            .padding(.horizontal, 7)
                            .padding(.vertical, 2)
                            .background(palette.primarySoft, in: Capsule())
                    }
                }

                HStack(spacing: 12) {
                    Text("已观看 \(formatTime(entry.positionSeconds)) / \(formatTime(entry.durationSeconds))")
                    Text("·")
                    Text(Self.formatRelativeTime(entry.lastWatchedAt))
                }
                .font(.system(size: 12))
                .foregroundStyle(palette.secondaryText)

                let frac = max(0, min(1, entry.progress))
                ZStack(alignment: .leading) {
                    Capsule().fill(palette.borderStrong)
                    Capsule()
                        .fill(palette.primary)
                        .scaleEffect(x: frac, y: 1, anchor: .leading)
                }
                .frame(height: 4)
                .frame(maxWidth: 320)
            }

            Spacer()

            HStack(spacing: 8) {
                if showArchive {
                    Text("原账号已断开").font(.caption).foregroundStyle(palette.secondaryText)
                } else {
                    Button {
                        resume(entry)
                    } label: {
                        HStack(spacing: 5) {
                            Image(systemName: entry.isCompleted ? "arrow.counterclockwise" : "play.fill")
                            Text(entry.isCompleted ? "重新播放" : "继续播放")
                        }
                    }
                    .buttonStyle(LuminoPrimaryButtonStyle(compact: true))
                }

                Button {
                    store.removeHistory(entry.id)
                } label: {
                    Image(systemName: "trash")
                        .foregroundStyle(palette.secondaryText)
                        .padding(8)
                }
                .buttonStyle(.plain)
                .help("删除此记录")
            }
        }
        .padding(12)
        .luminoSurfaceCard(radius: 14)
    }

    private func resume(_ entry: WatchHistoryEntry) {
        if entry.itemType == "Local", let path = entry.localFilePath {
            guard FileManager.default.fileExists(atPath: path) else {
                store.showToast("本地文件不存在或已被移动")
                return
            }
            store.playLocalFile(URL(fileURLWithPath: path))
            return
        }

        guard let serverId = entry.serverId,
              let server = store.servers.first(where: { $0.id == serverId }),
              let itemId = entry.embyItemId else {
            store.showToast("找不到对应的 Emby 服务器")
            return
        }

        Task { await store.resumeRemote(entry, server: server, itemId: itemId) }
    }

    private func formatTime(_ sec: Double) -> String {
        guard sec.isFinite && sec >= 0 else { return "00:00" }
        let t = Int(sec)
        let h = t / 3600
        let m = (t % 3600) / 60
        let s = t % 60
        return h > 0 ? String(format: "%d:%02d:%02d", h, m, s) : String(format: "%02d:%02d", m, s)
    }

    private static let timeOnlyFormatter: DateFormatter = {
        let f = DateFormatter()
        f.locale = Locale(identifier: "zh_CN")
        f.dateFormat = "HH:mm"
        return f
    }()

    private static let sameYearFormatter: DateFormatter = {
        let f = DateFormatter()
        f.locale = Locale(identifier: "zh_CN")
        f.dateFormat = "M月d日 HH:mm"
        return f
    }()

    private static let fullDateFormatter: DateFormatter = {
        let f = DateFormatter()
        f.locale = Locale(identifier: "zh_CN")
        f.dateFormat = "yyyy-MM-dd"
        return f
    }()

    /// Static relative timestamp (avoids spawning live 1-second SwiftUI timers on every history row).
    static func formatRelativeTime(_ date: Date, relativeTo now: Date = Date(), calendar: Calendar = .current) -> String {
        let delta = now.timeIntervalSince(date)
        if delta < 60 {
            return "刚刚"
        }
        if delta < 3600 {
            return "\(Int(delta / 60)) 分钟前"
        }
        if delta < 86_400 {
            return "\(Int(delta / 3600)) 小时前"
        }
        if let yesterday = calendar.date(byAdding: .day, value: -1, to: now),
           calendar.isDate(date, inSameDayAs: yesterday) {
            return "昨天 \(timeOnlyFormatter.string(from: date))"
        }
        if delta < 7 * 86_400 {
            return "\(Int(delta / 86_400)) 天前"
        }
        if calendar.component(.year, from: date) == calendar.component(.year, from: now) {
            return sameYearFormatter.string(from: date)
        }
        return fullDateFormatter.string(from: date)
    }
}
