import SwiftUI

/// Pure, testable helper powering episode ordering, range chunking (e.g. 1–100 ... 1201–1282),
/// and instant episode-number / keyword jump search for long-running series.
enum EpisodeNavigator {
    static let chunkThreshold = 60
    static let defaultChunkSize = 100

    struct RangeChunk: Identifiable, Equatable {
        let id: Int
        let label: String
        let range: Range<Int>
    }

    static func ordered(_ episodes: [EmbyMediaItem], reversed: Bool) -> [EmbyMediaItem] {
        reversed ? Array(episodes.reversed()) : episodes
    }

    static func chunks(for orderedEpisodes: [EmbyMediaItem], chunkSize: Int = defaultChunkSize) -> [RangeChunk] {
        guard orderedEpisodes.count > chunkThreshold else { return [] }
        let step = max(1, chunkSize)
        var result: [RangeChunk] = []
        var idx = 0
        var start = 0
        while start < orderedEpisodes.count {
            let end = min(start + step, orderedEpisodes.count)
            let firstNum = orderedEpisodes[start].indexNumber
            let lastNum = orderedEpisodes[end - 1].indexNumber
            let label: String
            if let f = firstNum, let l = lastNum, f > 0, l > 0 {
                label = (f == l) ? "\(f)" : "\(f)–\(l)"
            } else {
                let a = start + 1
                let b = end
                label = (a == b) ? "\(a)" : "\(a)–\(b)"
            }
            result.append(RangeChunk(id: idx, label: label, range: start..<end))
            idx += 1
            start = end
        }
        return result
    }

    static func chunkIndex(
        containingEpisodeId id: String,
        in chunks: [RangeChunk],
        orderedEpisodes: [EmbyMediaItem]
    ) -> Int? {
        guard let pos = orderedEpisodes.firstIndex(where: { $0.id == id }) else { return nil }
        return chunks.firstIndex(where: { $0.range.contains(pos) })
    }

    static func filter(
        _ orderedEpisodes: [EmbyMediaItem],
        query rawQuery: String,
        limit: Int = 100
    ) -> (matches: [EmbyMediaItem], totalMatches: Int) {
        let trimmed = rawQuery.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else {
            return (Array(orderedEpisodes.prefix(limit)), orderedEpisodes.count)
        }

        // Extract pure episode digits if user typed "1200", "E1200", "ep1200", or "第1200集"
        let strippedNum = trimmed
            .replacingOccurrences(of: "第", with: "")
            .replacingOccurrences(of: "集", with: "")
            .replacingOccurrences(of: "话", with: "")
            .replacingOccurrences(of: "話", with: "")
            .trimmingCharacters(in: .whitespacesAndNewlines)
        let numCandidate: String = {
            let lower = strippedNum.lowercased()
            if lower.hasPrefix("ep") { return String(lower.dropFirst(2)) }
            if lower.hasPrefix("e") { return String(lower.dropFirst(1)) }
            return lower
        }()
        let exactNumber = Int(numCandidate).flatMap { $0 >= 0 ? $0 : nil }

        var exactMatches: [EmbyMediaItem] = []
        var numberPrefixMatches: [EmbyMediaItem] = []
        var textMatches: [EmbyMediaItem] = []

        for ep in orderedEpisodes {
            if let exactNumber, ep.indexNumber == exactNumber {
                exactMatches.append(ep)
                continue
            }
            if let exactNumber, let idx = ep.indexNumber, String(idx).contains(String(exactNumber)) {
                numberPrefixMatches.append(ep)
                continue
            }
            if ep.name.localizedCaseInsensitiveContains(trimmed)
                || (ep.episodeCode?.localizedCaseInsensitiveContains(trimmed) == true)
                || (ep.overview?.localizedCaseInsensitiveContains(trimmed) == true) {
                textMatches.append(ep)
            }
        }

        let combined = exactMatches + numberPrefixMatches + textMatches
        return (Array(combined.prefix(max(1, limit))), combined.count)
    }
}

struct DetailView: View {
    @EnvironmentObject private var store: AppStore
    @Environment(\.luminoPalette) private var palette

    let item: EmbyMediaItem
    let server: EmbyServer

    @State private var detailedItem: EmbyMediaItem
    @State private var seasons: [EmbyMediaItem] = []
    @State private var selectedSeasonId: String?
    @State private var episodes: [EmbyMediaItem] = []
    @State private var nextUpEpisode: EmbyMediaItem?
    @State private var detailRevision = 0
    @State private var failedDetails: [String] = []
    @State private var collectionOffset = 0
    @State private var collectionHasMore = false
    @State private var collectionLoading = false
    @State private var collectionFailed = false
    @State private var collectionRevision = 0
    @State private var completedCollectionRevision = -1
    @State private var collectionItems: [EmbyMediaItem] = []
    @State private var similarItems: [EmbyMediaItem] = []
    @State private var selectedMediaSourceId: String?
    @State private var isFavorite: Bool
    @State private var isPlayed: Bool
    @State private var favoritePending = false
    @State private var playedPending = false
    @State private var favoriteVersion = 0
    @State private var playedVersion = 0
    @State private var isLoadingEpisodes = false
    @State private var episodeError: String?
    @State private var episodeReloadRevision = 0
    @State private var episodeLoadVersion = 0

