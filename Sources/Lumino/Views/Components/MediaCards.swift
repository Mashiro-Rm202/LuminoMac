import SwiftUI

struct PosterMediaCard: View {
    @Environment(\.luminoPalette) private var palette
    let item: EmbyMediaItem
    let server: EmbyServer
    var width: CGFloat = 158
    let onTap: () -> Void
    var onQuickPlay: (() -> Void)? = nil

    @State private var isHovered = false

    private var posterHeight: CGFloat { width * 1.48 }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            ZStack(alignment: .bottomLeading) {
                CachedRemoteImage(
                    url: EmbyClient.shared.imageURL(server: server, item: item, kind: .primary, maxWidth: 420),
                    headers: EmbyClient.shared.imageAuthHeaders(for: server),
                    allowInsecureTLS: server.allowInsecureTLS,
                    contentMode: .fill,
                    maxPixelSize: 440
                ) {
                    ZStack {
                        palette.surface
                        Image(systemName: placeholderIconName)
                            .font(.system(size: 28))
                            .foregroundStyle(palette.tertiaryText)
                    }
                }
                .frame(width: width, height: posterHeight)
                .clipped()

                // Subtle bottom gradient for legibility
                LinearGradient(
                    colors: [Color.clear, Color.black.opacity(isHovered ? 0.65 : 0.35)],
                    startPoint: .center,
                    endPoint: .bottom
                )

                // Rating & played badges
                VStack {
                    HStack {
                        if let rating = item.communityRating, rating > 0 {
                            HStack(spacing: 3) {
                                Image(systemName: "star.fill")
                                    .font(.system(size: 9))
                                    .foregroundStyle(palette.glow)
                                Text(String(format: "%.1f", rating))
                                    .font(.system(size: 10.5, weight: .bold, design: .rounded))
                                    .foregroundStyle(.white)
                            }
                            .padding(.horizontal, 7)
                            .padding(.vertical, 3)
                            .background(.black.opacity(0.55), in: Capsule())
                        }
                        Spacer()
                        if item.isPlayed {
                            Image(systemName: "checkmark.circle.fill")
                                .font(.system(size: 15))
                                .foregroundStyle(palette.success)
                                .background(Color.black.opacity(0.65), in: Circle())
                        }
                    }
                    .padding(8)
                    Spacer()

                    if item.progressFraction > 0.01 && item.progressFraction < 0.98 {
                        let frac = max(0, min(1, item.progressFraction))
                        ZStack(alignment: .leading) {
                            Capsule().fill(Color.white.opacity(0.28))
                            Capsule()
                                .fill(Color.white)
                                .scaleEffect(x: frac, y: 1, anchor: .leading)
                        }
                        .frame(height: 3)
                        .padding(.horizontal, 8)
                        .padding(.bottom, 8)
                    }
                }

                // Hover quick play button (SenPlayer frosted white circle)
                if isHovered, let onQuickPlay {
                    VStack {
                        Spacer()
                        HStack {
                            Spacer()
                            Button {
                                onQuickPlay()
                            } label: {
                                Image(systemName: "play.fill")
                                    .font(.system(size: 12.5, weight: .bold))
                                    .foregroundStyle(.black)
                                    .frame(width: 34, height: 34)
                                    .background(Color.white.opacity(0.94), in: Circle())
                                    .shadow(color: .black.opacity(0.42), radius: 10)
                            }
                            .buttonStyle(.plain)
                            .padding(10)
                        }
                    }
                    .transition(.opacity.combined(with: .scale(scale: 0.88)))
                }
            }
            .frame(width: width, height: posterHeight)
            .clipShape(RoundedRectangle(cornerRadius: LuminoMetrics.cornerRadius, style: .continuous))
            .overlay(
                RoundedRectangle(cornerRadius: LuminoMetrics.cornerRadius, style: .continuous)
                    .strokeBorder(isHovered ? (palette.isDark ? Color.white.opacity(0.34) : palette.borderStrong) : palette.border, lineWidth: isHovered ? 1.25 : 0.75)
            )
            // Apply expensive offscreen shadow only on the single hovered card to keep large library scrolling at 60/120fps
            .shadow(color: isHovered ? palette.shadow : .clear, radius: isHovered ? 14 : 0, x: 0, y: isHovered ? 8 : 0)
            .scaleEffect(isHovered ? 1.028 : 1.0)
            .animation(.easeOut(duration: 0.16), value: isHovered)

            VStack(alignment: .leading, spacing: 2) {
                Text(item.name)
                    .font(.system(size: 13, weight: .semibold))
                    .foregroundStyle(palette.foreground)
                    .lineLimit(1)
                Text(cardSubtitleText)
                    .font(.system(size: 11.5))
                    .foregroundStyle(palette.secondaryText)
                    .lineLimit(1)
            }
            .padding(.horizontal, 2)
        }
        .frame(width: width)
        .contentShape(Rectangle())
        .onHover { hovering in
            isHovered = hovering
        }
        .onTapGesture {
            onTap()
        }
    }

    private var cardSubtitleText: String {
        var parts: [String] = []
        if let year = item.productionYear {
            parts.append(String(year))
        }
        if item.type == "Episode", let code = item.episodeCode {
            parts.append(code)
        } else if let firstGenre = item.genres.first {
            parts.append(firstGenre)
        } else {
            parts.append(item.localizedTypeLabel)
        }
        return parts.joined(separator: " · ")
    }

    private var placeholderIconName: String {
        switch item.type {
        case "Series": return "tv"
        case "BoxSet": return "square.stack.3d.up.fill"
        case "Episode": return "play.tv"
        default: return "film"
        }
    }
}

