import Foundation

final class StoreDecodingDiagnostics: @unchecked Sendable {
    static let key = CodingUserInfoKey(rawValue: "Lumino.storeDiagnostics")
    private let lock = NSLock()
    private var count = 0
    var recoveredFields: Int { lock.withLock { count } }
    func recordFallback() { lock.withLock { count += 1 } }
}

extension KeyedDecodingContainer {
    /// Decodes a value if present, falling back to `defaultValue` when the key is missing,
    /// has an unknown enum raw value, or has a mismatched type (prevents single-field corruption from wiping store.json).
    func decodeLossy<T: Decodable>(_ type: T.Type, forKey key: Key, default defaultValue: T) -> T {
        do {
            return try decodeIfPresent(T.self, forKey: key) ?? defaultValue
        } catch {
            if let infoKey = StoreDecodingDiagnostics.key,
               let decoder = try? superDecoder(forKey: key),
               let diagnostics = decoder.userInfo[infoKey] as? StoreDecodingDiagnostics {
                diagnostics.recordFallback()
            }
            return defaultValue
        }
    }
}

struct LossyArray<Element: Decodable>: Decodable {
    let elements: [Element]
    let droppedCount: Int

    private struct AnyDecodable: Decodable {}

    init(elements: [Element] = [], droppedCount: Int = 0) {
        self.elements = elements
        self.droppedCount = droppedCount
    }

    init(from decoder: Decoder) throws {
        var container = try decoder.unkeyedContainer()
        var valid: [Element] = []
        var dropped = 0
        while !container.isAtEnd {
            if let item = try? container.decode(Element.self) {
                valid.append(item)
            } else {
                _ = try container.decode(AnyDecodable.self)
                dropped += 1
            }
        }
        self.elements = valid
        self.droppedCount = dropped
    }
}

enum SidebarTab: String, CaseIterable, Identifiable {
    case home
    case library
    case search
    case favorites
    case history
    case sources
    case settings

    var id: String { rawValue }

    var title: String {
        switch self {
        case .home: return "首页"
        case .library: return "片库"
        case .search: return "搜索"
        case .favorites: return "收藏"
        case .history: return "观看历史"
        case .sources: return "媒体源"
        case .settings: return "设置"
        }
    }

    var systemImage: String {
        switch self {
        case .home: return "sparkles.tv"
        case .library: return "square.grid.2x2"
        case .search: return "magnifyingglass"
        case .favorites: return "heart"
        case .history: return "clock.arrow.circlepath"
        case .sources: return "externaldrive.connected.to.line.below"
        case .settings: return "gearshape"
        }
    }
}

enum Anime4KMode: String, Codable, CaseIterable, Identifiable {
    case off
    case realVideo
    case performance
    case quality

    var id: String { rawValue }

    var title: String {
        switch self {
        case .off: return "关闭"
        case .realVideo: return "真人高清增强 (CAS)"
        case .performance: return "动画性能模式 (Anime4K S)"
        case .quality: return "动画画质模式 (Anime4K M)"
        }
    }

    var shortTitle: String {
        switch self {
        case .off: return "关闭"
        case .realVideo: return "真人增强"
        case .performance: return "A4K 性能"
        case .quality: return "A4K 画质"
        }
    }

    var badgeLabel: String {
        switch self {
        case .off: return ""
        case .realVideo: return "真人超分"
        case .performance: return "Anime4K 性能"
        case .quality: return "Anime4K 画质"
        }
    }

    var chipLabel: String {
        switch self {
        case .off: return "超分"
        case .realVideo: return "真人超分"
        case .performance: return "A4K 性能"
        case .quality: return "A4K 画质"
        }
    }

    var sidebarTag: String {
        switch self {
        case .off: return ""
        case .realVideo: return "CAS"
        case .performance, .quality: return "A4K"
        }
    }
}

enum StreamQualityPreference: String, Codable, CaseIterable, Identifiable {
    case best
    case p1080
    case p720

    var id: String { rawValue }

    var label: String {
        switch self {
        case .best: return "最高 (≤4K)"
        case .p1080: return "1080P"
        case .p720: return "720P"
        }
    }

    var ytdlpFormatSelector: String {
        ytdlpFormatSelector(preferHLS: false)
    }

    func ytdlpFormatSelector(preferHLS: Bool) -> String {
        let maxHeight: Int
        switch self {
        case .best: maxHeight = 2160
        case .p1080: maxHeight = 1080
        case .p720: maxHeight = 720
        }
        if preferHLS {
            // YouTube HTTPS TVHTML5 audio frequently returns 403 without a PO Token,
            // whereas HLS (m3u8_native) serves 1080p/4K VP9 video + 128kbps AAC audio reliably.
            return "bestvideo[height<=\(maxHeight)][protocol^=m3u8]+bestaudio[protocol^=m3u8]/bestvideo[height<=\(maxHeight)]+bestaudio[protocol^=m3u8]/bestvideo[height<=\(maxHeight)]+bestaudio/best[height<=\(maxHeight)]/best"
        }
        return "bestvideo[height<=\(maxHeight)]+bestaudio/best[height<=\(maxHeight)]/best"
    }
}