    // Fast episode navigation state (ordering, range chunking, instant search/jump)
    @State private var isEpisodesReversed = false
    @State private var selectedChunkIndex = 0
    @State private var episodeSearchQuery = ""
    @State private var highlightedEpisodeId: String?

    private let episodeGridColumns = [GridItem(.adaptive(minimum: 260, maximum: 340), spacing: 12)]
    private let boxSetGridColumns = [GridItem(.adaptive(minimum: 152, maximum: 180), spacing: 18)]

    init(item: EmbyMediaItem, server: EmbyServer) {
        self.item = item
        self.server = server
        _detailedItem = State(initialValue: item)
        _isFavorite = State(initialValue: item.isFavorite)
        _isPlayed = State(initialValue: item.isPlayed)
        _selectedMediaSourceId = State(initialValue: item.mediaSources.first?.id)
    }

    var body: some View {
        let authHeaders = EmbyClient.shared.imageAuthHeaders(for: server)
        ScrollViewReader { scrollProxy in
            ScrollView {
                VStack(alignment: .leading, spacing: 26) {
                    // Full-bleed SenPlayer-style Hero Backdrop Header
                    heroBackdropSection(authHeaders: authHeaders)

                    VStack(alignment: .leading, spacing: 26) {
                        if !failedDetails.isEmpty {
                            HStack {
                                Text("\(failedDetails.joined(separator: "、")) 加载失败").foregroundStyle(palette.warning)
                                Button("重试") { detailRevision &+= 1 }
                            }
                        }
                        // Version / Media source selector (for multi-version movies)
                        if detailedItem.mediaSources.count > 1 {
                            VStack(alignment: .leading, spacing: 10) {
                                SectionHeaderBar(title: "版本选择")
                                ScrollView(.horizontal, showsIndicators: false) {
                                    HStack(spacing: 10) {
                                        ForEach(detailedItem.mediaSources) { src in
                                            let selected = selectedMediaSourceId == src.id
                                            Button {
                                                selectedMediaSourceId = src.id
                                            } label: {
                                                VStack(alignment: .leading, spacing: 3) {
                                                    Text(src.name ?? "版本")
                                                        .font(.system(size: 12.5, weight: .semibold))
                                                        .foregroundStyle(selected ? palette.onPrimary : palette.foreground)
                                                        .lineLimit(1)
                                                    HStack(spacing: 6) {
                                                        if let c = src.container { Text(c.uppercased()) }
                                                        if let b = src.formattedBitrate { Text(b) }
                                                        if let sz = src.formattedSize { Text(sz) }
                                                    }
                                                    .font(.system(size: 10.5))
                                                    .foregroundStyle(selected ? palette.onPrimary.opacity(0.85) : palette.secondaryText)
                                                }
                                                .padding(.horizontal, 12)
                                                .padding(.vertical, 8)
                                                .background(selected ? palette.primary : palette.surfaceSecondary, in: RoundedRectangle(cornerRadius: 10, style: .continuous))
                                            }
                                            .buttonStyle(.plain)
                                        }
                                    }
                                }
                            }
                        }

                        // Collection / BoxSet items
                        if detailedItem.type == "BoxSet" {
                            VStack(alignment: .leading, spacing: 14) {
                                SectionHeaderBar(title: "合集内影片", subtitle: "已加载 \(collectionItems.count) 部 · 按发行时间排序")
                                LazyVGrid(columns: boxSetGridColumns, spacing: 20) {
                                    ForEach(collectionItems) { child in
                                        PosterMediaCard(
                                            item: child,
                                            server: server,
                                            width: 158,
                                            onTap: { store.openDetail(child) },
                                            onQuickPlay: {
                                                Task { await store.playEmbyItem(child, server: server) }
                                            }
                                        )
                                    }
                                }
                                if collectionLoading {
                                    ProgressView().controlSize(.small)
                                } else if collectionHasMore || collectionFailed {
                                    Button(collectionFailed ? "合集加载失败，重试" : "加载更多") {
                                        collectionRevision &+= 1
                                    }
                                }
                            }
                            .task(id: collectionRevision) {
                                if collectionOffset == 0 || collectionLoading || collectionRevision > completedCollectionRevision {
                                    await loadCollectionPage()
                                }
                            }
                        }

                        // Seasons & Episodes (for TV Series or sibling episodes when viewing an Episode)
                        if detailedItem.type == "Series" || !episodes.isEmpty {
                            seasonsAndEpisodesSection(authHeaders: authHeaders, scrollProxy: scrollProxy)
                        }

                        // Cast & Crew pills (lazy + lightweight flat surface, zero CABackdropLayer)
                        if !detailedItem.people.isEmpty {
                            VStack(alignment: .leading, spacing: 12) {
                                SectionHeaderBar(title: "演职员")
                                ScrollView(.horizontal, showsIndicators: false) {
                                    LazyHStack(spacing: 10) {
                                        ForEach(detailedItem.people) { person in
                                            VStack(alignment: .leading, spacing: 2) {
                                                Text(person.name)
                                                    .font(.system(size: 13, weight: .semibold))
                                                    .foregroundStyle(palette.foreground)
                                                if let role = person.role, !role.isEmpty {
                                                    Text(role)
                                                        .font(.system(size: 11))
                                                        .foregroundStyle(palette.secondaryText)
                                                        .lineLimit(1)
                                                } else if let t = person.type {
                                                    Text(t)
                                                        .font(.system(size: 11))
                                                        .foregroundStyle(palette.tertiaryText)
                                                }
                                            }
                                            .padding(.horizontal, 14)
                                            .padding(.vertical, 10)
                                            .luminoSurfaceCard(radius: 12)
                                        }
                                    }
                                    .padding(.vertical, 2)
                                }
                            }
                        }

                        // Similar recommendations (lazy)
                        if !similarItems.isEmpty {
                            VStack(alignment: .leading, spacing: 14) {
                                SectionHeaderBar(title: "相似推荐")
                                ScrollView(.horizontal, showsIndicators: false) {
                                    LazyHStack(spacing: 16) {
                                        ForEach(similarItems) { sim in
                                            PosterMediaCard(
                                                item: sim,
                                                server: server,
                                                width: 148,
                                                onTap: { store.openDetail(sim) },
                                                onQuickPlay: {
                                                    Task { await store.playEmbyItem(sim, server: server) }
                                                }
                                            )
                                        }
                                    }
                                    .padding(.vertical, 4)
                                }
                            }
                        }
                    }
                    .padding(.horizontal, 28)
                    .padding(.bottom, 42)
                }
            }
        }
        .ignoresSafeArea(edges: .top)
        .task(id: detailRevision) {
            await loadFullDetails()
        }
        .task(id: "\(selectedSeasonId ?? "")-\(episodeReloadRevision)") {
            if detailedItem.type == "Series", let seasonId = selectedSeasonId {
                await loadEpisodes(seasonId: seasonId)
            } else {
                isLoadingEpisodes = false
            }
        }
    }

