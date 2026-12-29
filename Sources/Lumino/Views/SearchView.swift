import SwiftUI

enum SearchScope: String, CaseIterable, Identifiable {
    case all
    case movies
    case series
    case collections
    case episodes

    var id: String { rawValue }

    var label: String {
        switch self {
        case .all: return "全部"
        case .movies: return "电影与视频"
        case .series: return "剧集"
        case .collections: return "合集"
        case .episodes: return "单集"
        }
    }

    var embyItemTypes: String {
        switch self {
        case .all: return "Series,Movie,BoxSet,Video"
        case .movies: return "Movie,Video"
        case .series: return "Series"
        case .collections: return "BoxSet"
        case .episodes: return "Episode"
        }
    }

    var unitLabel: String {
        switch self {
        case .all: return "条结果"
        case .movies: return "部影片"
        case .series: return "部剧集"
        case .collections: return "个合集"
        case .episodes: return "集"
        }
    }
}

enum SearchSortOption: String, CaseIterable, Identifiable {
    case relevance
    case yearDesc
    case yearAsc
    case ratingDesc
    case dateCreatedDesc
    case nameAsc

    var id: String { rawValue }

    var label: String {
        switch self {
        case .relevance: return "默认相关"
        case .yearDesc: return "年份（新 → 旧）"
        case .yearAsc: return "年份（旧 → 新）"
        case .ratingDesc: return "评分最高"
        case .dateCreatedDesc: return "最新入库"
        case .nameAsc: return "按名称"
        }
    }

    var sortBy: String? {
        switch self {
        case .relevance: return nil
        case .yearDesc, .yearAsc: return "PremiereDate,ProductionYear,SortName"
        case .ratingDesc: return "CommunityRating,SortName"
        case .dateCreatedDesc: return "DateCreated"
        case .nameAsc: return "SortName"
        }
    }

    var sortOrder: String? {
        switch self {
        case .relevance: return nil
        case .yearDesc, .ratingDesc, .dateCreatedDesc: return "Descending"
        case .yearAsc, .nameAsc: return "Ascending"
        }
    }
}

@MainActor
final class SearchSession: ObservableObject {
    @Published var query: String = ""
    @Published var scope: SearchScope = .all
    @Published var sortOption: SearchSortOption = .relevance
    @Published var selectedLibraryId: String? = nil

    // Grouped buckets for .all
    @Published var seriesItems: [EmbyMediaItem] = []
    @Published var seriesTotal: Int = 0
    @Published var seriesLowerBound = false
    @Published var seriesHasMore: Bool = false
    @Published var movieItems: [EmbyMediaItem] = []
    @Published var movieTotal: Int = 0
    @Published var movieLowerBound = false
    @Published var movieHasMore: Bool = false
    @Published var collectionItems: [EmbyMediaItem] = []
    @Published var collectionTotal: Int = 0
    @Published var collectionLowerBound = false
    @Published var collectionHasMore: Bool = false
    @Published var fallbackEpisodeItems: [EmbyMediaItem] = []
    @Published var fallbackEpisodeTotal: Int = 0
    @Published var fallbackEpisodeLowerBound = false
    @Published var fallbackEpisodeHasMore: Bool = false

    // Single-type paginated list for .movies / .series / .collections / .episodes
    @Published var singleItems: [EmbyMediaItem] = []
    private var nextOffset = 0
    @Published var singleTotal: Int = 0
    @Published var singleLowerBound = false
    @Published var singleHasMore: Bool = false

    @Published var isSearching: Bool = false
    @Published var isLoadingMore: Bool = false
    @Published var hasSearched: Bool = false
    @Published var loadedScope: SearchScope? = nil
    @Published var errorText: String? = nil
    @Published var partialWarningText: String? = nil
    @Published var loadMoreErrorText: String? = nil
    @Published var lastSearchedTerm: String = ""

    private var queryVersion: UInt64 = 0
    private var searchTask: Task<Void, Never>?
    private var loadMoreTask: Task<Void, Never>?
    private var skipNextDebounceQuery: String?

    // Preserve raw server order so switching sort options (including back to .relevance)
    // is deterministic and instant when all results are already loaded.
    private var rawSeriesItems: [EmbyMediaItem] = []
    private var rawMovieItems: [EmbyMediaItem] = []
    private var rawCollectionItems: [EmbyMediaItem] = []
    private var rawFallbackEpisodeItems: [EmbyMediaItem] = []
    private var rawSingleItems: [EmbyMediaItem] = []

    func applyImmediateQuery(_ term: String, server: EmbyServer?) {
        skipNextDebounceQuery = term
        query = term
        triggerSearch(server: server, immediate: true)
    }

    func consumeSkipDebounce(for newValue: String) -> Bool {
        if skipNextDebounceQuery == newValue {
            skipNextDebounceQuery = nil
            return true
        }
        return false
    }

    var hasAnyGroupedResults: Bool {
        !seriesItems.isEmpty || !movieItems.isEmpty || !collectionItems.isEmpty || !fallbackEpisodeItems.isEmpty
    }

    var groupedPrimaryTotal: Int {
        seriesTotal + movieTotal + collectionTotal
    }

    var displayLowerBound: Bool {
        scope == .all ? (seriesLowerBound || movieLowerBound || collectionLowerBound || fallbackEpisodeLowerBound) : singleLowerBound
    }

    var currentDisplayTotal: Int {
        if scope == .all {
            return groupedPrimaryTotal > 0 ? groupedPrimaryTotal : fallbackEpisodeTotal
        }
        return singleTotal
    }

    func clearQuery() {
        searchTask?.cancel()
        loadMoreTask?.cancel()
        query = ""
        clearResults()
    }

    func resetForServerChange() {
        searchTask?.cancel()
        loadMoreTask?.cancel()
        selectedLibraryId = nil
        clearResults()
    }