enum StreamResolverMode: String, Codable, CaseIterable, Identifiable {
    case auto
    case direct
    case ytdlp

    var id: String { rawValue }

    var label: String {
        switch self {
        case .auto: return "自动识别"
        case .direct: return "直链 / 直播流"
        case .ytdlp: return "网页解析 (yt-dlp)"
        }
    }
}

struct EmbyServer: Identifiable, Codable, Hashable {
    var id: UUID = UUID()
    var name: String
    var baseURL: String
    var backupURLs: [String] = []
    var activeURLIndex: Int = 0
    var username: String
    var accessToken: String
    var userId: String
    var serverId: String = ""
    var allowInsecureTLS: Bool = false
    var addedAt: Date = Date()

    init(
        id: UUID = UUID(),
        name: String,
        baseURL: String,
        backupURLs: [String] = [],
        activeURLIndex: Int = 0,
        username: String,
        accessToken: String,
        userId: String,
        serverId: String = "",
        allowInsecureTLS: Bool = false,
        addedAt: Date = Date()
    ) {
        self.id = id
        self.name = name
        self.baseURL = baseURL
        self.backupURLs = backupURLs
        self.activeURLIndex = activeURLIndex
        self.username = username
        self.accessToken = accessToken
        self.userId = userId
        self.serverId = serverId
        self.allowInsecureTLS = allowInsecureTLS
        self.addedAt = addedAt
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        baseURL = try c.decode(String.self, forKey: .baseURL)
        accessToken = try c.decode(String.self, forKey: .accessToken)
        userId = try c.decode(String.self, forKey: .userId)
        id = c.decodeLossy(UUID.self, forKey: .id, default: UUID())
        name = c.decodeLossy(String.self, forKey: .name, default: URL(string: baseURL)?.host ?? "Emby")
        backupURLs = c.decodeLossy([String].self, forKey: .backupURLs, default: [])
        activeURLIndex = c.decodeLossy(Int.self, forKey: .activeURLIndex, default: 0)
        username = c.decodeLossy(String.self, forKey: .username, default: "")
        serverId = c.decodeLossy(String.self, forKey: .serverId, default: "")
        allowInsecureTLS = c.decodeLossy(Bool.self, forKey: .allowInsecureTLS, default: false)
        addedAt = c.decodeLossy(Date.self, forKey: .addedAt, default: Date())
    }

    func editingWithoutPassword(base: String, login: String, name: String,
                                backups: [String], allowSelfSigned: Bool) -> EmbyServer? {
        let normalized = Self.normalizeURL(base)
        guard normalized == Self.normalizeURL(baseURL), login == username else { return nil }
        var updated = self
        let label = name.trimmingCharacters(in: .whitespacesAndNewlines)
        if !label.isEmpty { updated.name = label }
        updated.baseURL = normalized
        updated.backupURLs = backups.map(Self.normalizeURL).filter { !$0.isEmpty && $0 != normalized }
        updated.activeURLIndex = updated.allURLs.firstIndex(of: activeURL) ?? 0
        updated.allowInsecureTLS = allowSelfSigned
        return updated
    }

    func hasSameHistoryOwner(as other: EmbyServer) -> Bool {
        guard !userId.isEmpty, userId == other.userId else { return false }
        if !serverId.isEmpty && !other.serverId.isEmpty { return serverId == other.serverId }
        return Self.normalizeURL(baseURL) == Self.normalizeURL(other.baseURL)
    }

    var allURLs: [String] {
        var list = [Self.normalizeURL(baseURL)]
        for url in backupURLs {
            let norm = Self.normalizeURL(url)
            if !norm.isEmpty && !list.contains(norm) {
                list.append(norm)
            }
        }
        return list
    }

    var activeURL: String {
        let urls = allURLs
        guard !urls.isEmpty else { return Self.normalizeURL(baseURL) }
        let safeIndex = max(0, min(activeURLIndex, urls.count - 1))
        return urls[safeIndex]
    }

