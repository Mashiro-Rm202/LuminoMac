import SwiftUI

struct FavoritesView: View {
    @EnvironmentObject private var store: AppStore
    @Environment(\.luminoPalette) private var palette

    private let columns = [GridItem(.adaptive(minimum: 156, maximum: 184), spacing: 18)]

    var body: some View {
        VStack(spacing: 0) {
            HStack {
                VStack(alignment: .leading, spacing: 3) {
                    Text("收藏")
                        .font(.system(size: 24, weight: .bold))
                        .foregroundStyle(palette.foreground)
                    Text("与 Emby 云端收藏实时同步")
                        .font(.system(size: 12.5))
                        .foregroundStyle(palette.secondaryText)
                }
                Spacer()
                if store.activeServer != nil {
                    Button {
                        Task { await store.refreshFavorites() }
                    } label: {
                        HStack(spacing: 6) {
                            Image(systemName: "arrow.clockwise")
                            Text("刷新")
                        }
                    }
                    .buttonStyle(LuminoGlassButtonStyle(compact: true))
                }
            }
            .padding(.horizontal, 26)
            .padding(.top, 26)
            .padding(.bottom, 16)

            Divider().overlay(palette.border)

            if let server = store.activeServer {
                if let error = store.favoritesError {
                    Text(error).foregroundStyle(palette.warning).padding()
                }
                if store.favoriteItems.isEmpty && store.loadingFavorites {
                    ProgressView().frame(maxWidth: .infinity, maxHeight: .infinity)
                } else if store.favoriteItems.isEmpty {
                    VStack(spacing: 12) {
                        Image(systemName: "heart")
                            .font(.system(size: 38))
                            .foregroundStyle(palette.tertiaryText)
                        Text("暂无收藏影视")
                            .font(.system(size: 15, weight: .semibold))
                            .foregroundStyle(palette.foreground)
                        Text("在任意影视详情页点击“收藏”，即可在此集中查看。")
                            .font(.system(size: 13))
                            .foregroundStyle(palette.secondaryText)
                    }
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                } else {
                    ScrollView {
                        LazyVGrid(columns: columns, spacing: 22) {
                            ForEach(store.favoriteItems) { item in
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
                        .padding(26)
                        if store.loadingFavorites {
                            ProgressView().padding()
                        } else if store.hasMoreFavorites {
                            Button("加载更多") {
                                Task { await store.refreshFavorites(more: true) }
                            }
                            .buttonStyle(LuminoGlassButtonStyle(compact: true))
                            .padding(.bottom, 24)
                        }
                    }
                }
            } else {
                VStack(spacing: 12) {
                    Image(systemName: "heart.slash")
                        .font(.system(size: 36))
                        .foregroundStyle(palette.tertiaryText)
                    Text("添加 Emby 媒体源后可同步云端收藏")
                        .font(.system(size: 14))
                        .foregroundStyle(palette.secondaryText)
                    Button("添加媒体源") {
                        store.selectedTab = .sources
                    }
                    .buttonStyle(LuminoPrimaryButtonStyle(compact: true))
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        }
        .task(id: store.serverRevision) {
            await store.refreshFavorites()
        }
    }
}
