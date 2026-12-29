import Foundation
import CryptoKit
import Compression

final class DanmakuService {
    static let shared = DanmakuService()

    private let session: URLSession
    private let wbiLock = NSLock()
    private var wbiMixinKey: (key: String, fetchedAt: Date)?
    private let wbiMixinTab = [
        46, 47, 18, 2, 53, 8, 23, 32, 15, 50, 10, 31, 58, 3, 45, 35,
        27, 43, 5, 49, 33, 9, 42, 19, 29, 28, 14, 39, 12, 38, 41, 13,
        37, 48, 7, 16, 24, 55, 40, 61, 26, 17, 0, 1, 60, 51, 30, 4,
        22, 25, 54, 21, 56, 59, 6, 63, 57, 62, 11, 36, 20, 34, 44, 52
    ]

    init(session: URLSession) { self.session = session }

    private init() {
        let cfg = URLSessionConfiguration.ephemeral
        cfg.httpCookieStorage = nil
        cfg.urlCredentialStorage = nil
        cfg.urlCache = nil
        cfg.timeoutIntervalForRequest = 15
        cfg.timeoutIntervalForResource = 30
        cfg.httpAdditionalHeaders = [
            "User-Agent": "Mozilla/5.0 (Macintosh; Intel Mac OS X 10_15_7) AppleWebKit/605.1.15 (KHTML, like Gecko) Version/17.5 Safari/605.1.15"
        ]
        session = URLSession(configuration: cfg)
    }

    // MARK: - Title cleaning & Season/Episode Extraction (P1-12)

    // A release tag is meaningful only at the end of the title, before technical tags.
    // Bare four-digit years and resolution tags aren't episode numbers.
    // Explicit 第...集 / EP... markers are unambiguous and use separate patterns.
    private static let releaseNumber = #"(?!(?:19\d{2}|20\d{2})\b)(?!(?:1080|2160|4320)\b(?!\]?\s*\[\d{3,4}p))\d{1,4}"#
    private static let releaseEpisode = #"(?i)(?:\s+-\s*(\#(releaseNumber))(?:v\d+)?|\[(\#(releaseNumber))(?:v\d+)?\])(?=\s*(?:\[|\(|$))"#
    private static let releaseMetadata = #"(?:\d{3,4}p|4K|UHD|BDRip|BluRay|WEB-?DL|WebRip|REMUX|HEVC|AVC|x26[45]|H\.?26[45]|10bit|OVA|OAD|SP\d*|Movie|剧场版|简体|繁体|简繁|CHS|CHT)"#

    private static func normalizedRelease(_ raw: String) -> String {
        raw.replacingOccurrences(of: "【", with: "[").replacingOccurrences(of: "】", with: "]")
            .replacingOccurrences(of: "_", with: " ")
    }

    private static let seasonEpisodePatterns = [
        #"(?i)\bS(\d{1,2})\s*E(\d{1,4})(?:v\d+)?\b"#,
        #"(?i)\b(\d{1,2})x(\d{2,3})(?:v\d+)?\b"#
    ]