    static func normalizeURL(_ raw: String) -> String {
        var s = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        while s.hasSuffix("/") {
            s.removeLast()
        }
        if !s.isEmpty && !s.lowercased().hasPrefix("http://") && !s.lowercased().hasPrefix("https://") {
            s = "https://" + s
        }
        // Strip redundant default ports (:443 for https, :80 for http) so strict reverse proxies
        // and 302 redirect matchers never choke on explicit default ports like https://host:443/...
        if var comps = URLComponents(string: s), let scheme = comps.scheme?.lowercased() {
            if (scheme == "https" && comps.port == 443) || (scheme == "http" && comps.port == 80) {
                comps.port = nil
                if var cleaned = comps.string {
                    while cleaned.hasSuffix("/") {
                        cleaned.removeLast()
                    }
                    s = cleaned
                }
            }
        }
        return s
    }
}

struct EmbyLibraryViewItem: Identifiable, Codable, Hashable {
    let id: String
    let name: String
    let collectionType: String?
}

enum EmbyDateParser {
    /// Parses Emby/Jellyfin ISO-8601 timestamps (including .NET 7-digit fractional seconds
    /// like `1997-04-19T00:00:00.0000000Z`, timezone offsets `+08:00`, or date-only `1997-04-19`)
    /// into UTC seconds since Unix epoch. Rejects .NET sentinel dates such as `0001-01-01`.
    nonisolated static func parseTimestamp(_ raw: String?) -> Double? {
        guard let raw else { return nil }
        let bytes = Array(raw.trimmingCharacters(in: .whitespacesAndNewlines).utf8)
        guard bytes.count >= 10 else { return nil }

        func digits(_ start: Int, _ count: Int) -> Int? {
            guard start + count <= bytes.count else { return nil }
            var value = 0
            for i in start..<(start + count) {
                let b = bytes[i]
                guard b >= 48 && b <= 57 else { return nil }
                value = value * 10 + Int(b - 48)
            }
            return value
        }

        guard bytes[4] == 45, bytes[7] == 45,
              let year = digits(0, 4),
              let month = digits(5, 2),
              let day = digits(8, 2),
              (1800...2200).contains(year),
              (1...12).contains(month),
              (1...31).contains(day) else {
            return nil
        }

        var hour = 0
        var minute = 0
        var second = 0
        var fraction = 0.0
        var tzOffsetSeconds = 0

        if bytes.count > 10 {
            let sep = bytes[10]
            if sep == 84 || sep == 116 || sep == 32 { // 'T', 't', ' '
                guard bytes.count >= 19,
                      bytes[13] == 58, bytes[16] == 58,
                      let h = digits(11, 2),
                      let m = digits(14, 2),
                      let s = digits(17, 2),
                      (0...23).contains(h),
                      (0...59).contains(m),
                      (0...60).contains(s) else {
                    return nil
                }
                hour = h
                minute = m
                second = s

                var idx = 19
                if idx < bytes.count, bytes[idx] == 46 { // '.'
                    idx += 1
                    var scale = 0.1
                    var sawDigit = false
                    while idx < bytes.count, bytes[idx] >= 48 && bytes[idx] <= 57 {
                        sawDigit = true
                        if scale >= 1e-9 {
                            fraction += Double(bytes[idx] - 48) * scale
                            scale *= 0.1
                        }
                        idx += 1
                    }
                    guard sawDigit else { return nil }
                }

                if idx < bytes.count {
                    let tz = bytes[idx]
                    if tz == 90 || tz == 122 { // 'Z', 'z'
                        idx += 1
                    } else if tz == 43 || tz == 45 { // '+', '-'
                        let sign = tz == 43 ? 1 : -1
                        idx += 1
                        guard let tzH = digits(idx, 2), (0...23).contains(tzH) else { return nil }
                        idx += 2
                        if idx < bytes.count, bytes[idx] == 58 { idx += 1 }
                        let tzM: Int
                        if idx + 2 <= bytes.count, let parsedM = digits(idx, 2), (0...59).contains(parsedM) {
                            tzM = parsedM
                            idx += 2
                        } else if idx == bytes.count {
                            tzM = 0
                        } else {
                            return nil
                        }
                        tzOffsetSeconds = sign * (tzH * 3600 + tzM * 60)
                    } else {
                        return nil
                    }
                }
                guard idx == bytes.count else { return nil }
            } else {
                return nil
            }
        }

        // Exact Gregorian days since Unix epoch (Howard Hinnant's civil-from-days formula)
        let y = month <= 2 ? year - 1 : year
        let era = (y >= 0 ? y : y - 399) / 400
        let yoe = y - era * 400
        let mPrime = month + (month > 2 ? -3 : 9)
        let doy = (153 * mPrime + 2) / 5 + day - 1
        let doe = yoe * 365 + yoe / 4 - yoe / 100 + doy
        let daysSinceEpoch = era * 146097 + doe - 719468

        let totalSeconds = Double(daysSinceEpoch) * 86_400.0
            + Double(hour * 3600 + minute * 60 + second - tzOffsetSeconds)
            + fraction
        return totalSeconds.isFinite ? totalSeconds : nil
    }