    private func heroBackdropSection(authHeaders: [String: String]) -> some View {
        ZStack(alignment: .bottomLeading) {
            CachedRemoteImage(
                url: EmbyClient.shared.imageURL(server: server, item: detailedItem, kind: .backdrop, maxWidth: 1600),
                headers: authHeaders,
                allowInsecureTLS: server.allowInsecureTLS,
                contentMode: .fill,
                maxPixelSize: 1440
            ) {
                Rectangle().fill(palette.surface)
            }
            .frame(height: 410)
            .clipped()

            // Smooth fusion gradient into app background
            LinearGradient(
                colors: [
                    Color.black.opacity(0.28),
                    Color.black.opacity(0.55),
                    palette.background.opacity(0.95),
                    palette.background
                ],
                startPoint: .top,
                endPoint: .bottom
            )

            VStack(alignment: .leading, spacing: 20) {
                // Back button (single lightweight translucent capsule over hero image)
                Button {
                    store.popDetail()
                } label: {
                    HStack(spacing: 6) {
                        Image(systemName: "chevron.left")
                            .font(.system(size: 12.5, weight: .bold))
                        Text("返回")
                            .font(.system(size: 13, weight: .semibold))
                    }
                    .foregroundStyle(.white)
                    .padding(.horizontal, 13)
                    .padding(.vertical, 7)
                    .background(.ultraThinMaterial, in: Capsule())
                    .overlay(Capsule().strokeBorder(.white.opacity(0.22), lineWidth: 1))
                }
                .buttonStyle(.plain)
                .padding(.top, 38)

                Spacer()

                HStack(alignment: .bottom, spacing: 24) {
                    // Poster artwork
                    CachedRemoteImage(
                        url: EmbyClient.shared.imageURL(server: server, item: detailedItem, kind: .primary, maxWidth: 460),
                        headers: authHeaders,
                        allowInsecureTLS: server.allowInsecureTLS,
                        contentMode: .fill,
                        maxPixelSize: 480
                    ) {
                        ZStack {
                            palette.surface
                            Image(systemName: "film")
                                .font(.system(size: 32))
                                .foregroundStyle(palette.tertiaryText)
                        }
                    }
                    .frame(width: 172, height: 256)
                    .clipShape(RoundedRectangle(cornerRadius: 16, style: .continuous))
                    .overlay(
                        RoundedRectangle(cornerRadius: 16, style: .continuous)
                            .strokeBorder(.white.opacity(0.22), lineWidth: 1)
                    )
                    .shadow(color: .black.opacity(0.55), radius: 22, x: 0, y: 10)

                    // Metadata & CTA
                    VStack(alignment: .leading, spacing: 12) {
                        Text(detailedItem.name)
                            .font(.system(size: 32, weight: .bold))
                            .foregroundStyle(palette.foreground)
                            .lineLimit(2)

                        if let orig = detailedItem.originalTitle, !orig.isEmpty, orig != detailedItem.name {
                            Text(orig)
                                .font(.system(size: 14, weight: .medium))
                                .foregroundStyle(palette.secondaryText)
                        }

                        // Metadata pills
                        HStack(spacing: 8) {
                            if let rating = detailedItem.communityRating, rating > 0 {
                                HStack(spacing: 4) {
                                    Image(systemName: "star.fill").foregroundStyle(palette.glow)
                                    Text(String(format: "%.1f", rating))
                                }
                                .font(.system(size: 12.5, weight: .bold))
                                .foregroundStyle(palette.foreground)
                                .padding(.horizontal, 9)
                                .padding(.vertical, 4)
                                .background(palette.glowSoft, in: Capsule())
                            }
                            if let year = detailedItem.productionYear {
                                metaChip(String(year))
                            }
                            if let official = detailedItem.officialRating, !official.isEmpty {
                                metaChip(official)
                            }
                            if detailedItem.durationSeconds > 60 {
                                metaChip("\(Int(detailedItem.durationSeconds / 60)) 分钟")
                            }
                            ForEach(detailedItem.qualityBadges, id: \.self) { badge in
                                Text(badge)
                                    .font(.system(size: 11, weight: .bold, design: .monospaced))
                                    .foregroundStyle(palette.primary)
                                    .padding(.horizontal, 8)
                                    .padding(.vertical, 4)
                                    .background(palette.primarySoft, in: Capsule())
                            }
                        }

                        if !detailedItem.genres.isEmpty {
                            Text(detailedItem.genres.joined(separator: "  ·  "))
                                .font(.system(size: 12.5, weight: .medium))
                                .foregroundStyle(palette.secondaryText)
                        }

                        if let overview = detailedItem.overview, !overview.isEmpty {
                            Text(overview)
                                .font(.system(size: 13.5))
                                .foregroundStyle(palette.secondaryText)
                                .lineLimit(4)
                                .frame(maxWidth: 680, alignment: .leading)
                        }

                        // Action Buttons
                        HStack(spacing: 12) {
                            Button {
                                Task {
                                    await launchPrimaryPlayback()
                                }
                            } label: {
                                HStack(spacing: 8) {
                                    Image(systemName: "play.fill")
                                    Text(playButtonTitle)
                                }
                            }
                            .buttonStyle(LuminoPrimaryButtonStyle())

                            Button {
                                toggleFavorite()
                            } label: {
                                HStack(spacing: 6) {
                                    Image(systemName: isFavorite ? "heart.fill" : "heart")
                                        .foregroundStyle(isFavorite ? palette.danger : palette.foreground)
                                    Text(isFavorite ? "已收藏" : "收藏")
                                }
                            }
                            .buttonStyle(LuminoGlassButtonStyle())
                            .disabled(favoritePending)

                            Button {
                                togglePlayed()
                            } label: {
                                HStack(spacing: 6) {
                                    Image(systemName: isPlayed ? "checkmark.circle.fill" : "checkmark.circle")
                                        .foregroundStyle(isPlayed ? palette.success : palette.foreground)
                                    Text(isPlayed ? "已看" : "标记已看")
                                }
                            }
                            .buttonStyle(LuminoGlassButtonStyle())
                            .disabled(playedPending)
                        }
                        .padding(.top, 4)
                    }
                }
            }
            .padding(.horizontal, 28)
            .padding(.bottom, 16)
        }
        .frame(height: 410)
    }

