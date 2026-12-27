import Foundation
import SwiftUI

enum DanmakuMode: Int, Codable, Hashable {
    case scroll = 1
    case bottom = 4
    case top = 5
}

struct DanmakuComment: Identifiable, Hashable {
    let id: String
    let time: Double         // seconds
    let mode: DanmakuMode
    let colorHex: UInt32
    let text: String
    let source: String       // bilibili / qq / dandanplay / local

    var color: Color {
        let r = Double((colorHex >> 16) & 0xFF) / 255.0
        let g = Double((colorHex >> 8) & 0xFF) / 255.0
        let b = Double(colorHex & 0xFF) / 255.0
        return Color(red: r, green: g, blue: b)
    }
}

enum DanmakuSourceMode: String, Codable, CaseIterable, Identifiable {
    case builtin
    case dandanplay

    var id: String { rawValue }

    var title: String {
        switch self {
        case .builtin: return "内置公开源 (B站 / 腾讯)"
        case .dandanplay: return "弹弹play 兼容接口"
        }
    }
}

enum DanmakuArea: String, Codable, CaseIterable, Identifiable {
    case quarter
    case half
    case threeQuarters
    case full

    var id: String { rawValue }

    var title: String {
        switch self {
        case .quarter: return "顶部 25%"
        case .half: return "上半屏 50%"
        case .threeQuarters: return "75% 区域"
        case .full: return "全屏 100%"
        }
    }

    var ratio: CGFloat {
        switch self {
        case .quarter: return 0.25
        case .half: return 0.50
        case .threeQuarters: return 0.75
        case .full: return 0.96
        }
    }
}

enum DanmakuFontWeight: String, Codable, CaseIterable, Identifiable {
    case regular
    case medium
    case semibold
    case bold

    var id: String { rawValue }

    var title: String {
        switch self {
        case .regular: return "常规"
        case .medium: return "中等"
        case .semibold: return "半粗"
        case .bold: return "粗体"
        }
    }

    var swiftUIWeight: Font.Weight {
        switch self {
        case .regular: return .regular
        case .medium: return .medium
        case .semibold: return .semibold
        case .bold: return .bold
        }
    }

    /// NSFontManager weight scale (5 = regular, 6 = medium, 8 = semibold, 9 = bold)
    var appKitWeight: Int {
        switch self {
        case .regular: return 5
        case .medium: return 6
        case .semibold: return 8
        case .bold: return 9
        }
    }

    var nsFontWeight: NSFont.Weight {
        switch self {
        case .regular: return .regular
        case .medium: return .medium
        case .semibold: return .semibold
        case .bold: return .bold
        }
    }
}

struct DanmakuSettings: Codable, Equatable {
    var enabled: Bool = true
    // Missing on older installations. Do not send a title until the user chooses.
    var onlineMatching: Bool?
    var confirmedHTTPHost: String?
    var validatedEndpointURL: URL? {
        let address = customApiURL.trimmingCharacters(in: .whitespacesAndNewlines)
        guard var parts = URLComponents(string: address.isEmpty ? "https://api.dandanplay.net" : address),
              let scheme = parts.scheme?.lowercased(), ["http", "https"].contains(scheme),
              let host = parts.host, !host.trimmingCharacters(in: CharacterSet(charactersIn: ". ")).isEmpty,
              !host.contains(where: { $0.isWhitespace }), (1...65535).contains(parts.port ?? 80),
              parts.user == nil, parts.password == nil, parts.query == nil, parts.fragment == nil else { return nil }
        var path = parts.percentEncodedPath
        while path.hasSuffix("/") { path.removeLast() }
        if path.lowercased().hasSuffix("/api/v2") { path.removeLast(7) }
        parts.percentEncodedPath = path
        return parts.url
    }
    var httpHost: String? {
        guard let url = validatedEndpointURL, SystemProxyDetector.needsHTTPWarning(url),
              let host = url.host else { return nil }
        return host.lowercased() + ":" + String(url.port ?? 80)
    }
    var permitsEndpoint: Bool {
        validatedEndpointURL != nil && (httpHost == nil || httpHost == confirmedHTTPHost)
    }
    var sourceMode: DanmakuSourceMode = .builtin
    var enableBilibili: Bool = true
    var enableTencent: Bool = true
    var customApiURL: String = "https://api.dandanplay.net"
    var appId: String = ""
    var appSecret: String = ""

    var needsOfficialCredentials: Bool {
        validatedEndpointURL?.host?.lowercased() == "api.dandanplay.net"
            && [appId, appSecret].contains { $0.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }
    }
    var opacity: Double = 0.88
    var fontName: String = ""
    var fontWeight: DanmakuFontWeight = .semibold
    var fontSize: Double = 22
    var area: DanmakuArea = .threeQuarters
    var duration: Double = 9.0
    var allowScroll: Bool = true
    var allowTop: Bool = true
    var allowBottom: Bool = true
    var timeOffset: Double = 0.0
    var keywordBlacklist: [String] = []
    var regexBlacklist: [String] = []

