import SwiftUI

enum LibrarySortOption: String, CaseIterable, Identifiable {
    case dateCreated = "DateCreated"
    case premiereDate = "PremiereDate"
    case communityRating = "CommunityRating"
    case sortName = "SortName"

    var id: String { rawValue }

    var label: String {
        switch self {
        case .dateCreated: return "最新入库"
        case .premiereDate: return "发行年份"
        case .communityRating: return "评分最高"
        case .sortName: return "按名称"
        }
    }

    var sortOrder: String {
        self == .sortName ? "Ascending" : "Descending"
    }
}

struct LibraryView: View {
    @EnvironmentObject private var store: AppStore
    @Environment(\.luminoPalette) private var palette

    private var selectedLibraryId: String? {
        get { store.selectedLibraryId }
        nonmutating set { store.selectedLibraryId = newValue }
    }
    @State private var selectedTypeFilter: String = "Movie,Series,BoxSet,Video"
    @State private var sortOption: LibrarySortOption = .dateCreated
    @State private var items: [EmbyMediaItem] = []
    @State private var nextOffset = 0
    @State private var lowerBound = false
    @State private var totalCount: Int = 0
    @State private var hasMore: Bool = false
    @State private var isLoading: Bool = false
    @State private var isLoadingMore: Bool = false
    @State private var errorText: String?
    @State private var queryVersion: Int = 0
    @State private var reloadRevision: Int = 0
    @State private var loadMoreTask: Task<Void, Never>?

    private let gridColumns = [GridItem(.adaptive(minimum: 156, maximum: 184), spacing: 18)]

    var body: some View {
        VStack(spacing: 0) {
            headerBar
            Divider().overlay(palette.border)

            if store.activeServer == nil {
                VStack(spacing: 14) {
                    Image(systemName: "square.grid.2x2")
                        .font(.system(size: 38))
                        .foregroundStyle(palette.tertiaryText)
                    Text("尚未连接 Emby 媒体服务器")
                        .font(.system(size: 16, weight: .semibold))
                        .foregroundStyle(palette.foreground)
                    Button("前往添加媒体源") {
                        store.selectedTab = .sources
                    }
                    .buttonStyle(LuminoPrimaryButtonStyle(compact: true))
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                ScrollView {
                    VStack(alignment: .leading, spacing: 20) {
                        if let errorText {
                            HStack(spacing: 12) {
                                Image(systemName: "exclamationmark.triangle.fill")
                                    .foregroundStyle(palette.danger)
                                Text(errorText)
                                    .font(.system(size: 13))
                                    .foregroundStyle(palette.danger)
                                Spacer()
                                Button("重试") {
                                    reloadRevision &+= 1
                                }
                                .buttonStyle(LuminoGlassButtonStyle(compact: true))
                            }
                            .padding()
                            .luminoSurfaceCard()
                        } else if isLoading && items.isEmpty {
                            ProgressView("正在加载片库...")
                                .tint(palette.primary)
                                .frame(maxWidth: .infinity)
                                .padding(.top, 100)
                        } else if items.isEmpty {
                            Text("当前筛选条件下暂无内容")
                                .font(.system(size: 14))
                                .foregroundStyle(palette.secondaryText)
                                .frame(maxWidth: .infinity)
                                .padding(.top, 100)
                        } else if let server = store.activeServer {
                            LazyVGrid(columns: gridColumns, spacing: 22) {
                                ForEach(items) { item in
                                    PosterMediaCard(
                                        item: item,
                                        server: server,
                                        width: 162,
                                        onTap: { store.openDetail(item) },
                                        onQuickPlay: {
                                            Task { await store.playEmbyItem(item, server: server) }
                                        }
                                    )
                                }
                            }

                            if hasMore {
                                HStack {
                                    Spacer()
                                    Button {
                                        triggerLoadMore()
                                    } label: {
                                        if isLoadingMore {
                                            ProgressView().controlSize(.small)
                                        } else if totalCount > items.count {
                                            Text("加载更多（已显示 \(items.count) / \(totalCount)）")
                                        } else {
                                            Text("加载更多（已显示 \(items.count) 部）")
                                        }
                                    }
                                    .buttonStyle(LuminoGlassButtonStyle())
                                    Spacer()
                                }
                                .padding(.top, 12)
                            }
                        }
                    }
                    .padding(26)
                }
            }
        }
        .task(id: "\(store.activeServer?.id.uuidString ?? "")-\(store.activeServer?.activeURL ?? "")-\(selectedLibraryId ?? "all")-\(selectedTypeFilter)-\(sortOption.rawValue)-\(reloadRevision)") {
            await reloadItems()
        }
        .onChange(of: store.activeServerId) { _, _ in
            selectedLibraryId = nil
        }
        .onDisappear {
            loadMoreTask?.cancel()
            loadMoreTask = nil
        }
    }

    private var headerBar: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                Text("片库")
                    .font(.system(size: 24, weight: .bold))
                    .foregroundStyle(palette.foreground)
                if totalCount > 0 {
                    Text("\(totalCount)\(lowerBound ? "+" : "") 部")
                        .font(.system(size: 12.5, weight: .semibold))
                        .foregroundStyle(palette.secondaryText)
                        .padding(.horizontal, 9)
                        .padding(.vertical, 3)
                        .background(palette.surfaceSecondary, in: Capsule())
                }
                Spacer()

                // Type filter
                Picker("类型", selection: $selectedTypeFilter) {
                    Text("全部").tag("Movie,Series,BoxSet,Video")
                    Text("电影").tag("Movie")
                    Text("视频").tag("Video")
                    Text("合集").tag("BoxSet")
                    Text("剧集").tag("Series")
                }
                .pickerStyle(.menu)
                .frame(width: 130)

                // Sort menu
                Picker("排序", selection: $sortOption) {
                    ForEach(LibrarySortOption.allCases) { opt in
                        Text(opt.label).tag(opt)
                    }
                }
                .labelsHidden()
                .frame(width: 118)
            }