    /// Single source of truth shared between CTA title and actual playback target (P1-09).
    private var primarySeriesTargetEpisode: EmbyMediaItem? {
        guard detailedItem.type == "Series" else { return nil }
        if let nextUp = nextUpEpisode {
            return nextUp
        }
        if let resuming = episodes.first(where: { $0.canResume }) {
            return resuming
        }
        return episodes.first
    }

    /// Active watch target within the currently loaded season (NextUp or resuming episode).
    private var currentSeasonResumeEpisode: EmbyMediaItem? {
        if let nextUp = nextUpEpisode, episodes.contains(where: { $0.id == nextUp.id }) {
            return nextUp
        }
        return episodes.first(where: { $0.canResume })
    }

    private var playButtonTitle: String {
        if detailedItem.type == "BoxSet" {
            return "播放合集首部"
        }
        if detailedItem.type == "Series" {
            if let ep = primarySeriesTargetEpisode {
                let code = ep.episodeCode ?? ep.name
                return ep.canResume ? "续播 \(code)" : "播放 \(code)"
            }
            return "播放剧集"
        }
        if detailedItem.canResume {
            return "继续播放"
        }
        return "立即播放"
    }

    private func launchPrimaryPlayback() async {
        if detailedItem.type == "Series", let targetEp = primarySeriesTargetEpisode {
            let matchingPlaylist = episodes.contains(where: { $0.id == targetEp.id }) ? episodes : []
            await store.playEmbyItem(
                targetEp,
                server: server,
                mediaSourceId: nil,
                playlist: matchingPlaylist
            )
        } else {
            await store.playEmbyItem(
                detailedItem,
                server: server,
                mediaSourceId: selectedMediaSourceId,
                playlist: episodes
            )
        }
    }

    private func metaChip(_ text: String) -> some View {
        Text(text)
            .font(.system(size: 12, weight: .medium))
            .foregroundStyle(palette.foreground)
            .padding(.horizontal, 9)
            .padding(.vertical, 4)
            .background(palette.surfaceSecondary, in: Capsule())
    }

    // MARK: - Seasons & Episodes (Fast Chunked Grid + Quick Jump)