    nonisolated static func extractYear(_ raw: String?) -> Int? {
        guard let raw else { return nil }
        let bytes = Array(raw.trimmingCharacters(in: .whitespacesAndNewlines).utf8)
        guard bytes.count >= 4 else { return nil }
        var year = 0
        for i in 0..<4 {
            let b = bytes[i]
            guard b >= 48 && b <= 57 else { return nil }
            year = year * 10 + Int(b - 48)
        }
        return (1800...2200).contains(year) ? year : nil
    }
}

struct EmbyMediaItem: Identifiable, Hashable {
    let id: String
    let serverId: UUID?
    let name: String
    let originalTitle: String?
    let type: String // Movie, Series, Episode, Season, Video, Local
    let overview: String?
    let productionYear: Int?
    let premiereDate: String?
    let dateCreated: String?
    let communityRating: Double?
    let officialRating: String?
    let runTimeTicks: Int64?
    let genres: [String]
    let studios: [String]
    let people: [EmbyPerson]
    let seriesId: String?
    let seriesName: String?
    let seasonId: String?
    let seasonName: String?
    let parentIndexNumber: Int? // Season number
    let indexNumber: Int? // Episode number
    let playbackPositionTicks: Int64
    let isPlayed: Bool
    let isFavorite: Bool
    let primaryImageTag: String?
    let backdropImageTag: String?
    let parentBackdropItemId: String?
    let parentBackdropImageTag: String?
    let mediaSources: [EmbyMediaSource]
    let localFilePath: String?

    var durationSeconds: Double {
        guard let ticks = runTimeTicks, ticks > 0 else { return 0 }
        return Double(ticks) / 10_000_000.0
    }

    var effectiveReleaseYear: Int? {
        if let year = productionYear, (1800...2200).contains(year) {
            return year
        }
        return EmbyDateParser.extractYear(premiereDate)
    }

    var premiereDateTimestamp: Double? {
        EmbyDateParser.parseTimestamp(premiereDate)
    }

    var dateCreatedTimestamp: Double? {
        EmbyDateParser.parseTimestamp(dateCreated)
    }

    var playbackPositionSeconds: Double {
        Double(playbackPositionTicks) / 10_000_000.0
    }

    var canResume: Bool {
        progressFraction > 0.01 && !WatchHistoryEntry.completed(position: playbackPositionSeconds, duration: durationSeconds)
    }

    var progressFraction: Double {
        guard durationSeconds > 1 else { return 0 }
        return min(1.0, max(0.0, playbackPositionSeconds / durationSeconds))
    }

    var displayTitle: String {
        if type == "Episode", let sName = seriesName {
            if let s = parentIndexNumber, let e = indexNumber {
                return "\(sName) · S\(String(format: "%02d", s))E\(String(format: "%02d", e)) \(name)"
            }
            return "\(sName) · \(name)"
        }
        return name
    }

    var episodeCode: String? {
        if let s = parentIndexNumber, let e = indexNumber {
            return "S\(String(format: "%02d", s))E\(String(format: "%02d", e))"
        } else if let e = indexNumber {
            return "第 \(e) 集"
        }
        return nil
    }

    var localizedTypeLabel: String {
        switch type {
        case "Series": return "剧集"
        case "Movie": return "电影"
        case "Episode": return "单集"
        case "BoxSet": return "合集"
        case "Season": return "季"
        case "Video": return "视频"
        case "Local": return "本地"
        default: return type
        }
    }

    var qualityBadges: [String] {
        guard let source = mediaSources.first else { return [] }
        var badges: [String] = []
        if let video = source.mediaStreams.first(where: { $0.type == "Video" }) {
            if let h = video.height {
                if h >= 2100 { badges.append("4K") }
                else if h >= 1000 { badges.append("1080P") }
                else if h >= 700 { badges.append("720P") }
            }
            if let range = video.videoRange, !range.isEmpty, range.uppercased() != "SDR" {
                badges.append(range.uppercased())
            }
            if let codec = video.codec, !codec.isEmpty {
                badges.append(codec.uppercased())
            }
        }
        if let container = source.container, !container.isEmpty {
            badges.append(container.uppercased())
        }
        return Array(badges.prefix(4))
    }
}

struct EmbyPerson: Identifiable, Hashable {
    let id: String
    let name: String
    let role: String?
    let type: String?
}

struct EmbyMediaSource: Identifiable, Hashable {
    let id: String
    let name: String?
    let container: String?
    let size: Int64?
    let bitrate: Int?
    let directStreamUrl: String?
    let transcodingUrl: String?
    let supportsDirectPlay: Bool
    let supportsDirectStream: Bool
    let supportsTranscoding: Bool
    let mediaStreams: [EmbyMediaStream]