    static func extractSeasonAndEpisode(from raw: String) -> (season: Int?, episode: Int?) {
        let raw = normalizedRelease(raw)
            .replacingOccurrences(of: #"(?i)\.(mkv|mp4|avi|mov|flv|ts|m2ts|webm|rmvb)$"#, with: "", options: .regularExpression)
        let ns = raw as NSString
        let fullRange = NSRange(location: 0, length: ns.length)

        for pattern in seasonEpisodePatterns {
            guard let re = try? NSRegularExpression(pattern: pattern),
                  let match = re.firstMatch(in: raw, range: fullRange) else { continue }
            return (Int(ns.substring(with: match.range(at: 1))), Int(ns.substring(with: match.range(at: 2))))
        }

        var season: Int? = nil
        var episode: Int? = nil

        if let sRe = try? NSRegularExpression(pattern: #"(?i)(?:第\s*(\d{1,2})\s*季|\bSeason\s*(\d{1,2})\b|\bS(\d{1,2})\b)"#),
           let sm = sRe.firstMatch(in: raw, range: fullRange) {
            for idx in 1...3 where sm.range(at: idx).location != NSNotFound {
                season = Int(ns.substring(with: sm.range(at: idx)))
                break
            }
        }

        for pattern in [#"(?i)(?:第\s*(\d{1,4})\s*[集话話回]|\bEP(?:isode)?\s*(\d{1,4})(?:v\d+)?\b|\[E(\d{1,2})\])"#,
                        releaseEpisode, #"(?i)(?<!\[)\bE(\d{1,4})\b"#] {
            guard let eRe = try? NSRegularExpression(pattern: pattern),
                  let em = eRe.firstMatch(in: raw, range: fullRange) else { continue }
            for idx in 1..<em.numberOfRanges where em.range(at: idx).location != NSNotFound {
                episode = Int(ns.substring(with: em.range(at: idx)))
                return (season, episode)
            }
        }

        return (season, episode)
    }

    static func seasonHint(in title: String) -> Int? {
        if let season = extractSeasonAndEpisode(from: title).season { return season }
        guard let token = title.range(of: #"第\s*[零〇一二两三四五六七八九十]{1,3}\s*季"#, options: .regularExpression) else { return nil }
        let digits: [Character: Int] = ["零":0, "〇":0, "一":1, "二":2, "两":2, "三":3, "四":4, "五":5, "六":6, "七":7, "八":8, "九":9]
        let numeral = title[token].filter { $0 == "十" || digits[$0] != nil }
        let parts = numeral.split(separator: "十", omittingEmptySubsequences: false)
        if parts.count == 2 {
            return (parts[0].first.flatMap { digits[$0] } ?? 1) * 10 + (parts[1].first.flatMap { digits[$0] } ?? 0)
        }
        return numeral.first.flatMap { digits[$0] }
    }

    static func cleanTitleForSearch(_ raw: String) -> String {
        var s = normalizedRelease(raw)
        // Strip file extension
        s = s.replacingOccurrences(of: #"\.(mkv|mp4|avi|mov|flv|ts|m2ts|webm|rmvb)$"#, with: "", options: [.regularExpression, .caseInsensitive])
        // Preserve the title in [group][title][episode][metadata] releases.
        if let re = try? NSRegularExpression(pattern: #"(?i)^\s*\[[^\]]+\]\s*\[([^\]]+)\]\s*(?=\[\d{1,4}(?:v\d+)?\]|\[\#(releaseMetadata)(?:\b|\])|\[?(?:第\s*\d+\s*[季话話回集]|S\d{1,2}\s*E\d+|EP(?:isode)?\s*\d+|E\d{1,2}\b|\d{1,2}x\d{1,3}\b)|-\s*\d+)"#),
           let match = re.firstMatch(in: s, range: NSRange(s.startIndex..., in: s)),
           let range = Range(match.range(at: 1), in: s) {
            s = String(s[range])
        }
        s = s.replacingOccurrences(of: releaseEpisode, with: " ", options: .regularExpression)
        // Remove [SubGroup] / 【...】 tags
        s = s.replacingOccurrences(of: #"\[[^\]]*\]|【[^】]*】"#, with: " ", options: .regularExpression)
        // Remove S01E02 / EP02 / 第02集 etc.
        s = s.replacingOccurrences(of: #"(?i)\b(?:S\d{1,2}\s*E\d{1,4}|\d{1,2}x\d{2,3}|Season\s*\d{1,2}|S\d{1,2}|EP(?:isode)?\s*\d{1,4})(?:v\d+)?\b|第\s*\d{1,2}\s*季"#, with: " ", options: .regularExpression)
        s = s.replacingOccurrences(of: #"第\s*\d{1,4}\s*[集话話回]"#, with: " ", options: .regularExpression)
        // Trim Scene metadata as a unit, including channel counts and group suffixes.
        // Keep title numbers (1917, Blade Runner 2049) before a separate release year.
        if let year = s.range(of: #"(?i)(?<=[\s.])(?:19|20)\d{2}(?=[. ]+(?:\d{3,4}p|WEB|BluRay|UHD|BDRip))"#, options: .regularExpression),
           let number = Int(s[year]), number <= Calendar(identifier: .gregorian).component(.year, from: Date()) + 1 {
            s.replaceSubrange(year, with: " ")
        }
        s = s.replacingOccurrences(of: #"\s+-\s*(?:19|20)\d{2}\s*$"#, with: " ", options: .regularExpression)
        s = s.replacingOccurrences(of: #"(?i)(?<=[\s.])(?:\d{3,4}p|WEB-?DL|WebRip|BluRay|BDRip|REMUX|UHD|x26[45]|H\.?26[45]|HEVC|AAC|FLAC|DTS|TrueHD|AC3|DDP?\d|Atmos)\b.*$"#, with: " ", options: .regularExpression)
        // Parenthesized specs and loose tags can remain after removing group labels.
        s = s.replacingOccurrences(of: #"(?i)\b(2160p|1080p|720p|uhd|hdr10\+?|dv|dolby|web-?dl|webrip|bluray|bdrip|remux|x264|x265|hevc|h\.?264|h\.?265|av1|aac|flac|dts|10bit|8bit)\b|(?<=[. ])(?:4k|hdr)(?=[. ]*$)"#, with: " ", options: .regularExpression)
        s = s.replacingOccurrences(of: #"\(\s*\)|(?i)\bEP?\d{1,4}\b"#, with: " ", options: .regularExpression)
        // Remove trailing year (2024)
        s = s.replacingOccurrences(of: #"\(\s*(19|20)\d{2}\s*\)"#, with: " ", options: .regularExpression)
        // Replace dots and underscores with spaces
        s = s.replacingOccurrences(of: #"[._]+"#, with: " ", options: .regularExpression)
        // Collapse spaces
        s = s.replacingOccurrences(of: #"\s+"#, with: " ", options: .regularExpression)
        return s.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    // MARK: - High-level search & auto-match (Deterministic scoring + error surfacing — P1-12, P2-06)

    func searchCandidates(
        keyword: String,
        seasonNumber: Int? = nil,
        episodeNumber: Int?,
        settings: DanmakuSettings
    ) async -> DanmakuSearchResult {
        guard settings.onlineMatching == true else {
            return DanmakuSearchResult(candidates: [], warnings: ["未允许联网匹配"])
        }
        guard settings.sourceMode != .dandanplay || settings.permitsEndpoint else {
            let warning = settings.validatedEndpointURL == nil ? "弹幕接口地址无效，请使用 HTTP 或 HTTPS" : "请先在设置中确认 HTTP 弹幕接口"
            return DanmakuSearchResult(candidates: [], warnings: [warning])
        }
        let cleanKeyword = Self.cleanTitleForSearch(keyword)
        guard !cleanKeyword.isEmpty else { return DanmakuSearchResult(candidates: [], warnings: []) }

        if settings.sourceMode == .dandanplay {
            let res = await searchDandanplay(keyword: cleanKeyword, episodeNumber: episodeNumber, settings: settings)
            let ranked = Self.rankCandidates(res.candidates, keyword: cleanKeyword, seasonNumber: seasonNumber, episodeNumber: episodeNumber)
            return DanmakuSearchResult(candidates: ranked, warnings: res.warning.map { [$0] } ?? [], query: cleanKeyword)
        }

        // Builtin parallel search (Bilibili + Tencent Video)
        var results: [DanmakuCandidate] = []
        var warnings: [String] = []
        await withTaskGroup(of: (candidates: [DanmakuCandidate], warning: String?).self) { group in
            if settings.enableBilibili {
                group.addTask {
                    await self.searchBilibili(keyword: cleanKeyword, episodeNumber: episodeNumber)
                }
            }
            if settings.enableTencent {
                group.addTask {
                    await self.searchTencent(keyword: cleanKeyword, episodeNumber: episodeNumber)
                }
            }
            for await batch in group {
                results.append(contentsOf: batch.candidates)
                if let warn = batch.warning {
                    warnings.append(warn)
                }
            }
        }

        let ranked = Self.rankCandidates(results, keyword: cleanKeyword, seasonNumber: seasonNumber, episodeNumber: episodeNumber)
        return DanmakuSearchResult(candidates: ranked, warnings: warnings, query: cleanKeyword)
    }

    private static func rankCandidates(
        _ candidates: [DanmakuCandidate],
        keyword: String,
        seasonNumber: Int?,
        episodeNumber: Int?
    ) -> [DanmakuCandidate] {
        let normKeyword = keyword.lowercased()

        func platformBonus(_ platform: String) -> Int {
            switch platform {
            case "bilibili": return 20
            case "qq": return 10
            case "dandanplay": return 15
            default: return 0
            }
        }

        func score(_ c: DanmakuCandidate) -> Int {
            var s = platformBonus(c.platform)
            let t = c.title.lowercased()

            if t == normKeyword {
                s += 220
            } else if t.hasPrefix(normKeyword) {
                s += 150
            } else if t.contains(normKeyword) {
                s += 90
            }

            if let targetEp = episodeNumber {
                if c.episodeNumber == targetEp {
                    s += 1000
                } else {
                    s -= 300
                }
            } else if c.isSingleEntryMovie {
                s += 120
            }

            if let targetSeason = seasonNumber, targetSeason > 1 {
                let chineseDigits = ["", "一", "二", "三", "四", "五", "六", "七", "八", "九", "十"]
                let cnSeason = targetSeason < chineseDigits.count ? "第\(chineseDigits[targetSeason])季" : ""
                let numSeason = "第\(targetSeason)季"
                let sToken = "season \(targetSeason)"
                let suffixNum = " \(targetSeason)"
                if (!cnSeason.isEmpty && t.contains(cnSeason)) || t.contains(numSeason) || t.contains(sToken) || t.hasSuffix(suffixNum) {
                    s += 160
                }
            }

            return s
        }

        return candidates.sorted { a, b in
            let sa = score(a)
            let sb = score(b)
            if sa != sb { return sa > sb }
            return a.id < b.id
        }
    }

    struct CommentBudget {
        // Stop queuing work for pathological segment indexes or very slow sources.
        let deadline = ContinuousClock.now.advanced(by: .seconds(120))
        var remainingRows = 150_000
        var remainingBytes = 24 * 1024 * 1024
        mutating func accept(_ row: DanmakuComment) -> Bool {
            let bytes = row.text.utf8.count + row.id.utf8.count + row.source.utf8.count
            guard remainingRows > 0, bytes <= remainingBytes, ContinuousClock.now < deadline else { return false }
            remainingRows -= 1
            remainingBytes -= bytes
            return true
        }
    }

    struct CommentResult {
        let comments: [DanmakuComment]
        var totalSegments = 0
        var loadedSegments = 0
        var missingSegments = 0
        var budgetReached = false
        var incompleteXML = false
        var xmlFallback = false

        var pendingSegments: Int { max(0, totalSegments - loadedSegments - missingSegments) }
        var isPartial: Bool { budgetReached || incompleteXML || missingSegments > 0 || pendingSegments > 0 }
        var coverageText: String {
            if budgetReached { return "弹幕达到容量或时间上限，仅显示部分内容" }
            if incompleteXML { return "XML 不完整" }
            if xmlFallback { return "XML 弹幕池 · 非历史总量" }
            guard totalSegments > 0 else { return "本次获取" }
            var parts = ["\(loadedSegments)/\(totalSegments) 段"]
            if missingSegments > 0 { parts.append("\(missingSegments) 段失败") }
            if pendingSegments > 0 { parts.append("\(pendingSegments) 段待加载") }
            return parts.joined(separator: " · ")
        }
    }

    static func episodeIndex(_ title: String) -> Int? {
        extractSeasonAndEpisode(from: title).episode ?? Int(title.trimmingCharacters(in: .whitespaces))
    }

    func fetchComments(
        for candidate: DanmakuCandidate, settings: DanmakuSettings, position: Double = 0,
        onPreview: (@MainActor (CommentResult) -> Void)? = nil
    ) async throws -> CommentResult {
        guard settings.onlineMatching == true,
              candidate.platform != "dandanplay" || settings.permitsEndpoint else {
            throw URLError(.userAuthenticationRequired)
        }
        switch candidate.platform {
        case "bilibili":
            return try await fetchBilibiliComments(cid: candidate.targetId, duration: candidate.commentDuration, position: position, onPreview: onPreview)
        case "qq":
            return try await fetchTencentComments(vid: candidate.targetId, position: position, onPreview: onPreview)
        case "dandanplay":
            return try await fetchDandanplayComments(episodeId: candidate.targetId, settings: settings)
        default:
            throw URLError(.unsupportedURL)
        }
    }

    func loadLocalResult(url: URL) throws -> CommentResult {
        let handle = try FileHandle(forReadingFrom: url)
        defer { try? handle.close() }
        let data = try handle.read(upToCount: Self.payloadLimit + 1) ?? Data()
        guard data.count <= Self.payloadLimit else { throw URLError(.dataLengthExceedsMaximum) }
        if url.pathExtension.lowercased() == "json" {
            return try parseDandanplayCommentsJSON(data: data, source: "local")
        }
        return try parseBilibiliXML(data: data, source: "local")
    }

    // MARK: - Bilibili Direct URL Parser

    func resolveBilibiliURL(_ rawURL: String) async throws -> (title: String, comments: [DanmakuComment], isPartial: Bool, coverage: String) {
        // Match BV id
        if let range = rawURL.range(of: #"BV[0-9A-Za-z]+"#, options: .regularExpression) {
            let bvid = String(rawURL[range])
            guard let url = URL(string: "https://api.bilibili.com/x/web-interface/view?bvid=\(bvid)") else {
                throw URLError(.badURL)
            }
            let (data, _) = try await fetch(URLRequest(url: url))
            if let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
               let d = json["data"] as? [String: Any] {
                var title = (d["title"] as? String) ?? bvid
                var cid = d["cid"] as? Int
                var duration = (d["pages"] as? [[String: Any]])?.first?["duration"] as? Double ?? d["duration"] as? Double
                if let page = URLComponents(string: rawURL)?.queryItems?.first(where: { $0.name == "p" }) {
                    guard let number = Int(page.value ?? ""), number > 0,
                          let pages = d["pages"] as? [[String: Any]],
                          let selected = pages.first(where: { $0["page"] as? Int == number }),
                          let pageCID = selected["cid"] as? Int else {
                        throw NSError(domain: "DanmakuService", code: 5,
                                      userInfo: [NSLocalizedDescriptionKey: "B站链接指定的分 P 不存在"])
                    }
                    cid = pageCID
                    duration = selected["duration"] as? Double
                    title += " · P\(number) " + (selected["part"] as? String ?? "")
                }
                if let cid {
                    let result = try await fetchBilibiliComments(cid: "\(cid)", duration: duration)
                    return (title, result.comments, result.isPartial, result.coverageText)
                }
            }
        }

        // Match ep id
        if let range = rawURL.range(of: #"ep(\d+)"#, options: .regularExpression) {
            let epStr = String(rawURL[range]).replacingOccurrences(of: "ep", with: "")
            guard let url = URL(string: "https://api.bilibili.com/pgc/view/web/season?ep_id=\(epStr)") else {
                throw URLError(.badURL)
            }
            let (data, _) = try await fetch(URLRequest(url: url))
            if let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
               let result = json["result"] as? [String: Any],
               let episodes = result["episodes"] as? [[String: Any]] {
                let targetEp = episodes.first(where: { "\($0["id"] ?? "")" == epStr })
                if let ep = targetEp, let cid = ep["cid"] as? Int {
                    let sTitle = (result["title"] as? String) ?? ""
                    let epTitle = (ep["long_title"] as? String) ?? (ep["title"] as? String) ?? ""
                    let batch = try await fetchBilibiliComments(cid: "\(cid)", duration: (ep["duration"] as? Double).map { $0 / 1000 })
                    return ("\(sTitle) \(epTitle)".trimmingCharacters(in: .whitespaces), batch.comments, batch.isPartial, batch.coverageText)
                }
                throw NSError(domain: "DanmakuService", code: 6,
                              userInfo: [NSLocalizedDescriptionKey: "B站链接指定的剧集不存在"])
            }
        }

        throw NSError(domain: "DanmakuService", code: 1, userInfo: [NSLocalizedDescriptionKey: "无法识别该 B站 链接，请粘贴包含 BV 号或 ep 编号的链接"])
    }

    // MARK: - Bilibili Public Search & XML Danmaku

    private func getWBIMixinKey() async -> String? {
        if let cached = wbiLock.withLock({ wbiMixinKey }), Date().timeIntervalSince(cached.fetchedAt) < 3600 {
            return cached.key
        }
        guard let url = URL(string: "https://api.bilibili.com/x/web-interface/nav") else { return nil }
        var req = URLRequest(url: url)
        req.setValue("https://www.bilibili.com/", forHTTPHeaderField: "Referer")
        guard let (data, _) = try? await fetch(req),
              let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let d = json["data"] as? [String: Any],
              let wbi = d["wbi_img"] as? [String: Any],
              let imgURL = wbi["img_url"] as? String,
              let subURL = wbi["sub_url"] as? String else {
            return nil
        }
        let imgKey = URL(string: imgURL)?.deletingPathExtension().lastPathComponent ?? ""
        let subKey = URL(string: subURL)?.deletingPathExtension().lastPathComponent ?? ""
        let raw = Array(imgKey + subKey)
        guard raw.count >= 64 else { return nil }
        let mixed = String(wbiMixinTab.prefix(32).map { raw[$0] })
        wbiLock.withLock {
            wbiMixinKey = (mixed, Date())
        }
        return mixed
    }

    private static let wbiUnreserved: CharacterSet = {
        var cs = CharacterSet()
        cs.insert(charactersIn: "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789-_.~")
        return cs
    }()

    /// RFC 3986 encodeURIComponent-compatible WBI signing (encodes ':', '/', ';', '+', ',' with uppercase hex).
    static func encodeWBIComponent(_ raw: String) -> String {
        raw.addingPercentEncoding(withAllowedCharacters: wbiUnreserved) ?? raw
    }

    static func buildSignedWBIQuery(_ params: [String: String], mixinKey: String?, timestamp: Int) -> String {
        var all = params
        all["wts"] = "\(timestamp)"
        let encoded = all.sorted { $0.key < $1.key }.map { key, value -> String in
            let cleanVal = value.replacingOccurrences(of: #"[!'()*]"#, with: "", options: .regularExpression)
            return "\(encodeWBIComponent(key))=\(encodeWBIComponent(cleanVal))"
        }.joined(separator: "&")
        guard let mixinKey else { return encoded }
        let digest = Insecure.MD5.hash(data: Data((encoded + mixinKey).utf8))
        let sign = digest.map { String(format: "%02x", $0) }.joined()
        return "\(encoded)&w_rid=\(sign)"
    }

    private func signWBIQuery(_ params: [String: String]) async -> String {
        let mixinKey = await getWBIMixinKey()
        return Self.buildSignedWBIQuery(params, mixinKey: mixinKey, timestamp: Int(Date().timeIntervalSince1970))
    }

    private func searchBilibili(keyword: String, episodeNumber: Int?) async -> (candidates: [DanmakuCandidate], warning: String?) {
        var candidates: [DanmakuCandidate] = []
        var warning: String? = nil

        // 1. Search bangumi & movies (media_bangumi + media_ft)
        for searchType in ["media_bangumi", "media_ft"] {
            guard var comps = URLComponents(string: "https://api.bilibili.com/x/web-interface/wbi/search/type") else { continue }
            comps.percentEncodedQuery = await signWBIQuery([
                "search_type": searchType,
                "keyword": keyword,
                "page": "1"
            ])
            guard let url = comps.url else { continue }
            var req = URLRequest(url: url)
            req.setValue("https://www.bilibili.com/", forHTTPHeaderField: "Referer")
            req.setValue("buvid3=LUMINO-\(UUID().uuidString.prefix(8))", forHTTPHeaderField: "Cookie")

            let data: Data
            let resp: URLResponse
            do {
                (data, resp) = try await fetch(req)
            } catch {
                warning = warning ?? "B站搜索网络异常"
                continue
            }
            if let http = resp as? HTTPURLResponse, !(200..<300).contains(http.statusCode) {
                warning = warning ?? "B站返回 HTTP \(http.statusCode)"
                continue
            }
            guard let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
                warning = warning ?? "B站响应解析失败"
                continue
            }
            if let code = json["code"] as? Int, code != 0 {
                let msg = (json["message"] as? String) ?? "错误码 \(code)"
                warning = warning ?? "B站风控/限流（\(msg)）"
                continue
            }
            guard let d = json["data"] as? [String: Any],
                  let rows = d["result"] as? [[String: Any]] else {
                continue
            }

            for row in rows.prefix(4) {
                guard let seasonIdNum = row["season_id"] as? Int else { continue }
                let rawTitle = (row["title"] as? String) ?? ""
                let cleanTitle = stripHTMLTags(rawTitle)

                // Fetch episodes for this season
                if let eps = await fetchBilibiliSeasonEpisodes(seasonId: seasonIdNum) {
                    if let targetEp = episodeNumber {
                        // Prefer exact episode index match
                        if let matched = eps.first(where: { $0.index == targetEp }) {
                            candidates.append(DanmakuCandidate(
                                id: "bili:\(matched.cid)",
                                platform: "bilibili",
                                platformLabel: "B站",
                                title: cleanTitle,
                                subtitle: "第 \(targetEp) 集 · \(matched.title)",
                                episodeTitle: matched.title,
                                episodeNumber: matched.index,
                                targetId: "\(matched.cid)",
                                extraId: "\(seasonIdNum)",
                                isExactEpisodeMatch: true,
                                isSingleEntryMovie: eps.count == 1,
                                commentDuration: matched.duration
                            ))
                            continue
                        }
                    }
                    // Otherwise add first few episodes as manual candidates (marked non-exact when targetEp != nil)
                    for ep in eps.prefix(episodeNumber == nil ? 3 : 2) {
                        candidates.append(DanmakuCandidate(
                            id: "bili:\(ep.cid)",
                            platform: "bilibili",
                            platformLabel: "B站",
                            title: cleanTitle,
                            subtitle: ep.index.map { "第 \($0) 集 · \(ep.title)" } ?? ep.title,
                            episodeTitle: ep.title,
                            episodeNumber: ep.index,
                            targetId: "\(ep.cid)",
                            extraId: "\(seasonIdNum)",
                            isExactEpisodeMatch: episodeNumber == nil && eps.count == 1,
                            isSingleEntryMovie: eps.count == 1,
                            commentDuration: ep.duration
                        ))
                    }
                }
            }
        }

        // 2. Fallback: search regular videos if bangumi returned nothing
        if candidates.isEmpty {
            if var comps = URLComponents(string: "https://api.bilibili.com/x/web-interface/wbi/search/type") {
                comps.percentEncodedQuery = await signWBIQuery([
                    "search_type": "video",
                    "keyword": keyword,
                    "page": "1"
                ])
                if let url = comps.url {
                    var req = URLRequest(url: url)
                    req.setValue("https://www.bilibili.com/", forHTTPHeaderField: "Referer")
                    req.setValue("buvid3=LUMINO-\(UUID().uuidString.prefix(8))", forHTTPHeaderField: "Cookie")
                    if let (data, resp) = try? await fetch(req),
                       (resp as? HTTPURLResponse).map({ (200..<300).contains($0.statusCode) }) ?? true,
                       let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
                       let d = json["data"] as? [String: Any],
                       let rows = d["result"] as? [[String: Any]] {
                        for row in rows.prefix(3) {
                            guard let bvid = row["bvid"] as? String else { continue }
                            let title = stripHTMLTags((row["title"] as? String) ?? bvid)
                            if let video = await fetchBilibiliVideoCid(bvid: bvid) {
                                let cid = video.cid
                                candidates.append(DanmakuCandidate(
                                    id: "bili:\(cid)",
                                    platform: "bilibili",
                                    platformLabel: "B站",
                                    title: title,
                                    subtitle: (row["author"] as? String) ?? bvid,
                                    episodeTitle: nil,
                                    episodeNumber: nil,
                                    targetId: "\(cid)",
                                    extraId: bvid,
                                    isExactEpisodeMatch: false,
                                    isSingleEntryMovie: false,
                                    commentDuration: video.duration
                                ))
                            }
                        }
                    }
                }
            }
        }

        return (candidates, candidates.isEmpty ? warning : nil)
    }

    private func fetchBilibiliSeasonEpisodes(seasonId: Int) async -> [(index: Int?, title: String, cid: Int, duration: Double?)]? {
        guard let url = URL(string: "https://api.bilibili.com/pgc/view/web/season?season_id=\(seasonId)") else { return nil }
        var req = URLRequest(url: url)
        req.setValue("https://www.bilibili.com/", forHTTPHeaderField: "Referer")
        guard let (data, _) = try? await fetch(req),
              let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let result = json["result"] as? [String: Any],
              let episodes = result["episodes"] as? [[String: Any]] else {
            return nil
        }
        var out: [(Int?, String, Int, Double?)] = []
        for ep in episodes {
            guard let cid = ep["cid"] as? Int else { continue }
            let titleStr = (ep["title"] as? String) ?? ""
            let longTitle = (ep["long_title"] as? String) ?? ""
            let epNum = Self.episodeIndex(titleStr)
            let display = longTitle.isEmpty ? "第 \(titleStr) 集" : longTitle
            out.append((epNum, display, cid, (ep["duration"] as? Double).map { $0 / 1000 }))
        }
        return out
    }

    private func fetchBilibiliVideoCid(bvid: String) async -> (cid: Int, duration: Double?)? {
        guard let url = URL(string: "https://api.bilibili.com/x/web-interface/view?bvid=\(bvid)") else { return nil }
        guard let (data, _) = try? await fetch(URLRequest(url: url)),
              let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let d = json["data"] as? [String: Any] else { return nil }
        guard let cid = d["cid"] as? Int else { return nil }
        return (cid, (d["pages"] as? [[String: Any]])?.first?["duration"] as? Double ?? d["duration"] as? Double)
    }

    private func fetchBilibiliComments(
        cid: String, duration: Double?, position: Double = 0,
        onPreview: (@MainActor (CommentResult) -> Void)? = nil
    ) async throws -> CommentResult {
        guard let id = UInt64(cid), id > 0 else { throw URLError(.badURL) }
        // The public view response can advertise 100 segments for a 25 minute
        // episode. Use the actual matched episode/page duration instead.
        if let duration, duration.isFinite, duration > 0, duration <= 86400 {
            let count = Int(ceil(duration / 360))
            let first = Int(min(duration, max(0, position)) / 360) + 1
            let order = (1...count).sorted { abs($0 - first) < abs($1 - first) }
            var seen = Set<String>()
            var rows: [DanmakuComment] = []
            var loaded = 0
            var missing = 0
            var budget = CommentBudget()
            var truncated = false
            var segmentLimited = false
            var previewSent = false
            try await withThrowingTaskGroup(of: CommentResult?.self) { group in
                var cursor = 0
                while cursor < count || !group.isEmpty {
                    try Task.checkCancellation()
                    if ContinuousClock.now >= budget.deadline { truncated = true; group.cancelAll(); break }
                    while cursor < count && cursor - loaded - missing < 3 {
                        let index = order[cursor]
                        cursor += 1
                        group.addTask {
                            guard let url = URL(string: "https://api.bilibili.com/x/v2/dm/web/seg.so?type=1&oid=\(id)&segment_index=\(index)") else { return nil }
                            var request = URLRequest(url: url, timeoutInterval: 7)
                            request.setValue("https://www.bilibili.com/", forHTTPHeaderField: "Referer")
                            guard let (data, response) = try? await self.fetch(request, limit: Self.segmentPayloadLimit),
                                  (response as? HTTPURLResponse)?.statusCode == 200 else { return nil }
                            return try? BiliSegment.decode(data, index: index, maxRows: Self.segmentRowLimit, maxBytes: Self.segmentByteLimit)
                        }
                    }
                    guard let result = try await group.next() else { break }
                    try Task.checkCancellation()
                    if let result {
                        loaded += 1
                        segmentLimited = segmentLimited || result.budgetReached
                        for row in result.comments where seen.insert(row.id).inserted {
                            guard budget.accept(row) else { truncated = true; break }
                            rows.append(row)
                        }
                        if truncated { group.cancelAll(); break }
                    } else {
                        missing += 1
                        if loaded == 0 && missing == 3 { group.cancelAll(); break }
                    }
                    if !previewSent, let onPreview, !rows.isEmpty, loaded + missing < count {
                        previewSent = true
                        await onPreview(CommentResult(comments: rows.sorted { $0.time < $1.time },
                                                     totalSegments: count, loadedSegments: loaded, missingSegments: missing,
                                                     budgetReached: segmentLimited))
                    }
                }
            }
            try Task.checkCancellation()
            if !rows.isEmpty {
                let partial = CommentResult(comments: rows.sorted { $0.time < $1.time }, totalSegments: count,
                                            loadedSegments: loaded, missingSegments: count - loaded, budgetReached: truncated || segmentLimited)
                if truncated || loaded == count { return partial }
                let xml = try? await fetchBilibiliXML(cid: cid)
                try Task.checkCancellation()
                if let xml, xml.comments.count > rows.count { return xml }
                return partial
            }
        }
        try Task.checkCancellation()
        return try await fetchBilibiliXML(cid: cid)
    }

    private func fetchBilibiliXML(cid: String) async throws -> CommentResult {
        guard let url = URL(string: "https://comment.bilibili.com/\(cid).xml") else {
            throw URLError(.badURL)
        }
        var req = URLRequest(url: url)
        req.setValue("https://www.bilibili.com/", forHTTPHeaderField: "Referer")
        let (data, resp) = try await fetch(req)
        if let http = resp as? HTTPURLResponse, !(200..<300).contains(http.statusCode) {
            throw NSError(domain: "DanmakuService", code: http.statusCode, userInfo: [NSLocalizedDescriptionKey: "B站弹幕接口返回 HTTP \(http.statusCode)"])
        }

        // Check if already plain XML or raw deflate compressed
        let xmlData: Data
        if let prefix = String(data: data.prefix(32), encoding: .utf8), prefix.contains("<?xml") || prefix.contains("<i") {
            xmlData = data
        } else if let inflated = inflateRawDeflate(data) {
            xmlData = inflated
        } else {
            xmlData = data
        }

        var result = try parseBilibiliXML(data: xmlData, source: "bilibili")
        result.xmlFallback = true
        return result
    }

    private func inflateRawDeflate(_ data: Data) -> Data? {
        guard !data.isEmpty else { return nil }
        // Try raw deflate first; if wrapped with 2-byte zlib header (0x78 ...), retry skipping 2 bytes
        if let raw = streamInflate(data) {
            return raw
        }
        if data.count > 2 && data[data.startIndex] == 0x78 {
            return streamInflate(data.dropFirst(2))
        }
        return nil
    }

    static let payloadLimit = 32 * 1024 * 1024
    static let segmentPayloadLimit = 8 * 1024 * 1024
    static let segmentRowLimit = 50_000
    static let segmentByteLimit = 8 * 1024 * 1024

    private func fetch(_ req: URLRequest, limit: Int = DanmakuService.payloadLimit) async throws -> (Data, URLResponse) {
        guard let url = req.url else { throw URLError(.badURL) }
        let policy = OriginPolicy(url, allowSelfSigned: false, allowsPublicRedirect: true)
        return try await LimitedTransfer(policy, limit: limit).fetch(req, in: session)
    }

    func streamInflate(_ source: Data, limit: Int = DanmakuService.payloadLimit) -> Data? {
        let streamPtr = UnsafeMutablePointer<compression_stream>.allocate(capacity: 1)
        defer { streamPtr.deallocate() }
        memset(streamPtr, 0, MemoryLayout<compression_stream>.size)

        let initStatus = compression_stream_init(streamPtr, COMPRESSION_STREAM_DECODE, COMPRESSION_ZLIB)
        guard initStatus == COMPRESSION_STATUS_OK else { return nil }
        defer { compression_stream_destroy(streamPtr) }

        let chunkSize = 65536
        let dstBuffer = UnsafeMutablePointer<UInt8>.allocate(capacity: chunkSize)
        defer { dstBuffer.deallocate() }

        var output = Data()
        let ok: Bool = source.withUnsafeBytes { rawBuf in
            guard let base = rawBuf.bindMemory(to: UInt8.self).baseAddress else { return false }
            streamPtr.pointee.src_ptr = base
            streamPtr.pointee.src_size = source.count

            while true {
                streamPtr.pointee.dst_ptr = dstBuffer
                streamPtr.pointee.dst_size = chunkSize
                let status = compression_stream_process(streamPtr, Int32(COMPRESSION_STREAM_FINALIZE.rawValue))
                let produced = chunkSize - streamPtr.pointee.dst_size
                if produced > 0 {
                    guard produced <= limit - output.count else { return false }
                    output.append(dstBuffer, count: produced)
                }
                if status == COMPRESSION_STATUS_END {
                    return true
                }
                if status == COMPRESSION_STATUS_ERROR {
                    return false
                }
                if produced == 0 && streamPtr.pointee.src_size == 0 {
                    return !output.isEmpty
                }
            }
        }
        return ok && !output.isEmpty ? output : nil
    }

    // MARK: - Tencent Video Public Search & Segment Danmaku

    private func searchTencent(keyword: String, episodeNumber: Int?) async -> (candidates: [DanmakuCandidate], warning: String?) {
        guard let url = URL(string: "https://pbaccess.video.qq.com/trpc.videosearch.mobile_search.MultiTerminalSearch/MbSearch?vplatform=2") else {
            return ([], nil)
        }
        let body: [String: Any] = [
            "version": "25042201",
            "clientType": 1,
            "filterValue": "",
            "uuid": UUID().uuidString,
            "retry": 0,
            "query": keyword,
            "pagenum": 0,
            "isPrefetch": true,
            "pagesize": 15,
            "queryFrom": 0,
            "searchDatakey": "",
            "transInfo": "",
            "isneedQc": true,
            "preQid": "",
            "adClientInfo": "",
            "extraInfo": ["isNewMarkLabel": "1", "multi_terminal_pc": "1"]
        ]

        var req = URLRequest(url: url)
        req.httpMethod = "POST"
        req.setValue("application/json", forHTTPHeaderField: "Content-Type")
        req.setValue("https://v.qq.com", forHTTPHeaderField: "Origin")
        req.setValue("https://v.qq.com/", forHTTPHeaderField: "Referer")
        req.httpBody = try? JSONSerialization.data(withJSONObject: body)

        let data: Data
        let resp: URLResponse
        do {
            (data, resp) = try await fetch(req)
        } catch {
            return ([], "腾讯视频搜索网络异常")
        }
        if let http = resp as? HTTPURLResponse, !(200..<300).contains(http.statusCode) {
            return ([], "腾讯视频返回 HTTP \(http.statusCode)")
        }
        guard let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let d = json["data"] as? [String: Any],
              let normalList = d["normalList"] as? [String: Any],
              let itemList = normalList["itemList"] as? [[String: Any]] else {
            return ([], nil)
        }

        var candidates: [DanmakuCandidate] = []
        for item in itemList.prefix(5) {
            guard let doc = item["doc"] as? [String: Any],
                  let cid = doc["id"] as? String, !cid.isEmpty,
                  let videoInfo = item["videoInfo"] as? [String: Any] else { continue }

            let title = stripHTMLTags((videoInfo["title"] as? String) ?? "")
            guard !title.isEmpty else { continue }

            if let eps = await fetchTencentEpisodes(cid: cid) {
                if let targetEp = episodeNumber, let matched = eps.first(where: { $0.index == targetEp }) {
                    candidates.append(DanmakuCandidate(
                        id: "qq:\(matched.vid)",
                        platform: "qq",
                        platformLabel: "腾讯视频",
                        title: title,
                        subtitle: "第 \(targetEp) 集 · \(matched.title)",
                        episodeTitle: matched.title,
                        episodeNumber: matched.index,
                        targetId: matched.vid,
                        extraId: cid,
                        isExactEpisodeMatch: true,
                        isSingleEntryMovie: eps.count == 1
                    ))
                } else if let first = eps.first {
                    candidates.append(DanmakuCandidate(
                        id: "qq:\(first.vid)",
                        platform: "qq",
                        platformLabel: "腾讯视频",
                        title: title,
                        subtitle: first.index.map { "第 \($0) 集 · \(first.title)" } ?? first.title,
                        episodeTitle: first.title,
                        episodeNumber: first.index,
                        targetId: first.vid,
                        extraId: cid,
                        isExactEpisodeMatch: episodeNumber == nil && eps.count == 1,
                        isSingleEntryMovie: eps.count == 1
                    ))
                }
            }
        }
        return (candidates, nil)
    }

    private func fetchTencentEpisodes(cid: String) async -> [(index: Int?, title: String, vid: String)]? {
        guard let url = URL(string: "https://pbaccess.video.qq.com/trpc.universal_backend_service.page_server_rpc.PageServer/GetPageData?video_appid=3000010&vversion_name=8.2.96&vversion_platform=2") else {
            return nil
        }
        let body: [String: Any] = [
            "page_params": [
                "req_from": "web_vsite",
                "page_id": "vsite_episode_list",
                "page_type": "detail_operation",
                "id_type": "1",
                "page_size": "100",
                "cid": cid,
                "vid": "",
                "lid": "",
                "page_num": "",
                "page_context": "",
                "detail_page_type": "1"
            ],
            "has_cache": 1
        ]
        var req = URLRequest(url: url)
        req.httpMethod = "POST"
        req.setValue("application/json", forHTTPHeaderField: "Content-Type")
        req.setValue("https://v.qq.com", forHTTPHeaderField: "Origin")
        req.setValue("https://v.qq.com/", forHTTPHeaderField: "Referer")
        req.httpBody = try? JSONSerialization.data(withJSONObject: body)

        guard let (data, _) = try? await fetch(req),
              let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let d = json["data"] as? [String: Any],
              let modLists = d["module_list_datas"] as? [[String: Any]] else {
            return nil
        }

        var eps: [(Int?, String, String)] = []
        for modList in modLists {
            guard let mods = modList["module_datas"] as? [[String: Any]] else { continue }
            for mod in mods {
                guard let itemDatas = mod["item_data_lists"] as? [String: Any],
                      let items = itemDatas["item_datas"] as? [[String: Any]] else { continue }
                for item in items {
                    guard let params = item["item_params"] as? [String: Any],
                          let vid = params["vid"] as? String, !vid.isEmpty else { continue }
                    // Skip trailers
                    if (params["is_trailer"] as? String) == "1" { continue }
                    let rawTitle = (params["title"] as? String) ?? (params["play_title"] as? String) ?? ""
                    let epNum = Self.episodeIndex(rawTitle)
                    eps.append((epNum, rawTitle, vid))
                }
            }
        }
        return eps.isEmpty ? nil : eps
    }

    private func fetchTencentComments(
        vid: String, position: Double, onPreview: (@MainActor (CommentResult) -> Void)?
    ) async throws -> CommentResult {
        guard let vid = Self.remoteSegment(vid),
              let baseURL = URL(string: "https://dm.video.qq.com/barrage/base/\(vid)") else {
            throw URLError(.badURL)
        }
        var req = URLRequest(url: baseURL)
        req.setValue("https://v.qq.com/", forHTTPHeaderField: "Referer")
        let (baseData, baseResp) = try await fetch(req)
        if let http = baseResp as? HTTPURLResponse, !(200..<300).contains(http.statusCode) {
            throw NSError(domain: "DanmakuService", code: http.statusCode, userInfo: [NSLocalizedDescriptionKey: "腾讯弹幕索引返回 HTTP \(http.statusCode)"])
        }
        guard let json = try? JSONSerialization.jsonObject(with: baseData) as? [String: Any],
              let segIndex = json["segment_index"] as? [String: Any] else {
            throw NSError(domain: "DanmakuService", code: 2, userInfo: [NSLocalizedDescriptionKey: "腾讯弹幕索引格式无效或暂无分段"])
        }

        guard segIndex.count <= 4096 else { throw URLError(.dataLengthExceedsMaximum) }
        // Count malformed entries as failed. Sort once around the current video position (milliseconds).
        let positionMS = max(0, position) * 1000
        var segments: [(name: String, start: Double)] = []
        for (key, value) in segIndex {
            guard let segment = value as? [String: Any],
                  let raw = segment["segment_name"] as? String, let name = Self.remoteSegment(raw) else { continue }
            let start = Double("\(segment["segment_start"] ?? key)") ?? 0
            segments.append((name, start.isFinite ? start : 0))
        }
        segments.sort { a, b in
            let aDistance = abs(a.start - positionMS)
            let bDistance = abs(b.start - positionMS)
            return aDistance == bDistance ? a.name < b.name : aDistance < bDistance
        }
        let total = segIndex.count
        let concurrency = 8
        var failed = total - segments.count
        var loaded = 0
        var seen = Set<String>()
        var comments: [DanmakuComment] = []

        var budget = CommentBudget()
        var truncated = false
        var segmentLimited = false
        func snapshot() -> CommentResult {
            CommentResult(comments: comments.sorted { $0.time < $1.time }, totalSegments: total,
                          loadedSegments: loaded, missingSegments: failed, budgetReached: truncated || segmentLimited)
        }

        // A sliding window lets one slow segment finish independently. Publish a small
        // first result and sparse, exponentially spaced updates on long downloads.
        try await withThrowingTaskGroup(of: CommentResult?.self) { group in
            var next = 0
            var previewAt = concurrency
            var finished = 0
            while next < segments.count || !group.isEmpty {
                try Task.checkCancellation()
                if ContinuousClock.now >= budget.deadline { truncated = true; group.cancelAll(); break }
                while next < segments.count && next - finished < concurrency {
                    let name = segments[next].name
                    next += 1
                    group.addTask { try await self.tencentSegment(vid: vid, name: name) }
                }
                guard let batch = try await group.next() else { break }
                finished += 1
                if let batch {
                    loaded += 1
                    segmentLimited = segmentLimited || batch.budgetReached
                    for item in batch.comments where seen.insert(item.id).inserted {
                        guard budget.accept(item) else { truncated = true; break }
                        comments.append(item)
                    }
                    if truncated { group.cancelAll(); break }
                } else {
                    failed += 1
                }
                if let onPreview, finished >= previewAt, finished < segments.count, !comments.isEmpty {
                    try Task.checkCancellation()
                    await onPreview(snapshot())
                    previewAt = max(64, finished * 2)
                }
            }
        }
        try Task.checkCancellation()
        if total > 0 && loaded == 0 { throw URLError(.badServerResponse) }
        return snapshot()
    }

    private struct TencentSegmentPayload: Decodable {
        static let segmentNameKey = CodingUserInfoKey(rawValue: "tencentSegmentName")
        private enum RootKey: String, CodingKey { case barrage_list }
        private enum RowKey: String, CodingKey { case content, time_offset, id, content_style }
        private struct Style: Decodable { let color: String? }
        let result: CommentResult

        init(from decoder: Decoder) throws {
            let name = Self.segmentNameKey.flatMap { decoder.userInfo[$0] as? String } ?? ""
            let root = try decoder.container(keyedBy: RootKey.self)
            var list = try root.nestedUnkeyedContainer(forKey: .barrage_list)
            var out: [DanmakuComment] = []
            var remainingRows = DanmakuService.segmentRowLimit
            var remainingBytes = DanmakuService.segmentByteLimit
            var limited = false
            while !list.isAtEnd {
                try Task.checkCancellation()
                let index = list.currentIndex
                let entry = try list.superDecoder()
                guard let row = try? entry.container(keyedBy: RowKey.self) else { continue }
                guard let text = try? row.decode(String.self, forKey: .content), !text.isEmpty else { continue }
                let time: Double
                if let d = try? row.decode(Double.self, forKey: .time_offset) {
                    time = d
                } else if let s = try? row.decode(String.self, forKey: .time_offset), let d = Double(s) {
                    time = d
                } else {
                    continue
                }
                guard time.isFinite else { continue }
                let rawId = (try? row.decode(String.self, forKey: .id))
                    ?? (try? row.decode(Int64.self, forKey: .id)).map(String.init)
                    ?? ""
                let id = rawId.isEmpty || rawId == "<null>" ? "anonymous:\(name):\(index)" : rawId
                var colorHex: UInt32 = 0xFFFFFF
                if let styleStr = try? row.decode(String.self, forKey: .content_style),
                   let styleData = styleStr.data(using: .utf8),
                   let styleObj = try? JSONDecoder().decode(Style.self, from: styleData),
                   let hexStr = styleObj.color {
                    colorHex = UInt32(hexStr.trimmingCharacters(in: CharacterSet(charactersIn: "#")), radix: 16) ?? colorHex
                }
                let comment = DanmakuComment(id: "qq:\(id)", time: time / 1000.0, mode: .scroll, colorHex: colorHex,
                                             text: text, source: "qq")
                let cost = comment.text.utf8.count + comment.id.utf8.count + comment.source.utf8.count
                guard remainingRows > 0, cost <= remainingBytes else { limited = true; break }
                remainingRows -= 1
                remainingBytes -= cost
                out.append(comment)
            }
            result = CommentResult(comments: out, budgetReached: limited)
        }
    }

    private func tencentSegment(vid: String, name: String) async throws -> CommentResult? {
        try Task.checkCancellation()
        guard let url = URL(string: "https://dm.video.qq.com/barrage/segment/\(vid)/\(name)") else { return nil }
        var req = URLRequest(url: url)
        req.setValue("https://v.qq.com/", forHTTPHeaderField: "Referer")
        guard let (data, response) = try? await fetch(req, limit: Self.segmentPayloadLimit),
              let http = response as? HTTPURLResponse, (200..<300).contains(http.statusCode) else { return nil }
        try Task.checkCancellation()
        let decoder = JSONDecoder()
        if let key = TencentSegmentPayload.segmentNameKey { decoder.userInfo[key] = name }
        return try? decoder.decode(TencentSegmentPayload.self, from: data).result
    }

    // MARK: - Dandanplay Compatible API

    // Server-provided identifiers must occupy exactly one URL path component.
    // Reject pre-escaped input so another decode cannot introduce a separator.
    private static func remoteSegment(_ value: String) -> String? {
        guard !value.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
              value != ".", !value.contains(".."),
              value.rangeOfCharacter(from: CharacterSet(charactersIn: "/\\?#%").union(.controlCharacters)) == nil else { return nil }
        let encoded = EmbyClient.pathSegment(value)
        return encoded.isEmpty ? nil : encoded
    }

    private func dandanRequest(url: URL, settings: DanmakuSettings) -> URLRequest {
        var req = URLRequest(url: url)
        req.setValue("application/json", forHTTPHeaderField: "Accept")
        let appId = settings.appId.trimmingCharacters(in: .whitespacesAndNewlines)
        let secret = settings.appSecret.trimmingCharacters(in: .whitespacesAndNewlines)
        if !appId.isEmpty && !secret.isEmpty {
            let ts = "\(Int(Date().timeIntervalSince1970))"
            let raw = appId + ts + url.path(percentEncoded: true) + secret
            let hash = SHA256.hash(data: Data(raw.utf8))
            let sig = Data(hash).base64EncodedString()
            req.setValue(appId, forHTTPHeaderField: "X-AppId")
            req.setValue(ts, forHTTPHeaderField: "X-Timestamp")
            req.setValue(sig, forHTTPHeaderField: "X-Signature")
        }
        return req
    }

    private func searchDandanplay(keyword: String, episodeNumber: Int?, settings: DanmakuSettings) async -> (candidates: [DanmakuCandidate], warning: String?) {
        guard let base = settings.validatedEndpointURL?.absoluteString else { return ([], "弹弹play 接口地址无效") }
        if settings.needsOfficialCredentials {
            return ([], "请在弹幕设置中填写弹弹play 官方 AppId 和 AppSecret")
        }
        let path = "/api/v2/search/episodes"
        guard var comps = URLComponents(string: base + path) else { return ([], "弹弹play 接口地址无效") }
        var q = [URLQueryItem(name: "anime", value: keyword)]
        if let episodeNumber {
            q.append(URLQueryItem(name: "episode", value: "\(episodeNumber)"))
        }
        comps.queryItems = q
        guard let url = comps.url else { return ([], "弹弹play 查询地址无效") }

        let req = dandanRequest(url: url, settings: settings)
        let data: Data
        let resp: URLResponse
        do {
            (data, resp) = try await fetch(req)
        } catch {
            return ([], "弹弹play 网络请求失败：\(error.localizedDescription)")
        }
        if let http = resp as? HTTPURLResponse, !(200..<300).contains(http.statusCode) {
            return ([], "弹弹play 返回 HTTP \(http.statusCode)")
        }
        guard let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            return ([], "弹弹play 响应不是有效 JSON")
        }
        if let success = json["success"] as? Bool, !success {
            let msg = (json["errorMessage"] as? String) ?? "认证或接口错误"
            return ([], "弹弹play：\(msg)")
        }
        guard let animes = json["animes"] as? [[String: Any]] else {
            return ([], nil)
        }

        var out: [DanmakuCandidate] = []
        for anime in animes.prefix(6) {
            let animeTitle = (anime["animeTitle"] as? String) ?? ""
            let episodes = (anime["episodes"] as? [[String: Any]]) ?? []
            for ep in episodes.prefix(4) {
                let epId = "\(ep["episodeId"] ?? "")"
                guard Self.remoteSegment(epId) != nil else { continue }
                let epTitle = (ep["episodeTitle"] as? String) ?? ""
                let parsedEp = Self.episodeIndex(epTitle)
                out.append(DanmakuCandidate(
                    id: "ddp:\(epId)",
                    platform: "dandanplay",
                    platformLabel: "弹弹play",
                    title: animeTitle,
                    subtitle: epTitle,
                    episodeTitle: epTitle,
                    episodeNumber: parsedEp,
                    targetId: epId,
                    extraId: nil,
                    isExactEpisodeMatch: episodeNumber != nil && parsedEp == episodeNumber,
                    isSingleEntryMovie: episodes.count == 1
                ))
            }
        }
        return (out, nil)
    }

    private func fetchDandanplayComments(episodeId: String, settings: DanmakuSettings) async throws -> CommentResult {
        guard let base = settings.validatedEndpointURL?.absoluteString, let id = Self.remoteSegment(episodeId),
              let url = URL(string: base + "/api/v2/comment/\(id)?withRelated=true&chConvert=1") else {
            throw URLError(.badURL)
        }
        let req = dandanRequest(url: url, settings: settings)
        let (data, resp) = try await fetch(req)
        if let http = resp as? HTTPURLResponse, !(200..<300).contains(http.statusCode) {
            throw NSError(domain: "DanmakuService", code: http.statusCode, userInfo: [NSLocalizedDescriptionKey: "弹弹play 返回 HTTP \(http.statusCode)"])
        }
        return try parseDandanplayCommentsJSON(data: data, source: "dandanplay")
    }

    // MARK: - Parsers

    func parseBilibiliXML(data: Data, source: String) throws -> CommentResult {
        let parser = BilibiliXMLParser(source: source)
        let xml = XMLParser(data: data)
        xml.delegate = parser
        let ok = xml.parse() && xml.parserError == nil && parser.closedRoot
        try Task.checkCancellation()
        if !ok && !parser.budgetReached && parser.comments.isEmpty {
            let reason = xml.parserError?.localizedDescription ?? "XML 格式无效"
            throw NSError(domain: "DanmakuService", code: 3, userInfo: [NSLocalizedDescriptionKey: "弹幕 XML 解析失败：\(reason)"])
        }
        return CommentResult(comments: parser.comments.sorted { $0.time < $1.time },
                             budgetReached: parser.budgetReached || parser.clippedAny, incompleteXML: !ok && !parser.budgetReached)
    }

    // Decode rows on demand instead of materializing the whole comments array
    // as Foundation dictionaries before applying the display budget.
    private struct DandanPayload: Decodable {
        static let sourceKey = CodingUserInfoKey(rawValue: "commentSource")
        private enum Key: String, CodingKey { case comments, p, m, cid }
        let result: CommentResult

        init(from decoder: Decoder) throws {
            let source = Self.sourceKey.flatMap { decoder.userInfo[$0] as? String } ?? "local"
            let root = try decoder.container(keyedBy: Key.self)
            var rows = try root.nestedUnkeyedContainer(forKey: .comments)
            var budget = CommentBudget()
            var out: [DanmakuComment] = []
            var truncated = false
            while !rows.isAtEnd {
                try Task.checkCancellation()
                let index = rows.currentIndex
                let entry = try rows.superDecoder()
                guard let row = try? entry.container(keyedBy: Key.self) else { continue }
                guard let p = try? row.decode(String.self, forKey: .p),
                      let text = try? row.decode(String.self, forKey: .m), !text.isEmpty else { continue }
                let parts = p.split(separator: ",")
                guard parts.count >= 3, let time = Double(parts[0]), time.isFinite else { continue }
                let rawMode = Int(parts[1]) ?? 1
                let mode: DanmakuMode = rawMode == 4 ? .bottom : (rawMode == 5 ? .top : .scroll)
                let cid = (try? row.decode(String.self, forKey: .cid))
                    ?? (try? row.decode(Int.self, forKey: .cid)).map(String.init) ?? String(index)
                let comment = DanmakuComment(id: "\(source):\(cid):\(index)", time: time, mode: mode,
                                             colorHex: UInt32(parts[2]) ?? 0xFFFFFF, text: text, source: source)
                guard budget.accept(comment) else { truncated = true; break }
                out.append(comment)
            }
            out.sort { $0.time < $1.time }
            result = CommentResult(comments: out, budgetReached: truncated)
        }
    }

    private func parseDandanplayCommentsJSON(data: Data, source: String) throws -> CommentResult {
        let decoder = JSONDecoder()
        if let key = DandanPayload.sourceKey { decoder.userInfo[key] = source }
        do {
            return try decoder.decode(DandanPayload.self, from: data).result
        } catch is DecodingError {
            throw NSError(domain: "DanmakuService", code: 4, userInfo: [NSLocalizedDescriptionKey: "弹幕 JSON 格式无效或缺少 comments 字段"])
        }
    }

    private func stripHTMLTags(_ s: String) -> String {
        s.replacingOccurrences(of: #"<[^>]+>"#, with: "", options: .regularExpression)
            .replacingOccurrences(of: "&amp;", with: "&")
            .replacingOccurrences(of: "&quot;", with: "\"")
            .replacingOccurrences(of: "&lt;", with: "<")
            .replacingOccurrences(of: "&gt;", with: ">")
            .trimmingCharacters(in: .whitespacesAndNewlines)
    }
}

private final class BilibiliXMLParser: NSObject, XMLParserDelegate {
    let source: String
    var comments: [DanmakuComment] = []

    private var depth = 0
    private(set) var closedRoot = false
    private var budget = DanmakuService.CommentBudget()
    private(set) var budgetReached = false
    private var currentP: String?
    private var currentText: String = ""
    private var clipped = false
    private(set) var clippedAny = false
    private var counter: Int = 0

    init(source: String) {
        self.source = source
    }

    func parser(
        _ parser: XMLParser,
        didStartElement elementName: String,
        namespaceURI: String?,
        qualifiedName qName: String?,
        attributes attributeDict: [String: String] = [:]
    ) {
        if Task.isCancelled { parser.abortParsing(); return }
        depth += 1
        if elementName == "d" {
            currentP = attributeDict["p"]
            clipped = false
            currentText = ""
        }
    }

    func parser(_ parser: XMLParser, foundCharacters string: String) {
        if Task.isCancelled { parser.abortParsing(); return }
        guard currentP != nil, !clipped else { return }
        let available = 8192 - currentText.utf8.count
        guard string.utf8.count > available else {
            currentText += string
            return
        }
        // Foundation can deliver the whole element in one callback. Do not
        // split a UTF-8 scalar or append later callbacks after losing a prefix.
        var prefix = string.utf8.prefix(available)
        while !prefix.isEmpty {
            if let valid = String(bytes: prefix, encoding: .utf8) {
                currentText += valid
                break
            }
            prefix = prefix.dropLast()
        }
        clipped = true
        clippedAny = true
    }

    func parser(_ parser: XMLParser, didEndElement elementName: String, namespaceURI: String?, qualifiedName qName: String?) {
        depth -= 1
        if depth == 0 { closedRoot = true }
        guard elementName == "d", let p = currentP else { return }
        defer {
            currentP = nil
            currentText = ""
        }
        let text = currentText.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else { return }
        let parts = p.split(separator: ",")
        guard parts.count >= 4, let time = Double(parts[0]), time.isFinite else { return }
        let rawMode = Int(parts[1]) ?? 1
        let mode: DanmakuMode
        switch rawMode {
        case 4: mode = .bottom
        case 5: mode = .top
        default: mode = .scroll
        }
        let color = UInt32(parts[3]) ?? 0xFFFFFF
        counter += 1
        let comment = DanmakuComment(
            id: "\(source):\(counter)",
            time: time,
            mode: mode,
            colorHex: color,
            text: text,
            source: source
        )
        guard budget.accept(comment) else {
            budgetReached = true
            parser.abortParsing()
            return
        }
        comments.append(comment)
    }
}

// Minimal protobuf reader for DmSegMobileReply.elems and DanmakuElem.
// All lengths are checked against the enclosing message before slicing.
enum BiliSegment {
    private struct Reader {
        var bytes: Data

        mutating func number() throws -> UInt64 {
            var value: UInt64 = 0
            for shift in stride(from: 0, through: 63, by: 7) {
                guard let byte = bytes.popFirst(), shift < 63 || byte <= 1 else { throw URLError(.cannotParseResponse) }
                value |= UInt64(byte & 127) << shift
                if byte < 128 { return value }
            }
            throw URLError(.cannotParseResponse)
        }

        mutating func field() throws -> (key: UInt64, value: UInt64, payload: Data) {
            let tag = try number()
            guard tag >= 8, tag <= UInt32.max else { throw URLError(.cannotParseResponse) }
            let length: UInt64
            switch tag & 7 {
            case 0: return (tag >> 3, try number(), Data())
            case 1: length = 8
            case 2: length = try number()
            case 5: length = 4
            default: throw URLError(.cannotParseResponse)
            }
            guard length <= bytes.count else { throw URLError(.cannotParseResponse) }
            let part = bytes.prefix(Int(length))
            bytes = bytes.dropFirst(Int(length))
            return (tag >> 3, 0, part)
        }
    }

    static func decode(
        _ data: Data,
        index: Int,
        maxRows: Int = DanmakuService.segmentRowLimit,
        maxBytes: Int = DanmakuService.segmentByteLimit
    ) throws -> DanmakuService.CommentResult {
        var limited = false
        var reply = Reader(bytes: data)
        var rows: [DanmakuComment] = []
        var remainingRows = maxRows
        var remainingBytes = maxBytes
        while !reply.bytes.isEmpty {
            try Task.checkCancellation()
            let field = try reply.field()
            guard field.key == 1 else { continue }
            var element = Reader(bytes: field.payload)
            var id: UInt64 = 0, ms: UInt64 = 0, mode: UInt64 = 1
            var text = "", idString = ""
            var color: UInt32 = 0xffffff
            while !element.bytes.isEmpty {
                let entry = try element.field()
                switch entry.key {
                case 1: id = entry.value
                case 2: ms = entry.value
                case 3: mode = entry.value
                case 5: color = UInt32(truncatingIfNeeded: entry.value)
                case 7: text = String(decoding: entry.payload, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)
                case 12: idString = String(decoding: entry.payload, as: UTF8.self)
                default: break
                }
            }
            guard !text.isEmpty, ms <= Int32.max else { continue }
            if idString.isEmpty { idString = id == 0 ? "\(index)-\(rows.count)" : "\(id)" }
            let comment = DanmakuComment(id: "bilibili:\(idString)", time: Double(ms) / 1000,
                                         mode: mode == 4 ? .bottom : mode == 5 ? .top : .scroll,
                                         colorHex: color, text: text, source: "bilibili")
            let cost = comment.text.utf8.count + comment.id.utf8.count + comment.source.utf8.count
            guard remainingRows > 0, cost <= remainingBytes else { limited = true; break }
            remainingRows -= 1
            remainingBytes -= cost
            rows.append(comment)
        }
        return DanmakuService.CommentResult(comments: rows, budgetReached: limited)
    }
}