    private func seasonsAndEpisodesSection(
        authHeaders: [String: String],
        scrollProxy: ScrollViewProxy
    ) -> some View {
        let ordered = EpisodeNavigator.ordered(episodes, reversed: isEpisodesReversed)
        let chunks = EpisodeNavigator.chunks(for: ordered)
        let trimmedQuery = episodeSearchQuery.trimmingCharacters(in: .whitespacesAndNewlines)
        let isFiltering = !trimmedQuery.isEmpty

        let visibleResult: (items: [EmbyMediaItem], totalMatches: Int) = {
            if isFiltering {
                let filtered = EpisodeNavigator.filter(ordered, query: trimmedQuery, limit: 100)
                return (filtered.matches, filtered.totalMatches)
            }
            if !chunks.isEmpty {
                let safeIdx = max(0, min(selectedChunkIndex, chunks.count - 1))
                let slice = Array(ordered[chunks[safeIdx].range])
                return (slice, ordered.count)
            }
            return (ordered, ordered.count)
        }()

        let activeHighlightId = highlightedEpisodeId ?? currentSeasonResumeEpisode?.id

        return VStack(alignment: .leading, spacing: 14) {
            // Header + Fast Navigation Controls
            HStack(spacing: 10) {
                SectionHeaderBar(title: "选集", subtitle: episodes.isEmpty ? nil : "共 \(episodes.count) 集")

                if !episodes.isEmpty && !isLoadingEpisodes {
                    HStack(spacing: 8) {
                        // Quick jump to NextUp / resuming episode in this season
                        if let resumeEp = currentSeasonResumeEpisode, episodes.count > 12 {
                            Button {
                                jumpToEpisode(resumeEp, ordered: ordered, chunks: chunks, scrollProxy: scrollProxy)
                            } label: {
                                HStack(spacing: 4) {
                                    Image(systemName: "scope")
                                        .font(.system(size: 11, weight: .semibold))
                                    Text("定位 \(resumeEp.episodeCode ?? "续播")")
                                        .font(.system(size: 12, weight: .medium))
                                        .lineLimit(1)
                                }
                                .foregroundStyle(palette.foreground)
                                .padding(.horizontal, 10)
                                .padding(.vertical, 5.5)
                                .background(palette.surfaceSecondary, in: Capsule())
                                .overlay(Capsule().strokeBorder(palette.border, lineWidth: 0.75))
                                .fixedSize(horizontal: true, vertical: false)
                            }
                            .buttonStyle(.plain)
                        }

                        // Quick jump to latest episode
                        if let latestEp = episodes.last, episodes.count > 12 {
                            Button {
                                jumpToEpisode(latestEp, ordered: ordered, chunks: chunks, scrollProxy: scrollProxy)
                            } label: {
                                HStack(spacing: 4) {
                                    Image(systemName: "arrow.down.to.line")
                                        .font(.system(size: 11, weight: .semibold))
                                    Text("最新")
                                        .font(.system(size: 12, weight: .medium))
                                }
                                .foregroundStyle(palette.foreground)
                                .padding(.horizontal, 10)
                                .padding(.vertical, 5.5)
                                .background(palette.surfaceSecondary, in: Capsule())
                                .overlay(Capsule().strokeBorder(palette.border, lineWidth: 0.75))
                            }
                            .buttonStyle(.plain)
                            .help("快速定位到最新一集")
                        }

                        // Reverse order toggle (puts newest episodes first)
                        if episodes.count > 1 {
                            Button {
                                isEpisodesReversed.toggle()
                                selectedChunkIndex = 0
                                highlightedEpisodeId = nil
                            } label: {
                                HStack(spacing: 4) {
                                    Image(systemName: isEpisodesReversed ? "arrow.up" : "arrow.down")
                                        .font(.system(size: 10.5, weight: .bold))
                                    Text(isEpisodesReversed ? "倒序" : "正序")
                                        .font(.system(size: 12, weight: .medium))
                                }
                                .foregroundStyle(isEpisodesReversed ? palette.onPrimary : palette.foreground)
                                .padding(.horizontal, 10)
                                .padding(.vertical, 5.5)
                                .background(isEpisodesReversed ? palette.primary : palette.surfaceSecondary, in: Capsule())
                                .overlay(Capsule().strokeBorder(isEpisodesReversed ? Color.clear : palette.border, lineWidth: 0.75))
                            }
                            .buttonStyle(.plain)
                            .help("切换正序 / 倒序（最新在前）")
                        }

                        // Compact jump/search input for long series (> 24 episodes)
                        if episodes.count > 24 {
                            HStack(spacing: 6) {
                                Image(systemName: "magnifyingglass")
                                    .font(.system(size: 11))
                                    .foregroundStyle(palette.tertiaryText)
                                TextField("跳集/搜标题，如 1200", text: $episodeSearchQuery)
                                    .textFieldStyle(.plain)
                                    .font(.system(size: 12))
                                    .foregroundStyle(palette.foreground)
                                    .frame(width: 145)
                                    .onSubmit {
                                        if let first = visibleResult.items.first {
                                            highlightedEpisodeId = first.id
                                            withAnimation(.easeOut(duration: 0.18)) {
                                                scrollProxy.scrollTo("ep-\(first.id)", anchor: .center)
                                            }
                                        }
                                    }
                                if !episodeSearchQuery.isEmpty {
                                    Button {
                                        episodeSearchQuery = ""
                                    } label: {
                                        Image(systemName: "xmark.circle.fill")
                                            .font(.system(size: 11.5))
                                            .foregroundStyle(palette.tertiaryText)
                                    }
                                    .buttonStyle(.plain)
                                }
                            }
                            .padding(.horizontal, 10)
                            .padding(.vertical, 5.5)
                            .background(palette.surfaceSecondary, in: Capsule())
                            .overlay(Capsule().strokeBorder(palette.border, lineWidth: 0.75))
                        }
                    }
                }
            }

            // Season switcher
            if !seasons.isEmpty {
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 8) {
                        ForEach(seasons) { season in
                            let selected = selectedSeasonId == season.id
                            Button {
                                selectedSeasonId = season.id
                            } label: {
                                Text(season.name)
                                    .font(.system(size: 13, weight: selected ? .bold : .medium))
                                    .foregroundStyle(selected ? palette.onPrimary : palette.foreground)
                                    .padding(.horizontal, 14)
                                    .padding(.vertical, 7)
                                    .background(selected ? palette.primary : palette.surfaceSecondary, in: Capsule())
                            }
                            .buttonStyle(.plain)
                        }
                    }
                }
            }