    private func clearResults() {
        queryVersion &+= 1
        rawSeriesItems = []
        rawMovieItems = []
        rawCollectionItems = []
        rawFallbackEpisodeItems = []
        rawSingleItems = []
        seriesItems = []
        seriesTotal = 0
        seriesLowerBound = false
        seriesHasMore = false
        movieItems = []
        movieTotal = 0
        movieLowerBound = false
        movieHasMore = false
        collectionItems = []
        collectionTotal = 0
        collectionLowerBound = false
        collectionHasMore = false
        fallbackEpisodeItems = []
        fallbackEpisodeTotal = 0
        fallbackEpisodeLowerBound = false
        fallbackEpisodeHasMore = false
        singleItems = []
        singleTotal = 0
        singleLowerBound = false
        singleHasMore = false
        hasSearched = false
        loadedScope = nil
        isSearching = false
        isLoadingMore = false
        errorText = nil
        partialWarningText = nil
        loadMoreErrorText = nil
        lastSearchedTerm = ""
    }

    func triggerSearch(server: EmbyServer?, immediate: Bool) {
        queryVersion &+= 1
        let version = queryVersion
        isLoadingMore = false
        searchTask?.cancel()
        loadMoreTask?.cancel()

        let term = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !term.isEmpty else {
            clearResults()
            return
        }
        guard let server else { return }

        let activeScope = scope
        let activeSort = sortOption
        let activeLibrary = selectedLibraryId

        // Gate pagination immediately, including during the debounce interval.
        isSearching = true
        searchTask = Task { [weak self] in
            guard let self else { return }
            if !immediate {
                try? await Task.sleep(nanoseconds: 320_000_000)
            }
            guard !Task.isCancelled, version == self.queryVersion else { return }

            self.isLoadingMore = false
            self.errorText = nil
            self.partialWarningText = nil
            self.loadMoreErrorText = nil

            if activeScope == .all {
                async let seriesRes = Self.safeSearch(
                    server: server,
                    term: term,
                    parentId: activeLibrary,
                    types: "Series",
                    sortBy: activeSort.sortBy,
                    sortOrder: activeSort.sortOrder,
                    startIndex: 0,
                    limit: 24
                )
                async let movieRes = Self.safeSearch(
                    server: server,
                    term: term,
                    parentId: activeLibrary,
                    types: SearchScope.movies.embyItemTypes,
                    sortBy: activeSort.sortBy,
                    sortOrder: activeSort.sortOrder,
                    startIndex: 0,
                    limit: 48
                )
                async let boxSetRes = Self.safeSearch(
                    server: server,
                    term: term,
                    parentId: activeLibrary,
                    types: "BoxSet",
                    sortBy: activeSort.sortBy,
                    sortOrder: activeSort.sortOrder,
                    startIndex: 0,
                    limit: 18
                )

                let (sOutcome, mOutcome, bOutcome) = await (seriesRes, movieRes, boxSetRes)
                guard !Task.isCancelled, version == self.queryVersion else { return }

                var failedBuckets: [String] = []
                var firstErrorMessage: String? = nil
                var sItems: [EmbyMediaItem] = []
                var sTotal = 0
                var sLower = false
                var sMore = false
                var mItems: [EmbyMediaItem] = []
                var mTotal = 0
                var mLower = false
                var mMore = false
                var bItems: [EmbyMediaItem] = []
                var bTotal = 0
                var bLower = false
                var bMore = false

                switch sOutcome {
                case .success(let res):
                    sItems = res.items
                    sTotal = max(res.totalCount, res.items.count)
                    sLower = res.isLowerBound
                    sMore = res.hasMore
                case .failure(let err):
                    failedBuckets.append("剧集")
                    firstErrorMessage = firstErrorMessage ?? err.localizedDescription
                }

                switch mOutcome {
                case .success(let res):
                    mItems = res.items
                    mTotal = max(res.totalCount, res.items.count)
                    mLower = res.isLowerBound
                    mMore = res.hasMore
                case .failure(let err):
                    failedBuckets.append("电影与视频")
                    firstErrorMessage = firstErrorMessage ?? err.localizedDescription
                }

                switch bOutcome {
                case .success(let res):
                    bItems = res.items
                    bTotal = max(res.totalCount, res.items.count)
                    bLower = res.isLowerBound
                    bMore = res.hasMore
                case .failure(let error):
                    failedBuckets.append("合集")
                    firstErrorMessage = firstErrorMessage ?? error.localizedDescription
                }

                let bothCoreFailed = failedBuckets.count == 3
                var coreError = bothCoreFailed ? firstErrorMessage : nil
                let partialWarn: String? = (!bothCoreFailed && !failedBuckets.isEmpty)
                    ? "部分分类（\(failedBuckets.joined(separator: "、"))）加载失败：\(firstErrorMessage ?? "网络异常")"
                    : nil

                var fbEpItems: [EmbyMediaItem] = []
                var fbEpTotal = 0
                var fbEpLower = false
                var fbEpMore = false
                if coreError == nil && sItems.isEmpty && mItems.isEmpty && bItems.isEmpty {
                    let epOutcome = await Self.safeSearch(
                        server: server,
                        term: term,
                        parentId: activeLibrary,
                        types: "Episode",
                        sortBy: activeSort.sortBy,
                        sortOrder: activeSort.sortOrder,
                        startIndex: 0,
                        limit: 24
                    )
                    guard !Task.isCancelled, version == self.queryVersion else { return }
                    if case .success(let res) = epOutcome {
                        fbEpItems = res.items
                        fbEpTotal = max(res.totalCount, res.items.count)
                        fbEpLower = res.isLowerBound
                        fbEpMore = res.hasMore
                    } else if case .failure(let error) = epOutcome {
                        coreError = error.localizedDescription
                    }
                }

                self.rawSeriesItems = sItems
                self.rawMovieItems = mItems
                self.rawCollectionItems = bItems
                self.rawFallbackEpisodeItems = fbEpItems

                let currentSort = self.sortOption
                self.seriesItems = Self.sortItems(sItems, by: currentSort, term: term)
                self.seriesTotal = sTotal
                self.seriesLowerBound = sLower
                self.seriesHasMore = sMore
                self.movieItems = Self.sortItems(mItems, by: currentSort, term: term)
                self.movieTotal = mTotal
                self.movieLowerBound = mLower
                self.movieHasMore = mMore
                self.collectionItems = Self.sortItems(bItems, by: currentSort, term: term)
                self.collectionTotal = bTotal
                self.collectionLowerBound = bLower
                self.collectionHasMore = bMore
                self.fallbackEpisodeItems = Self.sortItems(fbEpItems, by: currentSort, term: term)
                self.fallbackEpisodeTotal = fbEpTotal
                self.fallbackEpisodeLowerBound = fbEpLower
                self.fallbackEpisodeHasMore = fbEpMore
                self.errorText = coreError
                self.partialWarningText = partialWarn
                self.lastSearchedTerm = term
                self.loadedScope = .all
                self.hasSearched = true
                self.isSearching = false
            } else {
                let pageSize = activeScope == .episodes ? 40 : 60
                let outcome = await Self.safeSearch(
                    server: server,
                    term: term,
                    parentId: activeLibrary,
                    types: activeScope.embyItemTypes,
                    sortBy: activeSort.sortBy,
                    sortOrder: activeSort.sortOrder,
                    startIndex: 0,
                    limit: pageSize
                )
                guard !Task.isCancelled, version == self.queryVersion else { return }

                switch outcome {
                case .success(let res):
                    self.rawSingleItems = res.items
                    self.singleItems = Self.sortItems(res.items, by: self.sortOption, term: term)
                    self.singleTotal = max(res.totalCount, res.items.count)
                    self.singleLowerBound = res.isLowerBound
                    self.nextOffset = res.nextOffset
                    self.singleHasMore = res.hasMore
                    self.errorText = nil
                case .failure(let err):
                    self.rawSingleItems = []
                    self.singleItems = []
                    self.singleTotal = 0
                    self.singleHasMore = false
                    self.errorText = err.localizedDescription
                }
                self.lastSearchedTerm = term
                self.loadedScope = activeScope
                self.hasSearched = true
                self.isSearching = false
            }
        }
    }