struct ResumeLandscapeCard: View {
    @Environment(\.luminoPalette) private var palette
    let item: EmbyMediaItem
    let server: EmbyServer
    let onPlay: () -> Void
    let onDetail: () -> Void

    @State private var isHovered = false

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            ZStack(alignment: .bottomLeading) {
                CachedRemoteImage(
                    url: EmbyClient.shared.imageURL(server: server, item: item, kind: .backdrop, maxWidth: 640),
                    headers: EmbyClient.shared.imageAuthHeaders(for: server),
                    allowInsecureTLS: server.allowInsecureTLS,
                    contentMode: .fill,
                    maxPixelSize: 640
                ) {
                    ZStack {
                        palette.surface
                        Image(systemName: "play.rectangle.fill")
                            .font(.system(size: 28))
                            .foregroundStyle(palette.tertiaryText)
                    }
                }
                .frame(width: 274, height: 154)
                .clipped()

                LinearGradient(
                    colors: [Color.clear, Color.black.opacity(0.75)],
                    startPoint: .top,
                    endPoint: .bottom
                )

                // Center play emblem on hover
                if isHovered {
                    Image(systemName: "play.fill")
                        .font(.system(size: 17, weight: .bold))
                        .foregroundStyle(.black)
                        .frame(width: 44, height: 44)
                        .background(Color.white.opacity(0.92), in: Circle())
                        .shadow(color: .black.opacity(0.45), radius: 12)
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                        .transition(.scale(scale: 0.88).combined(with: .opacity))
                }

                VStack(alignment: .leading, spacing: 6) {
                    HStack {
                        if let code = item.episodeCode {
                            Text(code)
                                .font(.system(size: 10.5, weight: .bold, design: .monospaced))
                                .foregroundStyle(.white)
                                .padding(.horizontal, 7.5)
                                .padding(.vertical, 2.5)
                                .background(.black.opacity(0.6), in: Capsule())
                        }
                        Spacer()
                        let remaining = max(0, Int((item.durationSeconds - item.playbackPositionSeconds) / 60))
                        if remaining > 0 {
                            Text("剩余 \(remaining) 分钟")
                                .font(.system(size: 10.5, weight: .medium))
                                .foregroundStyle(.white.opacity(0.88))
                                .padding(.horizontal, 7.5)
                                .padding(.vertical, 2.5)
                                .background(.black.opacity(0.55), in: Capsule())
                        }
                    }

                    let frac = max(0, min(1, item.progressFraction))
                    ZStack(alignment: .leading) {
                        Capsule().fill(Color.white.opacity(0.26))
                        Capsule()
                            .fill(Color.white)
                            .scaleEffect(x: frac, y: 1, anchor: .leading)
                    }
                    .frame(height: 3.5)
                }
                .padding(10)
            }
            .frame(width: 274, height: 154)
            .clipShape(RoundedRectangle(cornerRadius: LuminoMetrics.cornerRadius, style: .continuous))
            .overlay(
                RoundedRectangle(cornerRadius: LuminoMetrics.cornerRadius, style: .continuous)
                    .strokeBorder(isHovered ? (palette.isDark ? Color.white.opacity(0.34) : palette.borderStrong) : palette.border, lineWidth: isHovered ? 1.25 : 0.75)
            )
            .shadow(color: isHovered ? palette.shadow : .clear, radius: isHovered ? 14 : 0, x: 0, y: isHovered ? 8 : 0)
            .scaleEffect(isHovered ? 1.02 : 1.0)
            .animation(.easeOut(duration: 0.16), value: isHovered)

            HStack {
                VStack(alignment: .leading, spacing: 2) {
                    Text(item.seriesName ?? item.name)
                        .font(.system(size: 13.5, weight: .semibold))
                        .foregroundStyle(palette.foreground)
                        .lineLimit(1)
                    Text(item.seriesName != nil ? item.name : (item.productionYear.map { String($0) } ?? "继续播放"))
                        .font(.system(size: 11.5))
                        .foregroundStyle(palette.secondaryText)
                        .lineLimit(1)
                }
                Spacer()
                Button {
                    onDetail()
                } label: {
                    Image(systemName: "info.circle")
                        .font(.system(size: 14))
                        .foregroundStyle(palette.secondaryText)
                }
                .buttonStyle(.plain)
                .help("查看详情")
            }
            .padding(.horizontal, 2)
        }
        .frame(width: 274)
        .contentShape(Rectangle())
        .onHover { isHovered = $0 }
        .onTapGesture { onPlay() }
    }
}

struct SectionHeaderBar: View {
    @Environment(\.luminoPalette) private var palette
    let title: String
    var subtitle: String? = nil
    var actionTitle: String? = nil
    var action: (() -> Void)? = nil

    var body: some View {
        HStack(alignment: .firstTextBaseline) {
            HStack(alignment: .firstTextBaseline, spacing: 10) {
                Text(title)
                    .font(.system(size: 20, weight: .bold))
                    .foregroundStyle(palette.foreground)
                if let subtitle {
                    Text(subtitle)
                        .font(.system(size: 12.5))
                        .foregroundStyle(palette.tertiaryText)
                }
            }
            Spacer()
            if let actionTitle, let action {
                Button(action: action) {
                    HStack(spacing: 4) {
                        Text(actionTitle)
                        Image(systemName: "chevron.right")
                            .font(.system(size: 11, weight: .semibold))
                    }
                    .font(.system(size: 12.5, weight: .medium))
                    .foregroundStyle(palette.secondaryText)
                }
                .buttonStyle(.plain)
            }
        }
    }
}