    init(
        id: String,
        name: String?,
        container: String?,
        size: Int64?,
        bitrate: Int?,
        directStreamUrl: String?,
        transcodingUrl: String? = nil,
        supportsDirectPlay: Bool,
        supportsDirectStream: Bool,
        supportsTranscoding: Bool = false,
        mediaStreams: [EmbyMediaStream]
    ) {
        self.id = id
        self.name = name
        self.container = container
        self.size = size
        self.bitrate = bitrate
        self.directStreamUrl = directStreamUrl
        self.transcodingUrl = transcodingUrl
        self.supportsDirectPlay = supportsDirectPlay
        self.supportsDirectStream = supportsDirectStream
        self.supportsTranscoding = supportsTranscoding
        self.mediaStreams = mediaStreams
    }

    var formattedSize: String? {
        guard let size, size > 0 else { return nil }
        return ByteCountFormatter.string(fromByteCount: size, countStyle: .file)
    }

    var formattedBitrate: String? {
        guard let bitrate, bitrate > 0 else { return nil }
        let mbps = Double(bitrate) / 1_000_000.0
        return String(format: "%.1f Mbps", mbps)
    }
}

struct EmbyMediaStream: Identifiable, Hashable {
    var id: Int { index }
    let index: Int
    let type: String // Video, Audio, Subtitle
    let codec: String?
    let language: String?
    let displayTitle: String?
    let title: String?
    let width: Int?
    let height: Int?
    let videoRange: String?
    let isDefault: Bool
    let isExternal: Bool
    let deliveryUrl: String?
}

struct WatchHistoryEntry: Identifiable, Codable, Hashable {
    let id: String // "emby:<serverId>:<itemId>" or "local:<path>"
    var title: String
    var subtitle: String?
    var itemType: String
    var serverId: UUID?
    var embyItemId: String?
    var seriesId: String?
    var seasonNumber: Int?
    var episodeNumber: Int?
    var localFilePath: String?
    var posterURL: String?
    var backdropURL: String?
    var positionSeconds: Double
    var durationSeconds: Double
    var lastWatchedAt: Date

    init(
        id: String,
        title: String,
        subtitle: String?,
        itemType: String,
        serverId: UUID?,
        embyItemId: String?,
        seriesId: String?,
        seasonNumber: Int?,
        episodeNumber: Int?,
        localFilePath: String?,
        posterURL: String?,
        backdropURL: String?,
        positionSeconds: Double,
        durationSeconds: Double,
        lastWatchedAt: Date
    ) {
        self.id = id
        self.title = title
        self.subtitle = subtitle
        self.itemType = itemType
        self.serverId = serverId
        self.embyItemId = embyItemId
        self.seriesId = seriesId
        self.seasonNumber = seasonNumber
        self.episodeNumber = episodeNumber
        self.localFilePath = localFilePath
        self.posterURL = EmbyClient.stripSensitiveQueryParams(from: posterURL)
        self.backdropURL = EmbyClient.stripSensitiveQueryParams(from: backdropURL)
        self.positionSeconds = positionSeconds
        self.durationSeconds = durationSeconds
        self.lastWatchedAt = lastWatchedAt
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decode(String.self, forKey: .id)
        title = c.decodeLossy(String.self, forKey: .title, default: "未知影片")
        subtitle = c.decodeLossy(String?.self, forKey: .subtitle, default: nil)
        itemType = c.decodeLossy(String.self, forKey: .itemType, default: "Video")
        serverId = c.decodeLossy(UUID?.self, forKey: .serverId, default: nil)
        embyItemId = c.decodeLossy(String?.self, forKey: .embyItemId, default: nil)
        seriesId = c.decodeLossy(String?.self, forKey: .seriesId, default: nil)
        seasonNumber = c.decodeLossy(Int?.self, forKey: .seasonNumber, default: nil)
        episodeNumber = c.decodeLossy(Int?.self, forKey: .episodeNumber, default: nil)
        localFilePath = c.decodeLossy(String?.self, forKey: .localFilePath, default: nil)
        // Automatically sanitize any legacy persisted URLs that contained api_key tokens
        posterURL = EmbyClient.stripSensitiveQueryParams(from: c.decodeLossy(String?.self, forKey: .posterURL, default: nil))
        backdropURL = EmbyClient.stripSensitiveQueryParams(from: c.decodeLossy(String?.self, forKey: .backdropURL, default: nil))
        positionSeconds = c.decodeLossy(Double.self, forKey: .positionSeconds, default: 0)
        durationSeconds = c.decodeLossy(Double.self, forKey: .durationSeconds, default: 0)
        lastWatchedAt = c.decodeLossy(Date.self, forKey: .lastWatchedAt, default: Date())
    }