    init() {}

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        enabled = c.decodeLossy(Bool.self, forKey: .enabled, default: true)
        onlineMatching = c.decodeLossy(Bool?.self, forKey: .onlineMatching, default: nil)
        confirmedHTTPHost = c.decodeLossy(String?.self, forKey: .confirmedHTTPHost, default: nil)
        sourceMode = c.decodeLossy(DanmakuSourceMode.self, forKey: .sourceMode, default: .builtin)
        enableBilibili = c.decodeLossy(Bool.self, forKey: .enableBilibili, default: true)
        enableTencent = c.decodeLossy(Bool.self, forKey: .enableTencent, default: true)
        customApiURL = c.decodeLossy(String.self, forKey: .customApiURL, default: "https://api.dandanplay.net")
        appId = c.decodeLossy(String.self, forKey: .appId, default: "")
        appSecret = c.decodeLossy(String.self, forKey: .appSecret, default: "")
        opacity = c.decodeLossy(Double.self, forKey: .opacity, default: 0.88)
        fontName = c.decodeLossy(String.self, forKey: .fontName, default: "")
        fontWeight = c.decodeLossy(DanmakuFontWeight.self, forKey: .fontWeight, default: .semibold)
        fontSize = c.decodeLossy(Double.self, forKey: .fontSize, default: 22)
        area = c.decodeLossy(DanmakuArea.self, forKey: .area, default: .threeQuarters)
        duration = c.decodeLossy(Double.self, forKey: .duration, default: 9.0)
        allowScroll = c.decodeLossy(Bool.self, forKey: .allowScroll, default: true)
        allowTop = c.decodeLossy(Bool.self, forKey: .allowTop, default: true)
        allowBottom = c.decodeLossy(Bool.self, forKey: .allowBottom, default: true)
        timeOffset = c.decodeLossy(Double.self, forKey: .timeOffset, default: 0.0)
        keywordBlacklist = c.decodeLossy([String].self, forKey: .keywordBlacklist, default: [])
        regexBlacklist = c.decodeLossy([String].self, forKey: .regexBlacklist, default: [])
    }
}

struct DanmakuCandidate: Identifiable, Hashable {
    let id: String
    let platform: String // bilibili, qq, dandanplay
    let platformLabel: String
    let title: String
    let subtitle: String
    let episodeTitle: String?
    let episodeNumber: Int?
    let targetId: String // cid / vid / episodeId
    let extraId: String? // seasonId / cid / bvid
    var isExactEpisodeMatch: Bool = false
    var isSingleEntryMovie: Bool = false
    var commentDuration: Double?

    var explicitSeason: Int? {
        DanmakuService.seasonHint(in: title) ?? episodeTitle.flatMap(DanmakuService.seasonHint)
    }

    func isAutoLoadEligible(forTargetEpisode episode: Int?, season: Int? = nil) -> Bool {
        if let season {
            let titleSeason = DanmakuService.seasonHint(in: title)
            let episodeSeason = episodeTitle.flatMap(DanmakuService.seasonHint)
            if let titleSeason, titleSeason != season { return false }
            if let episodeSeason, episodeSeason != season { return false }
            // An unqualified E03 does not identify S02E03, or a special.
            if titleSeason == nil && episodeSeason == nil && season != 1 { return false }
        }
        guard let episode else { return isSingleEntryMovie }
        return episodeNumber == episode
    }
}

struct DanmakuSearchResult {
    let candidates: [DanmakuCandidate]
    let warnings: [String]
    var query: String = ""

    func autoCandidate(season: Int?, episode: Int?) -> DanmakuCandidate? {
        let requestedSeason = season ?? DanmakuService.seasonHint(in: query)
        var pool = candidates.filter { $0.isAutoLoadEligible(forTargetEpisode: episode, season: requestedSeason) }
        // Exact series names outrank fuzzy matches returned by other providers.
        if !query.isEmpty {
            let name = Self.seriesKey(query)
            let exact = pool.filter { Self.seriesKey($0.title) == name }
            if !exact.isEmpty { pool = exact }
        }
        if let requestedSeason {
            let explicit = pool.filter { $0.explicitSeason == requestedSeason }
            if !explicit.isEmpty { pool = explicit }
        }
        guard let best = pool.first else { return nil }
        // Same show on different providers is expected. Multiple versions of the
        // same episode on one provider need a manual choice.
        guard pool.allSatisfy({
            $0.title.caseInsensitiveCompare(best.title) == .orderedSame &&
            ($0.platform != best.platform || $0.targetId == best.targetId)
        }) else { return nil }
        return best
    }

    private static func seriesKey(_ title: String) -> String {
        let pattern = #"(?i)第\s*[0-9零〇一二两三四五六七八九十]+\s*季|\b(?:season\s*|s)\d{1,2}\b"#
        return title.replacingOccurrences(of: pattern, with: "", options: .regularExpression)
            .lowercased().filter { !$0.isWhitespace }
    }
}