    func loadMore(server: EmbyServer) {
        guard scope != .all, !isSearching, !isLoadingMore, singleHasMore else { return }
        let term = lastSearchedTerm.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !term.isEmpty, term == query.trimmingCharacters(in: .whitespacesAndNewlines) else { return }
        let version = queryVersion

        let activeScope = scope
        let activeSort = sortOption
        let activeLibrary = selectedLibraryId
        let start = nextOffset
        let pageSize = activeScope == .episodes ? 40 : 60

        isLoadingMore = true
        loadMoreErrorText = nil
        loadMoreTask?.cancel()
        loadMoreTask = Task { [weak self] in
            guard let self else { return }
            let outcome = await Self.safeSearch(
                server: server,
                term: term,
                parentId: activeLibrary,
                types: activeScope.embyItemTypes,
                sortBy: activeSort.sortBy,
                sortOrder: activeSort.sortOrder,
                startIndex: start,
                limit: pageSize
            )
            guard !Task.isCancelled, version == self.queryVersion else { return }
            switch outcome {
            case .success(let res):
                var existingIds = Set(self.rawSingleItems.map(\.id))
                let fresh = res.items.filter { existingIds.insert($0.id).inserted }
                self.rawSingleItems.append(contentsOf: fresh)
                self.singleItems = Self.sortItems(self.rawSingleItems, by: self.sortOption, term: term)
                self.singleTotal = max(res.totalCount, self.rawSingleItems.count)
                self.singleLowerBound = res.isLowerBound
                self.nextOffset = res.nextOffset
                self.singleHasMore = res.hasMore && !fresh.isEmpty
            case .failure(let err):
                self.loadMoreErrorText = "加载更多失败：\(err.localizedDescription)"
            }
            self.isLoadingMore = false
        }
    }

    nonisolated private static func safeSearch(
        server: EmbyServer,
        term: String,
        parentId: String?,
        types: String,
        sortBy: String?,
        sortOrder: String?,
        startIndex: Int,
        limit: Int
    ) async -> Result<MediaPage, Error> {
        do {
            let res = try await EmbyClient.shared.searchItems(
                server: server,
                term: term,
                parentId: parentId,
                includeItemTypes: types,
                sortBy: sortBy,
                sortOrder: sortOrder,
                startIndex: startIndex,
                limit: limit
            )
            return .success(res)
        } catch {
            return .failure(error)
        }
    }

    func handleSortOptionChange(server: EmbyServer?) {
        let term = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !term.isEmpty else { return }

        if hasSearched && lastSearchedTerm == term {
            applyCurrentSort(term: term)
        }

        let activeRawItems: [EmbyMediaItem]
        let hasMoreInScope: Bool
        if scope == .all {
            activeRawItems = rawSeriesItems + rawMovieItems + rawCollectionItems + rawFallbackEpisodeItems
            hasMoreInScope = seriesHasMore || movieHasMore || collectionHasMore || fallbackEpisodeHasMore
        } else {
            activeRawItems = rawSingleItems
            hasMoreInScope = singleHasMore
        }

        let missingDateCreatedForServerSort = sortOption == .dateCreatedDesc
            && !activeRawItems.isEmpty
            && activeRawItems.allSatisfy { $0.dateCreatedTimestamp == nil }

        let needsRefetch = !hasSearched
            || isSearching
            || lastSearchedTerm != term
            || errorText != nil
            || partialWarningText != nil
            || hasMoreInScope
            || missingDateCreatedForServerSort

        if needsRefetch {
            triggerSearch(server: server, immediate: true)
        }
    }

    private func applyCurrentSort(term: String) {
        if scope == .all {
            seriesItems = Self.sortItems(rawSeriesItems, by: sortOption, term: term)
            movieItems = Self.sortItems(rawMovieItems, by: sortOption, term: term)
            collectionItems = Self.sortItems(rawCollectionItems, by: sortOption, term: term)
            fallbackEpisodeItems = Self.sortItems(rawFallbackEpisodeItems, by: sortOption, term: term)
        } else {
            singleItems = Self.sortItems(rawSingleItems, by: sortOption, term: term)
        }
    }

    nonisolated static func sortItems(_ items: [EmbyMediaItem], by option: SearchSortOption, term: String) -> [EmbyMediaItem] {
        guard items.count > 1 else { return items }
        switch option {
        case .relevance:
            return rankByRelevance(items, term: term)
        case .yearDesc:
            return sortByReleaseDate(items, ascending: false)
        case .yearAsc:
            return sortByReleaseDate(items, ascending: true)
        case .ratingDesc:
            return sortByRatingDesc(items)
        case .dateCreatedDesc:
            return sortByDateCreatedDesc(items)
        case .nameAsc:
            return sortByNameAsc(items)
        }
    }