    var progress: Double {
        guard durationSeconds > 1 else { return 0 }
        return min(1.0, max(0.0, positionSeconds / durationSeconds))
    }

    static func completed(position: Double, duration: Double) -> Bool {
        guard duration.isFinite, duration > 0, position.isFinite else { return false }
        return position >= duration * 0.96 || (duration > 30 && duration - position <= 15)
    }

    var isCompleted: Bool {
        Self.completed(position: positionSeconds, duration: durationSeconds)
    }
}

struct PlaybackRequest: Identifiable, Equatable {
    let id = UUID()
    let title: String
    let seriesTitle: String?
    let seasonNumber: Int?
    let episodeNumber: Int?
    let streamURL: URL
    let externalAudioURL: URL?
    let headers: [String: String]
    let httpProxy: String?
    let hasFallenBackToProxy: Bool
    let expectedBitrateBps: Int?
    let allowInsecureTLS: Bool
    let startPosition: Double
    let durationHint: Double
    let isLocal: Bool
    let isLive: Bool
    let localFilePath: String?
    let localPlaylist: [URL]
    let sourceURLString: String?
    let qualityPreference: StreamQualityPreference
    let resolverMode: StreamResolverMode
    let customReferer: String?
    let customUserAgent: String?
    let server: EmbyServer?
    let embyItem: EmbyMediaItem?
    let mediaSourceId: String?
    let isTranscoding: Bool
    let playbackSession: EmbyPlaybackSession
    let externalSubtitles: [ExternalSubtitleTrack]
    let playlist: [EmbyMediaItem]
    let currentIndex: Int

    init(
        title: String,
        seriesTitle: String?,
        seasonNumber: Int?,
        episodeNumber: Int?,
        streamURL: URL,
        externalAudioURL: URL? = nil,
        headers: [String: String],
        httpProxy: String? = nil,
        hasFallenBackToProxy: Bool = false,
        expectedBitrateBps: Int? = nil,
        allowInsecureTLS: Bool,
        startPosition: Double,
        durationHint: Double,
        isLocal: Bool,
        isLive: Bool = false,
        localFilePath: String?,
        localPlaylist: [URL] = [],
        sourceURLString: String? = nil,
        qualityPreference: StreamQualityPreference = .best,
        resolverMode: StreamResolverMode = .auto,
        customReferer: String? = nil,
        customUserAgent: String? = nil,
        server: EmbyServer?,
        embyItem: EmbyMediaItem?,
        mediaSourceId: String?,
        isTranscoding: Bool = false,
        playbackSession: EmbyPlaybackSession = .init(id: nil, method: .directStream),
        externalSubtitles: [ExternalSubtitleTrack],
        playlist: [EmbyMediaItem],
        currentIndex: Int
    ) {
        self.title = title
        self.seriesTitle = seriesTitle
        self.seasonNumber = seasonNumber
        self.episodeNumber = episodeNumber
        self.streamURL = streamURL
        self.externalAudioURL = externalAudioURL
        self.headers = headers
        self.httpProxy = httpProxy
        self.hasFallenBackToProxy = hasFallenBackToProxy
        self.expectedBitrateBps = expectedBitrateBps
        self.allowInsecureTLS = allowInsecureTLS
        self.startPosition = startPosition
        self.durationHint = durationHint
        self.isLocal = isLocal
        self.isLive = isLive
        self.localFilePath = localFilePath
        self.localPlaylist = localPlaylist
        self.sourceURLString = sourceURLString
        self.qualityPreference = qualityPreference
        self.resolverMode = resolverMode
        self.customReferer = customReferer
        self.customUserAgent = customUserAgent
        self.server = server
        self.embyItem = embyItem
        self.mediaSourceId = mediaSourceId
        self.isTranscoding = isTranscoding
        self.playbackSession = playbackSession
        self.externalSubtitles = externalSubtitles
        self.playlist = playlist
        self.currentIndex = currentIndex
    }

    var isRemoteStream: Bool {
        !isLocal && embyItem == nil
    }

    static func == (lhs: PlaybackRequest, rhs: PlaybackRequest) -> Bool {
        lhs.id == rhs.id
    }
}

enum LuminoVersion {
    static let fallback = "1.7.1"
    static let build = 21
    static var current: String {
        (Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String)
            .flatMap { $0.isEmpty ? nil : $0 } ?? fallback
    }
}