            // Range chunk bar for long series (> 60 episodes, 100 episodes per range)
            if !chunks.isEmpty && !isFiltering && !isLoadingEpisodes {
                ScrollViewReader { chunkProxy in
                    ScrollView(.horizontal, showsIndicators: false) {
                        HStack(spacing: 7) {
                            ForEach(chunks) { chunk in
                                let active = chunk.id == min(selectedChunkIndex, chunks.count - 1)
                                Button {
                                    selectedChunkIndex = chunk.id
                                    highlightedEpisodeId = nil
                                } label: {
                                    Text(chunk.label)
                                        .font(.system(size: 12, weight: active ? .bold : .medium, design: .monospaced))
                                        .foregroundStyle(active ? palette.onPrimary : palette.secondaryText)
                                        .padding(.horizontal, 11)
                                        .padding(.vertical, 5.5)
                                        .background(
                                            active ? palette.primary : palette.surfaceSecondary,
                                            in: RoundedRectangle(cornerRadius: 8, style: .continuous)
                                        )
                                        .overlay(
                                            RoundedRectangle(cornerRadius: 8, style: .continuous)
                                                .strokeBorder(active ? Color.clear : palette.border, lineWidth: 0.75)
                                        )
                                }
                                .buttonStyle(.plain)
                                .id("chunk-\(chunk.id)")
                            }
                        }
                    }
                    .onChange(of: selectedChunkIndex) { _, idx in
                        withAnimation(.easeOut(duration: 0.18)) {
                            chunkProxy.scrollTo("chunk-\(idx)", anchor: .center)
                        }
                    }
                }
            }

            if isFiltering && !isLoadingEpisodes {
                HStack(spacing: 8) {
                    Text(visibleResult.totalMatches == 0
                         ? "未找到包含「\(trimmedQuery)」的分集"
                         : (visibleResult.totalMatches > visibleResult.items.count
                            ? "找到 \(visibleResult.totalMatches) 集，已展示前 \(visibleResult.items.count) 集"
                            : "找到 \(visibleResult.totalMatches) 集"))
                        .font(.system(size: 12))
                        .foregroundStyle(palette.secondaryText)
                    Spacer()
                }
            }