    nonisolated private static func sortByReleaseDate(_ items: [EmbyMediaItem], ascending: Bool) -> [EmbyMediaItem] {
        struct Key {
            let item: EmbyMediaItem
            let year: Int?
            let timestamp: Double?
            let title: String
            let index: Int
        }

        let keyed = items.enumerated().map { idx, item in
            Key(
                item: item,
                year: item.effectiveReleaseYear,
                timestamp: item.premiereDateTimestamp,
                title: item.displayTitle,
                index: idx
            )
        }

        return keyed.sorted { lhs, rhs in
            switch (lhs.year, rhs.year) {
            case let (ly?, ry?):
                if ly != ry { return ascending ? (ly < ry) : (ly > ry) }
            case (.some, .none):
                return true
            case (.none, .some):
                return false
            case (.none, .none):
                break
            }

            switch (lhs.timestamp, rhs.timestamp) {
            case let (lt?, rt?):
                if lt != rt { return ascending ? (lt < rt) : (lt > rt) }
            case (.some, .none):
                return true
            case (.none, .some):
                return false
            case (.none, .none):
                break
            }

            let cmp = lhs.title.localizedStandardCompare(rhs.title)
            if cmp != .orderedSame { return cmp == .orderedAscending }
            return lhs.index < rhs.index
        }.map(\.item)
    }

    nonisolated private static func sortByRatingDesc(_ items: [EmbyMediaItem]) -> [EmbyMediaItem] {
        struct Key {
            let item: EmbyMediaItem
            let rating: Double?
            let year: Int?
            let timestamp: Double?
            let title: String
            let index: Int
        }

        let keyed = items.enumerated().map { idx, item in
            let validRating: Double? = {
                guard let r = item.communityRating, r.isFinite, r > 0 else { return nil }
                return r
            }()
            return Key(
                item: item,
                rating: validRating,
                year: item.effectiveReleaseYear,
                timestamp: item.premiereDateTimestamp,
                title: item.displayTitle,
                index: idx
            )
        }

        return keyed.sorted { lhs, rhs in
            switch (lhs.rating, rhs.rating) {
            case let (lr?, rr?):
                if lr != rr { return lr > rr }
            case (.some, .none):
                return true
            case (.none, .some):
                return false
            case (.none, .none):
                break
            }

            switch (lhs.year, rhs.year) {
            case let (ly?, ry?):
                if ly != ry { return ly > ry }
            case (.some, .none):
                return true
            case (.none, .some):
                return false
            case (.none, .none):
                break
            }

            switch (lhs.timestamp, rhs.timestamp) {
            case let (lt?, rt?):
                if lt != rt { return lt > rt }
            case (.some, .none):
                return true
            case (.none, .some):
                return false
            case (.none, .none):
                break
            }

            let cmp = lhs.title.localizedStandardCompare(rhs.title)
            if cmp != .orderedSame { return cmp == .orderedAscending }
            return lhs.index < rhs.index
        }.map(\.item)
    }

    nonisolated private static func sortByDateCreatedDesc(_ items: [EmbyMediaItem]) -> [EmbyMediaItem] {
        struct Key {
            let item: EmbyMediaItem
            let timestamp: Double?
            let index: Int
        }

        let keyed = items.enumerated().map { idx, item in
            Key(item: item, timestamp: item.dateCreatedTimestamp, index: idx)
        }

        return keyed.sorted { lhs, rhs in
            switch (lhs.timestamp, rhs.timestamp) {
            case let (lt?, rt?):
                if lt != rt { return lt > rt }
            case (.some, .none):
                return true
            case (.none, .some):
                return false
            case (.none, .none):
                break
            }
            return lhs.index < rhs.index
        }.map(\.item)
    }

    nonisolated private static func sortByNameAsc(_ items: [EmbyMediaItem]) -> [EmbyMediaItem] {
        struct Key {
            let item: EmbyMediaItem
            let title: String
            let year: Int?
            let index: Int
        }

        let keyed = items.enumerated().map { idx, item in
            Key(item: item, title: item.displayTitle, year: item.effectiveReleaseYear, index: idx)
        }

        return keyed.sorted { lhs, rhs in
            let cmp = lhs.title.localizedStandardCompare(rhs.title)
            if cmp != .orderedSame { return cmp == .orderedAscending }
            switch (lhs.year, rhs.year) {
            case let (ly?, ry?):
                if ly != ry { return ly < ry }
            case (.some, .none):
                return true
            case (.none, .some):
                return false
            case (.none, .none):
                break
            }
            return lhs.index < rhs.index
        }.map(\.item)
    }

    nonisolated private static func rankByRelevance(_ items: [EmbyMediaItem], term: String) -> [EmbyMediaItem] {
        let q = term.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard !q.isEmpty, items.count > 1 else { return items }

        func tier(for item: EmbyMediaItem) -> Int {
            let name = item.name.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
            let orig = item.originalTitle?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() ?? ""
            let series = item.seriesName?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() ?? ""

            if name == q || orig == q { return 0 }
            if name.hasPrefix(q) || orig.hasPrefix(q) { return 1 }
            if name.contains(q) || orig.contains(q) { return 2 }
            if !series.isEmpty && (series == q || series.hasPrefix(q) || series.contains(q)) { return 3 }
            return 4
        }

        return items.enumerated()
            .sorted { lhs, rhs in
                let lt = tier(for: lhs.element)
                let rt = tier(for: rhs.element)
                if lt != rt { return lt < rt }
                return lhs.offset < rhs.offset
            }
            .map(\.element)
    }
}

struct SearchView: View {
    @EnvironmentObject private var store: AppStore
    @Environment(\.luminoPalette) private var palette
    @ObservedObject var session: SearchSession

    private let posterColumns = [GridItem(.adaptive(minimum: 156, maximum: 184), spacing: 18)]
    private let episodeColumns = [GridItem(.adaptive(minimum: 340, maximum: 520), spacing: 14)]