/// Unified effective-start-position resolution shared by initial launch, in-session episode switching,
/// and next-episode prefetching.
/// Priority:
/// 1. Explicit start override (e.g. "从头播放" or explicit timestamp)
/// 2. Latest confirmed progress recorded in the current player session for `(serverId, itemId)`
///    (0 when completed or restarted, overriding stale snapshot metadata from when the list loaded)
/// 3. Server-reported progress on `item` (preserves newer cross-device progress on fresh launch)
/// 4. Local watch history fallback when the server reported no progress
enum EmbyResumePolicy {
    static func sessionKey(serverId: UUID, itemId: String) -> String {
        "\(serverId.uuidString):\(itemId)"
    }

    static func effectiveStartPosition(
        explicitStart: Double? = nil,
        sessionConfirmedPosition: Double? = nil,
        item: EmbyMediaItem,
        localHistoryEntry: WatchHistoryEntry?
    ) -> Double {
        let duration = item.durationSeconds
        if let explicitStart, explicitStart.isFinite {
            let clamped = max(0, explicitStart)
            return WatchHistoryEntry.completed(position: clamped, duration: duration) ? 0 : clamped
        }
        if let sessionPos = sessionConfirmedPosition, sessionPos.isFinite {
            let clamped = max(0, sessionPos)
            return WatchHistoryEntry.completed(position: clamped, duration: duration) ? 0 : clamped
        }
        let rawStart: Double
        if item.progressFraction > 0.01 {
            rawStart = item.playbackPositionSeconds
        } else if item.isPlayed && item.playbackPositionSeconds == 0 {
            return 0
        } else if let local = localHistoryEntry, !local.isCompleted, local.progress > 0.01 {
            rawStart = local.positionSeconds
        } else {
            rawStart = 0
        }
        return WatchHistoryEntry.completed(position: rawStart, duration: duration) ? 0 : rawStart
    }
}

enum SubtitleLanguagePreference: String, Codable, CaseIterable, Identifiable {
    case simplifiedChinese
    case traditionalChinese
    case english
    case firstAvailable

    var id: String { rawValue }

    var title: String {
        switch self {
        case .simplifiedChinese: return "简体中文优先"
        case .traditionalChinese: return "繁体中文优先"
        case .english: return "英文优先"
        case .firstAvailable: return "默认首轨"
        }
    }

    var mpvSlang: String {
        switch self {
        case .simplifiedChinese: return "chs,sc,zh-cn,zh-hans,zh,chi,zho,cht,tc,zh-tw,zh-hk"
        case .traditionalChinese: return "cht,tc,zh-tw,zh-hk,zh-hant,zh,chi,zho,chs,sc"
        case .english: return "en,eng,en-us,en-gb"
        case .firstAvailable: return ""
        }
    }
}

enum PlaybackSpeedScale {
    static let minSpeed: Double = 0.25
    static let maxSpeed: Double = 4.0
    static let fineCutoffSpeed: Double = 2.0
    /// 80% of slider track covers the high-frequency 0.25x–2.00x range (~5.5 pt per 0.05x step),
    /// while 2.00x–4.00x uses the remaining 20%.
    static let fineTrackFraction: Double = 0.80
    static let fineStep: Double = 0.05
    static let coarseDragStep: Double = 0.10

    static func fraction(for speed: Double) -> Double {
        guard speed.isFinite else { return fraction(for: 1.0) }
        let clamped = min(maxSpeed, max(minSpeed, speed))
        if clamped <= fineCutoffSpeed {
            return (clamped - minSpeed) / (fineCutoffSpeed - minSpeed) * fineTrackFraction
        }
        return fineTrackFraction + (clamped - fineCutoffSpeed) / (maxSpeed - fineCutoffSpeed) * (1.0 - fineTrackFraction)
    }

    static func speed(fromFraction fraction: Double) -> Double {
        guard fraction.isFinite else { return 1.0 }
        let f = min(1.0, max(0.0, fraction))
        let raw: Double
        let step: Double
        if f <= fineTrackFraction {
            raw = minSpeed + (f / fineTrackFraction) * (fineCutoffSpeed - minSpeed)
            step = fineStep
        } else {
            raw = fineCutoffSpeed + ((f - fineTrackFraction) / (1.0 - fineTrackFraction)) * (maxSpeed - fineCutoffSpeed)
            step = coarseDragStep
        }
        let snapped = (raw / step).rounded() * step
        return min(maxSpeed, max(minSpeed, (snapped * 100).rounded() / 100))
    }

    static func stepped(from current: Double, delta: Double) -> Double {
        guard current.isFinite, delta.isFinite else { return 1.0 }
        let next = ((current + delta) / fineStep).rounded() * fineStep
        return min(maxSpeed, max(minSpeed, (next * 100).rounded() / 100))
    }

    static func fixedLabel(_ speed: Double) -> String {
        let safe = speed.isFinite ? min(maxSpeed, max(minSpeed, speed)) : 1.0
        return String(format: "%.2f×", safe)
    }