            if isLoadingEpisodes {
                ProgressView("加载分集中...")
                    .tint(palette.primary)
                    .padding(.vertical, 24)
            } else if let episodeError {
                HStack(spacing: 8) {
                    Image(systemName: "exclamationmark.triangle.fill")
                        .foregroundStyle(palette.warning)
                    Text("分集加载失败：\(episodeError)")
                        .font(.system(size: 13))
                        .foregroundStyle(palette.secondaryText)
                    Spacer()
                    if selectedSeasonId != nil {
                        Button("重试") {
                            episodeReloadRevision &+= 1
                        }
                        .buttonStyle(LuminoGlassButtonStyle(compact: true))
                    }
                }
                .padding(12)
                .luminoSurfaceCard(radius: 12)
            } else if episodes.isEmpty {
                Text("当前季暂无可播放分集")
                    .font(.system(size: 13))
                    .foregroundStyle(palette.tertiaryText)
                    .padding(.vertical, 12)
            } else {
                LazyVGrid(columns: episodeGridColumns, spacing: 12) {
                    ForEach(visibleResult.items) { ep in
                        EpisodeGridCard(
                            ep: ep,
                            server: server,
                            authHeaders: authHeaders,
                            isHighlighted: activeHighlightId == ep.id
                        ) {
                            // Always pass full season episodes so auto-play next episode crosses chunk boundaries cleanly
                            Task {
                                await store.playEmbyItem(ep, server: server, playlist: episodes)
                            }
                        }
                        .id("ep-\(ep.id)")
                    }
                }
            }
        }
    }

    private func jumpToEpisode(
        _ target: EmbyMediaItem,
        ordered: [EmbyMediaItem],
        chunks: [EpisodeNavigator.RangeChunk],
        scrollProxy: ScrollViewProxy
    ) {
        episodeSearchQuery = ""
        highlightedEpisodeId = target.id
        if let chunkIdx = EpisodeNavigator.chunkIndex(containingEpisodeId: target.id, in: chunks, orderedEpisodes: ordered) {
            selectedChunkIndex = chunkIdx
        }
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.05) {
            withAnimation(.easeOut(duration: 0.22)) {
                scrollProxy.scrollTo("ep-\(target.id)", anchor: .center)
            }
        }
    }

    private func alignInitialEpisodeChunk(for loadedEpisodes: [EmbyMediaItem]) {
        episodeSearchQuery = ""
        highlightedEpisodeId = nil
        let ordered = EpisodeNavigator.ordered(loadedEpisodes, reversed: isEpisodesReversed)
        let chunks = EpisodeNavigator.chunks(for: ordered)
        guard !chunks.isEmpty else {
            selectedChunkIndex = 0
            return
        }
        if let target = currentSeasonResumeEpisode,
           let idx = EpisodeNavigator.chunkIndex(containingEpisodeId: target.id, in: chunks, orderedEpisodes: ordered) {
            selectedChunkIndex = idx
        } else {
            selectedChunkIndex = 0
        }
    }

    // MARK: - Data Loading & Sync

    private func loadCollectionPage() async {
        guard !Task.isCancelled else { return }
        let revision = collectionRevision
        let start = collectionOffset
        collectionLoading = true
        defer { if revision == collectionRevision { collectionLoading = false } }
        collectionFailed = false
        do {
            let page = try await EmbyClient.shared.fetchBoxSetPage(server: server, boxSetId: item.id, start: start)
            guard !Task.isCancelled, revision == collectionRevision, start == collectionOffset else { return }
            var seen = Set(collectionItems.map(\.id))
            let fresh = page.items.filter { seen.insert($0.id).inserted }
            collectionItems.append(contentsOf: fresh)
            collectionOffset = page.nextOffset
            collectionHasMore = page.hasMore && page.nextOffset > start && (!fresh.isEmpty || page.items.isEmpty)
        } catch {
            guard !Task.isCancelled, revision == collectionRevision else { return }
            collectionFailed = true
        }
        completedCollectionRevision = revision
    }

    private func loadFullDetails() async {
        failedDetails = []
        var failures: [String] = []
        let favoriteAtStart = favoriteVersion
        let playedAtStart = playedVersion
        // If user tapped an Episode from Resume, jump into full detail and also fetch sibling episodes
        if let full = try? await EmbyClient.shared.fetchItemDetail(server: server, itemId: item.id) {
            guard !Task.isCancelled else { return }
            detailedItem = full
            if !favoritePending && favoriteAtStart == favoriteVersion { isFavorite = full.isFavorite }
            if !playedPending && playedAtStart == playedVersion { isPlayed = full.isPlayed }
            // Preserve user's currently chosen version if it still exists in fresh details (P1-07)
            if let existingChoice = selectedMediaSourceId,
               full.mediaSources.contains(where: { $0.id == existingChoice }) {
                selectedMediaSourceId = existingChoice
            } else {
                selectedMediaSourceId = full.mediaSources.first?.id
            }
        } else {
            failures.append("影片详情")
        }

        guard !Task.isCancelled else { return }

        if detailedItem.type == "Series" {
            async let seasonsTask = EmbyClient.shared.fetchSeasons(server: server, seriesId: detailedItem.id)
            async let nextUpTask = EmbyClient.shared.fetchNextUp(server: server, seriesId: detailedItem.id)

            let sList = try? await seasonsTask
            let nextList = try? await nextUpTask
            guard !Task.isCancelled else { return }

            if let nextList { nextUpEpisode = nextList.first } else { failures.append("下一集") }
            if let sList {
                seasons = sList
                if !sList.contains(where: { $0.id == selectedSeasonId }) {
                    selectedSeasonId = sList.first(where: { $0.id == nextUpEpisode?.seasonId })?.id ?? sList.first?.id
                }
            } else { failures.append("季列表") }
        } else if detailedItem.type == "Episode", let sid = detailedItem.seriesId, let seasonId = detailedItem.seasonId {
            if let fetched = try? await EmbyClient.shared.fetchEpisodes(server: server, seriesId: sid, seasonId: seasonId) {
                guard !Task.isCancelled else { return }
                episodes = fetched
                let ordered = EpisodeNavigator.ordered(fetched, reversed: isEpisodesReversed)
                let chunks = EpisodeNavigator.chunks(for: ordered)
                if let idx = EpisodeNavigator.chunkIndex(containingEpisodeId: detailedItem.id, in: chunks, orderedEpisodes: ordered) {
                    selectedChunkIndex = idx
                    highlightedEpisodeId = detailedItem.id
                } else {
                    selectedChunkIndex = 0
                }
            } else { failures.append("同季剧集") }
        }

        guard !Task.isCancelled else { return }
        let similar = try? await EmbyClient.shared.fetchSimilar(server: server, itemId: detailedItem.id, limit: 12)
        guard !Task.isCancelled else { return }
        if let similar { similarItems = similar } else { failures.append("相关推荐") }
        failedDetails = failures
    }

    private func loadEpisodes(seasonId: String) async {
        episodeLoadVersion &+= 1
        let version = episodeLoadVersion
        episodes = []
        isLoadingEpisodes = true
        episodeError = nil
        defer {
            if version == episodeLoadVersion {
                isLoadingEpisodes = false
            }
        }
        do {
            let fetched = try await EmbyClient.shared.fetchEpisodes(server: server, seriesId: detailedItem.id, seasonId: seasonId)
            guard !Task.isCancelled, version == episodeLoadVersion, selectedSeasonId == seasonId else { return }
            episodes = fetched
            alignInitialEpisodeChunk(for: fetched)
        } catch is CancellationError {
            return
        } catch let err as URLError where err.code == .cancelled {
            return
        } catch {
            guard !Task.isCancelled, version == episodeLoadVersion, selectedSeasonId == seasonId else { return }
            episodeError = error.localizedDescription
        }
    }

    private func toggleFavorite() {
        guard !favoritePending else { return }
        favoritePending = true
        favoriteVersion += 1
        let next = !isFavorite
        isFavorite = next
        Task {
            defer { favoritePending = false }
            do {
                try await EmbyClient.shared.setFavorite(server: server, itemId: detailedItem.id, isFavorite: next)
                store.showToast(next ? "已加入 Emby 收藏" : "已取消收藏")
                await store.refreshFavorites()
            } catch {
                isFavorite = !next
                store.showToast("操作失败：\(error.localizedDescription)")
            }
        }
    }

    private func togglePlayed() {
        guard !playedPending else { return }
        playedPending = true
        playedVersion += 1
        let next = !isPlayed
        isPlayed = next
        Task {
            defer { playedPending = false }
            do {
                try await EmbyClient.shared.setPlayed(server: server, itemId: detailedItem.id, isPlayed: next)
                store.showToast(next ? "已标记为已看" : "已标记为未看")
                await store.refreshHome()
            } catch {
                isPlayed = !next
                store.showToast("操作失败：\(error.localizedDescription)")
            }
        }
    }
}