    var body: some View {
        VStack(spacing: 0) {
            headerSection
            Divider().overlay(palette.border)

            if store.activeServer == nil {
                noServerView
            } else {
                ScrollView {
                    VStack(alignment: .leading, spacing: 26) {
                        if let error = session.errorText {
                            errorBanner(error)
                        } else if session.isSearching && (!session.hasSearched || session.loadedScope != session.scope) {
                            ProgressView("正在搜索...")
                                .tint(palette.primary)
                                .frame(maxWidth: .infinity)
                                .padding(.top, 90)
                        } else if !session.hasSearched {
                            idleSearchView
                        } else if let server = store.activeServer {
                            if session.scope == .all {
                                groupedResultsView(server: server)
                            } else {
                                singleScopeResultsView(server: server)
                            }
                        }
                    }
                    .padding(26)
                }
            }
        }
        .onAppear {
            if let server = store.activeServer,
               !session.query.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
               !session.hasSearched,
               !session.isSearching {
                session.triggerSearch(server: server, immediate: true)
            }
        }
        .onChange(of: session.query) { _, newValue in
            if session.consumeSkipDebounce(for: newValue) { return }
            session.triggerSearch(server: store.activeServer, immediate: false)
        }
        .onChange(of: session.scope) { _, _ in
            if !session.query.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                session.triggerSearch(server: store.activeServer, immediate: true)
            }
        }
        .onChange(of: session.sortOption) { _, _ in
            session.handleSortOptionChange(server: store.activeServer)
        }
        .onChange(of: session.selectedLibraryId) { _, _ in
            if !session.query.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                session.triggerSearch(server: store.activeServer, immediate: true)
            }
        }
        .onChange(of: store.serverRevision) { _, _ in
            session.selectedLibraryId = nil
            if !session.query.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                session.triggerSearch(server: store.activeServer, immediate: true)
            }
        }
    }

    // MARK: - Header & Filter Bar

    private var headerSection: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack(alignment: .firstTextBaseline, spacing: 10) {
                Text("全局搜索")
                    .font(.system(size: 24, weight: .bold))
                    .foregroundStyle(palette.foreground)

                if session.hasSearched && session.currentDisplayTotal > 0 {
                    Text("\(session.currentDisplayTotal)\(session.displayLowerBound ? "+" : "") \(session.scope.unitLabel)")
                        .font(.system(size: 12.5, weight: .semibold))
                        .foregroundStyle(palette.secondaryText)
                        .padding(.horizontal, 9)
                        .padding(.vertical, 3)
                        .background(palette.surfaceSecondary, in: Capsule())
                }

                if session.isSearching && session.hasSearched {
                    ProgressView()
                        .controlSize(.small)
                }

                Spacer()
            }

            // Search input bar
            HStack(spacing: 10) {
                Image(systemName: "magnifyingglass")
                    .font(.system(size: 15, weight: .semibold))
                    .foregroundStyle(palette.secondaryText)
                TextField("搜索电影与视频、剧集、番剧、合集名称...", text: $session.query)
                    .textFieldStyle(.plain)
                    .font(.system(size: 15))
                    .foregroundStyle(palette.foreground)
                    .onSubmit {
                        submitSearch()
                    }
                if !session.query.isEmpty {
                    Button {
                        session.clearQuery()
                    } label: {
                        Image(systemName: "xmark.circle.fill")
                            .foregroundStyle(palette.tertiaryText)
                    }
                    .buttonStyle(.plain)
                }
                Button("搜索") {
                    submitSearch()
                }
                .buttonStyle(LuminoPrimaryButtonStyle(compact: true))
            }
            .padding(.horizontal, 14)
            .padding(.vertical, 10)
            .luminoSurfaceCard(radius: 14)

            // Type scope filter pills + Sort picker
            if store.activeServer != nil {
                HStack(spacing: 10) {
                    ScrollView(.horizontal, showsIndicators: false) {
                        HStack(spacing: 7) {
                            ForEach(SearchScope.allCases) { itemScope in
                                scopeChip(itemScope)
                            }
                        }
                    }

                    Spacer(minLength: 8)

                    HStack(spacing: 6) {
                        Image(systemName: "arrow.up.arrow.down")
                            .font(.system(size: 11.5, weight: .semibold))
                            .foregroundStyle(palette.secondaryText)
                        Picker("排序", selection: $session.sortOption) {
                            ForEach(SearchSortOption.allCases) { opt in
                                Text(opt.label).tag(opt)
                            }
                        }
                        .labelsHidden()
                        .frame(width: 142)
                    }
                }

                // Media library scope chips
                if !store.libraries.isEmpty {
                    ScrollView(.horizontal, showsIndicators: false) {
                        HStack(spacing: 7) {
                            libraryChip(id: nil, title: "全部媒体库")
                            ForEach(store.libraries) { lib in
                                libraryChip(id: lib.id, title: lib.name)
                            }
                        }
                    }
                }
            }
        }
        .padding(.horizontal, 26)
        .padding(.top, 24)
        .padding(.bottom, 14)
    }

    private func scopeChip(_ itemScope: SearchScope) -> some View {
        let active = session.scope == itemScope
        let badgeCount = scopeBadgeCount(for: itemScope)

        return Button {
            session.scope = itemScope
        } label: {
            HStack(spacing: 5) {
                Text(itemScope.label)
                    .font(.system(size: 12.5, weight: active ? .bold : .medium))
                if let count = badgeCount, count > 0 {
                    Text(String(count) + (badgeLowerBound(itemScope) ? "+" : ""))
                        .font(.system(size: 10.5, weight: .semibold, design: .rounded))
                        .foregroundStyle(active ? palette.onPrimary.opacity(0.85) : palette.secondaryText)
                        .padding(.horizontal, 5.5)
                        .padding(.vertical, 1)
                        .background(
                            Capsule().fill(active ? palette.onPrimary.opacity(0.16) : palette.surface)
                        )
                }
            }
            .foregroundStyle(active ? palette.onPrimary : palette.foreground)
            .padding(.horizontal, 12)
            .padding(.vertical, 6)
            .background(
                Capsule().fill(active ? palette.primary : palette.surfaceSecondary)
            )
            .overlay(
                Capsule().strokeBorder(active ? Color.clear : palette.border, lineWidth: 1)
            )
        }
        .buttonStyle(.plain)
    }

    private func badgeLowerBound(_ scope: SearchScope) -> Bool {
        switch scope {
        case .all: return session.displayLowerBound
        case .movies: return session.movieLowerBound
        case .series: return session.seriesLowerBound
        case .collections: return session.collectionLowerBound
        case .episodes: return session.fallbackEpisodeLowerBound
        }
    }

    private func scopeBadgeCount(for itemScope: SearchScope) -> Int? {
        guard session.hasSearched, session.scope == .all else { return nil }
        switch itemScope {
        case .all: return nil
        case .movies: return session.movieTotal
        case .series: return session.seriesTotal
        case .collections: return session.collectionTotal
        case .episodes: return session.fallbackEpisodeTotal > 0 ? session.fallbackEpisodeTotal : nil
        }
    }

    private func libraryChip(id: String?, title: String) -> some View {
        let active = session.selectedLibraryId == id
        return Button {
            session.selectedLibraryId = id
        } label: {
            Text(title)
                .font(.system(size: 11.5, weight: active ? .bold : .medium))
                .foregroundStyle(active ? palette.foreground : palette.secondaryText)
                .padding(.horizontal, 10)
                .padding(.vertical, 4.5)
                .background(
                    Capsule().fill(active ? palette.surfaceSecondary : Color.clear)
                )
                .overlay(
                    Capsule().strokeBorder(active ? palette.primary.opacity(0.45) : palette.border, lineWidth: 1)
                )
        }
        .buttonStyle(.plain)
    }

    // MARK: - Grouped Results (.all)

    @ViewBuilder
    private func groupedResultsView(server: EmbyServer) -> some View {
        if let warn = session.partialWarningText {
            HStack(spacing: 8) {
                Image(systemName: "exclamationmark.circle.fill")
                    .foregroundStyle(palette.warning)
                Text(warn)
                    .font(.system(size: 12))
                    .foregroundStyle(palette.secondaryText)
                Spacer()
                Button("重试") {
                    session.triggerSearch(server: store.activeServer, immediate: true)
                }
                .buttonStyle(LuminoGlassButtonStyle(compact: true))
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 8)
            .background(palette.surfaceSecondary, in: RoundedRectangle(cornerRadius: 10, style: .continuous))
        }

        if !session.hasAnyGroupedResults {
            emptyResultsView
        } else {
            // Summary line + quick link to Episodes
            HStack(alignment: .center) {
                Text(groupedSummaryText)
                    .font(.system(size: 13, weight: .medium))
                    .foregroundStyle(palette.secondaryText)
                Spacer()
                if session.groupedPrimaryTotal > 0 {
                    Button {
                        session.scope = .episodes
                    } label: {
                        HStack(spacing: 4) {
                            Text("查找单集匹配")
                            Image(systemName: "chevron.right")
                                .font(.system(size: 10.5, weight: .semibold))
                        }
                        .font(.system(size: 12, weight: .medium))
                        .foregroundStyle(palette.secondaryText)
                    }
                    .buttonStyle(.plain)
                }
            }

            if !session.seriesItems.isEmpty {
                VStack(alignment: .leading, spacing: 14) {
                    SectionHeaderBar(
                        title: "剧集",
                        subtitle: session.seriesHasMore ? "已显示 \(session.seriesItems.count) 部（共 \(session.seriesTotal)\(session.seriesLowerBound ? "+" : "") 部）" : "共 \(session.seriesTotal)\(session.seriesLowerBound ? "+" : "") 部",
                        actionTitle: (session.seriesHasMore || session.seriesTotal > session.seriesItems.count) ? "查看全部" : nil
                    ) {
                        session.scope = .series
                    }
                    posterGrid(items: session.seriesItems, server: server)
                }
            }

            if !session.movieItems.isEmpty {
                VStack(alignment: .leading, spacing: 14) {
                    SectionHeaderBar(
                        title: "电影与视频",
                        subtitle: session.movieHasMore ? "已显示 \(session.movieItems.count) 部（共 \(session.movieTotal)\(session.movieLowerBound ? "+" : "") 部）" : "共 \(session.movieTotal)\(session.movieLowerBound ? "+" : "") 部",
                        actionTitle: (session.movieHasMore || session.movieTotal > session.movieItems.count) ? "查看全部" : nil
                    ) {
                        session.scope = .movies
                    }
                    posterGrid(items: session.movieItems, server: server)
                }
            }

            if !session.collectionItems.isEmpty {
                VStack(alignment: .leading, spacing: 14) {
                    SectionHeaderBar(
                        title: "合集",
                        subtitle: session.collectionHasMore ? "已显示 \(session.collectionItems.count) 个（共 \(session.collectionTotal)\(session.collectionLowerBound ? "+" : "") 个）" : "共 \(session.collectionTotal)\(session.collectionLowerBound ? "+" : "") 个",
                        actionTitle: (session.collectionHasMore || session.collectionTotal > session.collectionItems.count) ? "查看全部" : nil
                    ) {
                        session.scope = .collections
                    }
                    posterGrid(items: session.collectionItems, server: server)
                }
            }

            if session.groupedPrimaryTotal == 0 && !session.fallbackEpisodeItems.isEmpty {
                VStack(alignment: .leading, spacing: 14) {
                    SectionHeaderBar(
                        title: "单集匹配",
                        subtitle: "未找到同名剧集或影片，为你展示匹配的 \(session.fallbackEpisodeTotal)\(session.fallbackEpisodeLowerBound ? "+" : "") 个单集",
                        actionTitle: (session.fallbackEpisodeHasMore || session.fallbackEpisodeTotal > session.fallbackEpisodeItems.count) ? "查看全部" : nil
                    ) {
                        session.scope = .episodes
                    }
                    episodeGrid(items: session.fallbackEpisodeItems, server: server)
                }
            }
        }
    }

    private var groupedSummaryText: String {
        var parts: [String] = []
        if session.seriesTotal > 0 { parts.append("\(session.seriesTotal)\(session.seriesLowerBound ? "+" : "") 部剧集") }
        if session.movieTotal > 0 { parts.append("\(session.movieTotal)\(session.movieLowerBound ? "+" : "") 部影片") }
        if session.collectionTotal > 0 { parts.append("\(session.collectionTotal)\(session.collectionLowerBound ? "+" : "") 个合集") }
        if parts.isEmpty && session.fallbackEpisodeTotal > 0 {
            parts.append("\(session.fallbackEpisodeTotal)\(session.fallbackEpisodeLowerBound ? "+" : "") 个单集")
        }
        return "「\(session.lastSearchedTerm)」共找到 " + parts.joined(separator: "、")
    }

    // MARK: - Single-Scope Results (.movies / .series / .collections / .episodes)

    @ViewBuilder
    private func singleScopeResultsView(server: EmbyServer) -> some View {
        if session.singleItems.isEmpty {
            emptyResultsView
        } else {
            Text("「\(session.lastSearchedTerm)」共找到 \(session.singleTotal)\(session.singleLowerBound ? "+" : "") \(session.scope.unitLabel)")
                .font(.system(size: 13, weight: .medium))
                .foregroundStyle(palette.secondaryText)

            if session.scope == .episodes {
                episodeGrid(items: session.singleItems, server: server)
            } else {
                posterGrid(items: session.singleItems, server: server)
            }

            if session.singleHasMore {
                VStack(spacing: 8) {
                    if let moreErr = session.loadMoreErrorText {
                        Text(moreErr)
                            .font(.system(size: 12))
                            .foregroundStyle(palette.danger)
                    }
                    HStack {
                        Spacer()
                        Button {
                            session.loadMore(server: server)
                        } label: {
                            if session.isLoadingMore {
                                ProgressView().controlSize(.small)
                            } else if session.singleTotal > session.singleItems.count {
                                Text("加载更多（已显示 \(session.singleItems.count) / \(session.singleTotal)\(session.singleLowerBound ? "+" : "")）")
                            } else {
                                Text(session.loadMoreErrorText != nil ? "重试加载更多" : "加载更多（已显示 \(session.singleItems.count) 条）")
                            }
                        }
                        .buttonStyle(LuminoGlassButtonStyle())
                        Spacer()
                    }
                }
                .padding(.top, 8)
            }
        }
    }

    private func posterGrid(items: [EmbyMediaItem], server: EmbyServer) -> some View {
        LazyVGrid(columns: posterColumns, spacing: 22) {
            ForEach(items) { item in
                PosterMediaCard(
                    item: item,
                    server: server,
                    width: 162,
                    onTap: {
                        store.recordSearch(session.lastSearchedTerm)
                        store.openDetail(item)
                    },
                    onQuickPlay: {
                        store.recordSearch(session.lastSearchedTerm)
                        Task { await store.playEmbyItem(item, server: server) }
                    }
                )
            }
        }
    }

    private func episodeGrid(items: [EmbyMediaItem], server: EmbyServer) -> some View {
        LazyVGrid(columns: episodeColumns, spacing: 14) {
            ForEach(items) { ep in
                EpisodeSearchCard(
                    item: ep,
                    server: server,
                    onTap: {
                        store.recordSearch(session.lastSearchedTerm)
                        store.openDetail(ep)
                    },
                    onQuickPlay: {
                        store.recordSearch(session.lastSearchedTerm)
                        Task { await store.playEmbyItem(ep, server: server) }
                    }
                )
            }
        }
    }

    // MARK: - Idle / Empty / Error Views

    private var idleSearchView: some View {
        VStack(alignment: .leading, spacing: 26) {
            if !store.recentSearches.isEmpty {
                VStack(alignment: .leading, spacing: 12) {
                    HStack {
                        Text("最近搜索")
                            .font(.system(size: 14, weight: .semibold))
                            .foregroundStyle(palette.secondaryText)
                        Spacer()
                        Button("清空") {
                            store.clearRecentSearches()
                        }
                        .font(.system(size: 12, weight: .medium))
                        .foregroundStyle(palette.tertiaryText)
                        .buttonStyle(.plain)
                    }

                    ScrollView(.horizontal, showsIndicators: false) {
                        HStack(spacing: 8) {
                            ForEach(store.recentSearches, id: \.self) { term in
                                HStack(spacing: 6) {
                                    Button {
                                        store.recordSearch(term)
                                        session.applyImmediateQuery(term, server: store.activeServer)
                                    } label: {
                                        HStack(spacing: 5) {
                                            Image(systemName: "clock.arrow.circlepath")
                                                .font(.system(size: 11))
                                                .foregroundStyle(palette.tertiaryText)
                                            Text(term)
                                                .font(.system(size: 12.5, weight: .medium))
                                                .foregroundStyle(palette.foreground)
                                        }
                                    }
                                    .buttonStyle(.plain)

                                    Button {
                                        store.removeRecentSearch(term)
                                    } label: {
                                        Image(systemName: "xmark")
                                            .font(.system(size: 9.5, weight: .bold))
                                            .foregroundStyle(palette.tertiaryText)
                                    }
                                    .buttonStyle(.plain)
                                }
                                .padding(.horizontal, 12)
                                .padding(.vertical, 7)
                                .background(palette.surfaceSecondary, in: Capsule())
                                .overlay(Capsule().strokeBorder(palette.border, lineWidth: 1))
                            }
                        }
                    }
                }
            }

            VStack(spacing: 10) {
                Image(systemName: "sparkles.tv")
                    .font(.system(size: 36))
                    .foregroundStyle(palette.tertiaryText)
                Text("输入关键词检索「\(store.activeServer?.name ?? "Emby")」中的剧集、影片与合集")
                    .font(.system(size: 14, weight: .medium))
                    .foregroundStyle(palette.secondaryText)
                Text("默认按剧集、影片和合集分组展示。切换到「单集」可查找特定分集")
                    .font(.system(size: 12.5))
                    .foregroundStyle(palette.tertiaryText)
            }
            .frame(maxWidth: .infinity)
            .padding(.top, store.recentSearches.isEmpty ? 88 : 48)
        }
    }

    private var emptyResultsView: some View {
        VStack(spacing: 12) {
            Image(systemName: "magnifyingglass")
                .font(.system(size: 32))
                .foregroundStyle(palette.tertiaryText)
            Text("没有找到与「\(session.lastSearchedTerm)」相关的\(session.scope == .all ? "内容" : session.scope.label)")
                .font(.system(size: 14.5, weight: .medium))
                .foregroundStyle(palette.secondaryText)
            if session.selectedLibraryId != nil || session.scope != .all {
                HStack(spacing: 10) {
                    if session.scope != .all {
                        Button("查看全部类型") {
                            session.scope = .all
                        }
                        .buttonStyle(LuminoGlassButtonStyle(compact: true))
                    }
                    if session.selectedLibraryId != nil {
                        Button("切换至全部媒体库") {
                            session.selectedLibraryId = nil
                        }
                        .buttonStyle(LuminoGlassButtonStyle(compact: true))
                    }
                }
            }
        }
        .frame(maxWidth: .infinity)
        .padding(.top, 86)
    }

    private func errorBanner(_ message: String) -> some View {
        HStack(spacing: 10) {
            Image(systemName: "exclamationmark.triangle.fill")
                .foregroundStyle(palette.danger)
            Text("搜索失败：\(message)")
                .font(.system(size: 13))
                .foregroundStyle(palette.foreground)
            Spacer()
            Button("重试") {
                session.triggerSearch(server: store.activeServer, immediate: true)
            }
            .buttonStyle(LuminoGlassButtonStyle(compact: true))
        }
        .padding(14)
        .luminoSurfaceCard(radius: 14)
    }

    private var noServerView: some View {
        VStack(spacing: 12) {
            Image(systemName: "magnifyingglass")
                .font(.system(size: 36))
                .foregroundStyle(palette.tertiaryText)
            Text("请先添加并连接 Emby 服务器后使用搜索")
                .font(.system(size: 14.5))
                .foregroundStyle(palette.secondaryText)
            Button("添加 Emby 源") {
                store.selectedTab = .sources
            }
            .buttonStyle(LuminoPrimaryButtonStyle(compact: true))
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    private func submitSearch() {
        let trimmed = session.query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        store.recordSearch(trimmed)
        session.triggerSearch(server: store.activeServer, immediate: true)
    }
}

// MARK: - Landscape Card for Episode Search Results

private struct EpisodeSearchCard: View {
    @Environment(\.luminoPalette) private var palette
    let item: EmbyMediaItem
    let server: EmbyServer
    let onTap: () -> Void
    let onQuickPlay: () -> Void

    @State private var isHovered = false

    var body: some View {
        HStack(spacing: 12) {
            ZStack(alignment: .bottomLeading) {
                CachedRemoteImage(
                    url: EmbyClient.shared.imageURL(server: server, item: item, kind: .thumb, maxWidth: 420),
                    headers: EmbyClient.shared.imageAuthHeaders(for: server),
                    allowInsecureTLS: server.allowInsecureTLS,
                    contentMode: .fill,
                    maxPixelSize: 360
                ) {
                    ZStack {
                        palette.surface
                        Image(systemName: "play.tv")
                            .font(.system(size: 20))
                            .foregroundStyle(palette.tertiaryText)
                    }
                }
                .frame(width: 148, height: 84)
                .clipped()

                LinearGradient(
                    colors: [Color.clear, Color.black.opacity(0.62)],
                    startPoint: .top,
                    endPoint: .bottom
                )

                if isHovered {
                    Button {
                        onQuickPlay()
                    } label: {
                        Image(systemName: "play.fill")
                            .font(.system(size: 12, weight: .bold))
                            .foregroundStyle(.black)
                            .frame(width: 30, height: 30)
                            .background(Color.white.opacity(0.94), in: Circle())
                            .shadow(color: .black.opacity(0.42), radius: 8)
                    }
                    .buttonStyle(.plain)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                }

                VStack(alignment: .leading, spacing: 4) {
                    if let code = item.episodeCode {
                        Text(code)
                            .font(.system(size: 10, weight: .bold, design: .monospaced))
                            .foregroundStyle(.white)
                            .padding(.horizontal, 6.5)
                            .padding(.vertical, 2)
                            .background(.black.opacity(0.62), in: Capsule())
                    }
                    if item.progressFraction > 0.01 && item.progressFraction < 0.98 {
                        let frac = max(0, min(1, item.progressFraction))
                        ZStack(alignment: .leading) {
                            Capsule().fill(Color.white.opacity(0.28))
                            Capsule()
                                .fill(Color.white)
                                .scaleEffect(x: frac, y: 1, anchor: .leading)
                        }
                        .frame(height: 3)
                    }
                }
                .padding(7)
            }
            .frame(width: 148, height: 84)
            .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))

            VStack(alignment: .leading, spacing: 4) {
                HStack(spacing: 6) {
                    if let sName = item.seriesName, !sName.isEmpty {
                        Text(sName)
                            .font(.system(size: 11.5, weight: .semibold))
                            .foregroundStyle(palette.secondaryText)
                            .lineLimit(1)
                    }
                    if let year = item.productionYear {
                        Text(String(year))
                            .font(.system(size: 11))
                            .foregroundStyle(palette.tertiaryText)
                    }
                    if item.isPlayed {
                        Image(systemName: "checkmark.circle.fill")
                            .font(.system(size: 11.5))
                            .foregroundStyle(palette.success)
                    }
                }

                Text(item.name)
                    .font(.system(size: 13.5, weight: .semibold))
                    .foregroundStyle(palette.foreground)
                    .lineLimit(1)

                if let ov = item.overview, !ov.isEmpty {
                    Text(ov)
                        .font(.system(size: 11.5))
                        .foregroundStyle(palette.tertiaryText)
                        .lineLimit(2)
                } else if item.durationSeconds > 60 {
                    Text("\(Int(item.durationSeconds / 60)) 分钟 · 单集")
                        .font(.system(size: 11.5))
                        .foregroundStyle(palette.tertiaryText)
                } else {
                    Text("单集")
                        .font(.system(size: 11.5))
                        .foregroundStyle(palette.tertiaryText)
                }
            }
            Spacer(minLength: 0)
        }
        .padding(10)
        .luminoSurfaceCard(radius: 14)
        .overlay(
            RoundedRectangle(cornerRadius: 14, style: .continuous)
                .strokeBorder(isHovered ? (palette.isDark ? Color.white.opacity(0.28) : palette.borderStrong) : Color.clear, lineWidth: 1)
        )
        .contentShape(Rectangle())
        .onHover { isHovered = $0 }
        .onTapGesture { onTap() }
    }
}