            if !store.libraries.isEmpty {
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 8) {
                        libraryChip(id: nil, title: "全部媒体库")
                        ForEach(store.libraries) { lib in
                            libraryChip(id: lib.id, title: lib.name)
                        }
                    }
                }
            }
        }
        .padding(.horizontal, 26)
        .padding(.top, 26)
        .padding(.bottom, 14)
    }

    private func libraryChip(id: String?, title: String) -> some View {
        let active = selectedLibraryId == id
        return Button {
            selectedLibraryId = id
        } label: {
            Text(title)
                .font(.system(size: 12.5, weight: active ? .bold : .medium))
                .foregroundStyle(active ? palette.onPrimary : palette.foreground)
                .padding(.horizontal, 13)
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

    private func reloadItems() async {
        loadMoreTask?.cancel()
        loadMoreTask = nil
        isLoadingMore = false

        queryVersion += 1
        let version = queryVersion

        guard let server = store.activeServer else {
            items = []
            totalCount = 0
            hasMore = false
            isLoading = false
            return
        }

        items = []
        totalCount = 0
        hasMore = false
        nextOffset = 0
        isLoading = true
        errorText = nil
        defer {
            if version == queryVersion {
                isLoading = false
            }
        }
        do {
            let res = try await EmbyClient.shared.fetchLibraryItems(
                server: server,
                parentId: selectedLibraryId,
                includeItemTypes: selectedTypeFilter,
                sortBy: sortOption.rawValue,
                sortOrder: sortOption.sortOrder,
                startIndex: 0,
                limit: 60
            )
            guard !Task.isCancelled, version == queryVersion else { return }
            nextOffset = res.nextOffset
            lowerBound = res.isLowerBound
            items = res.items
            totalCount = max(res.totalCount, res.items.count)
            hasMore = res.hasMore
        } catch is CancellationError {
            return
        } catch let err as URLError where err.code == .cancelled {
            return
        } catch {
            guard !Task.isCancelled, version == queryVersion else { return }
            errorText = error.localizedDescription
        }
    }

    private func triggerLoadMore() {
        guard let server = store.activeServer, !isLoading, !isLoadingMore, hasMore else { return }
        let version = queryVersion
        let libId = selectedLibraryId
        let typeFilter = selectedTypeFilter
        let sort = sortOption
        let start = nextOffset

        isLoadingMore = true
        loadMoreTask?.cancel()
        loadMoreTask = Task {
            defer {
                if version == queryVersion {
                    isLoadingMore = false
                }
            }
            do {
                let res = try await EmbyClient.shared.fetchLibraryItems(
                    server: server,
                    parentId: libId,
                    includeItemTypes: typeFilter,
                    sortBy: sort.rawValue,
                    sortOrder: sort.sortOrder,
                    startIndex: start,
                    limit: 60
                )
                guard !Task.isCancelled, version == queryVersion else { return }
                var existingIds = Set(items.map(\.id))
                let fresh = res.items.filter { existingIds.insert($0.id).inserted }
                nextOffset = res.nextOffset
                lowerBound = res.isLowerBound
                items.append(contentsOf: fresh)
                totalCount = max(res.totalCount, items.count)
                hasMore = res.hasMore && !fresh.isEmpty
            } catch is CancellationError {
                return
            } catch let err as URLError where err.code == .cancelled {
                return
            } catch {
                guard !Task.isCancelled, version == queryVersion else { return }
                // Preserve already-loaded items on pagination failure (P1-10)
                store.showToast("加载更多失败：\(error.localizedDescription)")
            }
        }
    }
}