/// Lightweight fixed-height episode card: zero CABackdropLayer blur, zero offscreen shadow, zero GeometryReader.
private struct EpisodeGridCard: View {
    @Environment(\.luminoPalette) private var palette
    let ep: EmbyMediaItem
    let server: EmbyServer
    let authHeaders: [String: String]
    let isHighlighted: Bool
    let onPlay: () -> Void

    var body: some View {
        Button(action: onPlay) {
            HStack(spacing: 12) {
                ZStack(alignment: .bottomLeading) {
                    CachedRemoteImage(
                        url: EmbyClient.shared.imageURL(server: server, item: ep, kind: .thumb, maxWidth: 320),
                        headers: authHeaders,
                        allowInsecureTLS: server.allowInsecureTLS,
                        contentMode: .fill,
                        maxPixelSize: 280
                    ) {
                        ZStack {
                            palette.backgroundElevated
                            Image(systemName: "play.fill")
                                .foregroundStyle(palette.tertiaryText)
                        }
                    }
                    .frame(width: 128, height: 74)
                    .clipped()

                    if ep.progressFraction > 0.01 {
                        let frac = max(0, min(1, ep.progressFraction))
                        ZStack(alignment: .leading) {
                            Rectangle().fill(Color.black.opacity(0.45))
                            Rectangle()
                                .fill(palette.primary)
                                .scaleEffect(x: frac, y: 1, anchor: .leading)
                        }
                        .frame(height: 3.5)
                    }
                }
                .frame(width: 128, height: 74)
                .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))

                VStack(alignment: .leading, spacing: 4) {
                    HStack(spacing: 6) {
                        Text(ep.episodeCode ?? "第 \(ep.indexNumber ?? 1) 集")
                            .font(.system(size: 11, weight: .bold, design: .monospaced))
                            .foregroundStyle(palette.primary)
                        if ep.isPlayed {
                            Image(systemName: "checkmark.circle.fill")
                                .font(.system(size: 11))
                                .foregroundStyle(palette.success)
                        }
                    }
                    Text(ep.name)
                        .font(.system(size: 13.5, weight: .semibold))
                        .foregroundStyle(palette.foreground)
                        .lineLimit(1)
                    if let ov = ep.overview, !ov.isEmpty {
                        Text(ov)
                            .font(.system(size: 11.5))
                            .foregroundStyle(palette.secondaryText)
                            .lineLimit(2)
                    } else if ep.durationSeconds > 60 {
                        Text("\(Int(ep.durationSeconds / 60)) 分钟")
                            .font(.system(size: 11.5))
                            .foregroundStyle(palette.tertiaryText)
                    }
                }
                Spacer(minLength: 0)
            }
            .padding(10)
            .frame(height: 94)
            .luminoSurfaceCard(radius: 13, highlighted: isHighlighted)
            .contentShape(RoundedRectangle(cornerRadius: 13, style: .continuous))
        }
        .buttonStyle(.plain)
    }
}