    static func presetLabel(_ speed: Double) -> String {
        let safe = speed.isFinite ? min(maxSpeed, max(minSpeed, speed)) : 1.0
        return String(format: "%.3g×", safe)
    }
}

struct AppPreferences: Codable, Equatable {
    var themeMode: ThemeMode = .dark
    var reduceTransparency: Bool = false
    var hardwareDecoding: Bool = true
    var enableHDRNativeOutput: Bool = true
    var anime4KMode: Anime4KMode = .off
    var defaultVolume: Double = 100
    var defaultSpeed: Double = 1.0
    var prefetchNextEpisode = false
    var speedShortcuts = false
    var rememberSpeed = true
    var previousSpeed = 1.5

    mutating func selectSpeed(_ value: Double) {
        guard value.isFinite else { return }
        defaultSpeed = min(PlaybackSpeedScale.maxSpeed, max(PlaybackSpeedScale.minSpeed, (value * 100).rounded() / 100))
        if defaultSpeed != 1 { previousSpeed = defaultSpeed }
    }

    var autoPlayNextEpisode: Bool = true
    var skipIntroSeconds: Double = 0
    var autoSelectSubtitle: Bool = true
    var preferredSubtitleLanguage: SubtitleLanguagePreference = .simplifiedChinese
    var liftSubtitleForHUD: Bool = true
    var subtitleFontName: String = ""
    var subtitleFontSize: Double = 46
    var overrideASSSubtitleFont: Bool = false
    var embyUseSystemProxy: Bool = false
    var embyAutoFallbackToSystemProxy: Bool = false
    var danmaku: DanmakuSettings = DanmakuSettings()

    init() {}

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        themeMode = c.decodeLossy(ThemeMode.self, forKey: .themeMode, default: .dark)
        reduceTransparency = c.decodeLossy(Bool.self, forKey: .reduceTransparency, default: false)
        hardwareDecoding = c.decodeLossy(Bool.self, forKey: .hardwareDecoding, default: true)
        enableHDRNativeOutput = c.decodeLossy(Bool.self, forKey: .enableHDRNativeOutput, default: true)
        anime4KMode = c.decodeLossy(Anime4KMode.self, forKey: .anime4KMode, default: .off)
        defaultVolume = c.decodeLossy(Double.self, forKey: .defaultVolume, default: 100)
        defaultSpeed = c.decodeLossy(Double.self, forKey: .defaultSpeed, default: 1.0)
        prefetchNextEpisode = c.decodeLossy(Bool.self, forKey: .prefetchNextEpisode, default: false)
        rememberSpeed = c.decodeLossy(Bool.self, forKey: .rememberSpeed, default: true)
        speedShortcuts = c.decodeLossy(Bool.self, forKey: .speedShortcuts, default: false)
        previousSpeed = c.decodeLossy(Double.self, forKey: .previousSpeed, default: 1.5)
        if !(0.25...4).contains(previousSpeed) || previousSpeed == 1 { previousSpeed = 1.5 }
        selectSpeed(defaultSpeed)
        autoPlayNextEpisode = c.decodeLossy(Bool.self, forKey: .autoPlayNextEpisode, default: true)
        skipIntroSeconds = c.decodeLossy(Double.self, forKey: .skipIntroSeconds, default: 0)
        autoSelectSubtitle = c.decodeLossy(Bool.self, forKey: .autoSelectSubtitle, default: true)
        preferredSubtitleLanguage = c.decodeLossy(SubtitleLanguagePreference.self, forKey: .preferredSubtitleLanguage, default: .simplifiedChinese)
        liftSubtitleForHUD = c.decodeLossy(Bool.self, forKey: .liftSubtitleForHUD, default: true)
        subtitleFontName = c.decodeLossy(String.self, forKey: .subtitleFontName, default: "")
        subtitleFontSize = c.decodeLossy(Double.self, forKey: .subtitleFontSize, default: 46)
        overrideASSSubtitleFont = c.decodeLossy(Bool.self, forKey: .overrideASSSubtitleFont, default: false)
        embyUseSystemProxy = c.decodeLossy(Bool.self, forKey: .embyUseSystemProxy, default: false)
        let rawFallback = c.decodeLossy(Bool.self, forKey: .embyAutoFallbackToSystemProxy, default: false)
        // Strict mutual exclusion: when always-use-system-proxy is enabled, auto-fallback is forced OFF.
        embyAutoFallbackToSystemProxy = embyUseSystemProxy ? false : rawFallback
        danmaku = c.decodeLossy(DanmakuSettings.self, forKey: .danmaku, default: DanmakuSettings())
    }
}
