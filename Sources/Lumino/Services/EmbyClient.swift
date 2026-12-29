import Foundation

struct MediaPage {
    let items: [EmbyMediaItem]
    let totalCount: Int
    let hasMore: Bool
    let nextOffset: Int
    let isLowerBound: Bool

    init(items: [EmbyMediaItem], rawCount: Int, rawTotal: Int?, start: Int, limit: Int) {
        self.items = items
        let end = start + rawCount
        nextOffset = end
        if let total = rawTotal, total >= end, total > 0 {
            totalCount = total
            hasMore = rawCount > 0 && end < total
            isLowerBound = false
        } else {
            totalCount = end
            hasMore = rawCount > 0 && rawCount >= limit
            isLowerBound = hasMore
        }
    }
}

enum EmbyImageKind {
    case primary
    case backdrop
    case thumb
}

struct ExternalSubtitleTrack: Equatable {
    let title: String
    let language: String?
    let url: URL
    let headers: [String: String]
    let allowSelfSigned: Bool
    let fileExtension: String?
    let isEmby: Bool

    init(
        title: String,
        language: String?,
        url: URL,
        headers: [String: String],
        allowSelfSigned: Bool,
        isEmby: Bool = false,
        fileExtension: String? = nil
    ) {
        self.title = title
        self.language = language
        self.url = url
        self.headers = headers
        self.allowSelfSigned = allowSelfSigned
        self.fileExtension = fileExtension
        self.isEmby = isEmby
    }
}

struct EmbyPlaybackSession: Equatable {
    enum Method: String { case directPlay = "DirectPlay", directStream = "DirectStream", transcode = "Transcode" }
    let id: String?
    let method: Method

    static func ticks(_ seconds: Double) -> Int64 {
        guard seconds.isFinite, seconds > 0 else { return 0 }
        let scaled = seconds * 10_000_000
        return scaled < Double(Int64.max) ? Int64(scaled) : Int64.max
    }

    func report(itemId: String, sourceId: String?, position: Double, paused: Bool?) -> [String: Any] {
        var body: [String: Any] = ["ItemId": itemId, "PositionTicks": Self.ticks(position)]
        if let id { body["PlaySessionId"] = id }
        if let sourceId { body["MediaSourceId"] = sourceId }
        if let paused {
            body["CanSeek"] = true
            body["IsPaused"] = paused
            body["PlayMethod"] = method.rawValue
        }
        return body
    }
}

struct EmbyPlaybackResolution {
    let streamURL: URL
    let headers: [String: String]
    let allowInsecureTLS: Bool
    let mediaSourceId: String?
    let selectedSource: EmbyMediaSource
    let isTranscoding: Bool
    let externalSubtitles: [ExternalSubtitleTrack]
    var playbackSession = EmbyPlaybackSession(id: nil, method: .directStream)
}

enum EmbyClientError: LocalizedError {
    case invalidURL
    case unauthorized(String)
    case httpError(Int, String)
    case decodingError(String)
    case mediaSourceUnavailable
    case noPlayableStream

    var errorDescription: String? {
        switch self {
        case .invalidURL: return "服务器地址格式无效"
        case .unauthorized(let msg): return msg.isEmpty ? "登录凭证已过期或服务器认证失败，请在「媒体源」中重新登录" : "认证失败：\(msg)"
        case .httpError(let code, let msg): return "服务器返回错误 (\(code))：\(msg)"
        case .decodingError(let msg): return "响应解析失败：\(msg)"
        case .mediaSourceUnavailable: return "所选视频版本已不存在或不可用，请返回详情页重新选择版本"
        case .noPlayableStream: return "未能解析出可播放的视频流"
        }
    }
}

final class EmbyClient {
    static let shared = EmbyClient()

    private let deviceId: String
    private let standardSession: URLSession
    private let directSession: URLSession

    init(session: URLSession, deviceId: String) {
        self.deviceId = deviceId
        self.standardSession = session
        self.directSession = session
    }

    private init() {
        let key = "Lumino.EmbyDeviceId"
        if let saved = UserDefaults.standard.string(forKey: key), !saved.isEmpty {
            deviceId = saved
        } else {
            let generated = "lumino-mac-\(UUID().uuidString.prefix(12).lowercased())"
            UserDefaults.standard.set(generated, forKey: key)
            deviceId = generated
        }

        let cfg = URLSessionConfiguration.ephemeral
        cfg.httpCookieStorage = nil
        cfg.urlCredentialStorage = nil
        cfg.urlCache = nil
        cfg.timeoutIntervalForRequest = 20
        cfg.timeoutIntervalForResource = 45
        standardSession = URLSession(configuration: cfg)
        directSession = EmbyTransport.directSession(standardSession)
    }

    static func isSameOrigin(_ a: URL, _ b: URL) -> Bool {
        guard let schemeA = a.scheme?.lowercased(),
              let schemeB = b.scheme?.lowercased(),
              schemeA == schemeB,
              let hostA = a.host?.lowercased(),
              let hostB = b.host?.lowercased(),
              hostA == hostB else {
            return false
        }
        let portA = a.port ?? (schemeA == "https" ? 443 : 80)
        let portB = b.port ?? (schemeB == "https" ? 443 : 80)
        return portA == portB
    }

    /// True only for a standard protocol upgrade (`http://host[:80]` -> `https://host[:443]`) on the exact same host.
    static func isSameHostHTTPSUpgrade(from source: URL, to target: URL) -> Bool {
        guard source.scheme?.lowercased() == "http",
              target.scheme?.lowercased() == "https",
              let hostA = source.host?.lowercased(),
              let hostB = target.host?.lowercased(),
              hostA == hostB else {
            return false
        }
        let portA = source.port ?? 80
        let portB = target.port ?? 443
        return portA == 80 && portB == 443
    }

    static func ensureQueryAPIKey(url: URL, token: String) -> URL {
        guard !token.isEmpty, var comps = URLComponents(url: url, resolvingAgainstBaseURL: false) else {
            return url
        }
        // Strip redundant default port if present on an absolute same-origin URL
        if let scheme = comps.scheme?.lowercased(),
           (scheme == "https" && comps.port == 443) || (scheme == "http" && comps.port == 80) {
            comps.port = nil
        }
        let existing = comps.queryItems ?? []
        let hasToken = existing.contains {
            let k = $0.name.lowercased()
            return (k == "api_key" || k == "x-emby-token") && !($0.value ?? "").isEmpty
        }
        if !hasToken {
            var updated = existing
            updated.append(URLQueryItem(name: "api_key", value: token))
            comps.queryItems = updated
        }
        return comps.url ?? url
    }

    static func stripSensitiveQueryParams(from rawURL: String?) -> String? {
        guard let rawURL, !rawURL.isEmpty, var comps = URLComponents(string: rawURL) else { return nil }
        let sensitiveKeys: Set<String> = ["api_key", "x-emby-token", "token", "access_token"]
        if let items = comps.queryItems {
            let filtered = items.filter { !sensitiveKeys.contains($0.name.lowercased()) }
            comps.queryItems = filtered.isEmpty ? nil : filtered
        }
        return comps.string
    }

    func imageAuthHeaders(for server: EmbyServer) -> [String: String] {
        let auth = authHeader(token: server.accessToken)
        return [
            "Authorization": auth,
            "X-Emby-Authorization": auth,
            "X-Emby-Token": server.accessToken
        ]
    }

    private func authHeader(token: String? = nil) -> String {
        var header = "MediaBrowser Client=\"Lumino\", Device=\"Mac\", DeviceId=\"\(deviceId)\", Version=\"\(LuminoVersion.current)\""
        if let token, !token.isEmpty {
            header += ", Token=\"\(token)\""
        }
        return header
    }

    static func pathSegment(_ value: String) -> String {
        var safe = CharacterSet.alphanumerics
        safe.insert(charactersIn: "-_~.")
        if value == "." || value == ".." { safe.remove(charactersIn: ".") }
        return value.addingPercentEncoding(withAllowedCharacters: safe) ?? ""
    }

    private func buildURL(base: String, path: String, query: [URLQueryItem] = []) throws -> URL {
        let normalizedBase = EmbyServer.normalizeURL(base)
        let cleanPath = path.hasPrefix("/") ? path : "/\(path)"
        var combined = normalizedBase + cleanPath
        if let baseURLObj = URL(string: normalizedBase),
           !baseURLObj.path.isEmpty,
           baseURLObj.path != "/",
           cleanPath.lowercased().hasPrefix(baseURLObj.path.lowercased() + "/") {
            // Avoid duplicating base path like /emby/emby/videos/...
            var originComps = URLComponents(url: baseURLObj, resolvingAgainstBaseURL: false)
            originComps?.path = ""
            originComps?.query = nil
            if let origin = originComps?.string {
                combined = origin + cleanPath
            }
        }
        guard var comps = URLComponents(string: combined) else {
            throw EmbyClientError.invalidURL
        }
        if !query.isEmpty {
            var existing = comps.queryItems ?? []
            existing.append(contentsOf: query)
            comps.queryItems = existing
        }
        guard let url = comps.url else { throw EmbyClientError.invalidURL }
        return url
    }

    private func requestJSON(
        base: String,
        path: String,
        method: String = "GET",
        query: [URLQueryItem] = [],
        body: [String: Any]? = nil,
        token: String? = nil,
        allowInsecureTLS: Bool = false,
        timeout: TimeInterval? = nil
    ) async throws -> Any {
        let url = try buildURL(base: base, path: path, query: query)
        var req = URLRequest(url: url)
        if let timeout { req.timeoutInterval = timeout }
        req.httpMethod = method
        let authValue = authHeader(token: token)
        req.setValue("application/json", forHTTPHeaderField: "Accept")
        // Send standard Authorization header (Jellyfin 12+ compatible) alongside legacy Emby headers
        req.setValue(authValue, forHTTPHeaderField: "Authorization")
        req.setValue(authValue, forHTTPHeaderField: "X-Emby-Authorization")
        req.setValue("Lumino/1.0 (macOS)", forHTTPHeaderField: "User-Agent")
        if let token, !token.isEmpty {
            req.setValue(token, forHTTPHeaderField: "X-Emby-Token")
        }
        if let body {
            req.setValue("application/json", forHTTPHeaderField: "Content-Type")
            req.httpBody = try JSONSerialization.data(withJSONObject: body)
        }

        let route = EmbyTransport.shared.session(for: url, system: standardSession, direct: directSession)
        let (data, resp) = try await LimitedTransfer(
            OriginPolicy(url, allowSelfSigned: allowInsecureTLS),
            limit: 32 * 1024 * 1024
        ).fetch(req, in: route)
        guard let http = resp as? HTTPURLResponse else {
            throw EmbyClientError.httpError(0, "无效的 HTTP 响应")
        }
        if http.statusCode == 401 || http.statusCode == 403 {
            let text = String(data: data.prefix(180), encoding: .utf8)?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            throw EmbyClientError.unauthorized(text)
        }
        guard (200..<300).contains(http.statusCode) else {
            let text = String(data: data.prefix(240), encoding: .utf8) ?? HTTPURLResponse.localizedString(forStatusCode: http.statusCode)
            throw EmbyClientError.httpError(http.statusCode, text)
        }
        if data.isEmpty {
            return [:]
        }
        return try JSONSerialization.jsonObject(with: data)
    }

    // MARK: - Auth & Ping

    func authenticate(
        name: String,
        baseURL: String,
        backupURLs: [String] = [],
        username: String,
        password: String,
        allowInsecureTLS: Bool = false
    ) async throws -> EmbyServer {
        let normalized = EmbyServer.normalizeURL(baseURL)
        let json = try await requestJSON(
            base: normalized,
            path: "/Users/AuthenticateByName",
            method: "POST",
            body: ["Username": username, "Pw": password],
            token: nil,
            allowInsecureTLS: allowInsecureTLS
        )
        guard let dict = json as? [String: Any],
              let token = dict["AccessToken"] as? String,
              let user = dict["User"] as? [String: Any],
              let userId = user["Id"] as? String else {
            throw EmbyClientError.decodingError("登录响应中缺少 AccessToken 或 User.Id")
        }

        let serverId = (dict["ServerId"] as? String) ?? ""
        var displayName = name.trimmingCharacters(in: .whitespacesAndNewlines)
        if displayName.isEmpty {
            if let pub = try? await requestJSON(base: normalized, path: "/System/Info/Public", allowInsecureTLS: allowInsecureTLS) as? [String: Any],
               let srvName = pub["ServerName"] as? String, !srvName.isEmpty {
                displayName = srvName
            } else {
                displayName = URL(string: normalized)?.host ?? "Emby 服务器"
            }
        }

        return EmbyServer(
            name: displayName,
            baseURL: normalized,
            backupURLs: backupURLs.map { EmbyServer.normalizeURL($0) }.filter { !$0.isEmpty && $0 != normalized },
            activeURLIndex: 0,
            username: username,
            accessToken: token,
            userId: userId,
            serverId: serverId,
            allowInsecureTLS: allowInsecureTLS
        )
    }

    func testLatency(baseURL: String, allowInsecureTLS: Bool) async -> Int? {
        let start = Date()
        do {
            _ = try await requestJSON(base: baseURL, path: "/System/Info/Public", allowInsecureTLS: allowInsecureTLS)
            return Int(Date().timeIntervalSince(start) * 1000)
        } catch {
            return nil
        }
    }

    // MARK: - Libraries & Browse

    func fetchLibraries(server: EmbyServer) async throws -> [EmbyLibraryViewItem] {
        let json = try await requestJSON(
            base: server.activeURL,
            path: "/Users/\(Self.pathSegment(server.userId))/Views",
            token: server.accessToken,
            allowInsecureTLS: server.allowInsecureTLS
        )
        guard let dict = json as? [String: Any],
              let items = dict["Items"] as? [[String: Any]] else {
            return []
        }
        return items.compactMap { row in
            guard let id = row["Id"] as? String,
                  let name = row["Name"] as? String else { return nil }
            let colType = row["CollectionType"] as? String
            // Filter out non-video libraries like music/books/playlists if needed, keep movies/tvshows/mixed/homevideos
            if let colType, ["music", "books", "audiobooks", "playlists"].contains(colType.lowercased()) {
                return nil
            }
            return EmbyLibraryViewItem(id: id, name: name, collectionType: colType)
        }
    }

    func fetchResumeItems(server: EmbyServer, limit: Int = 16) async throws -> [EmbyMediaItem] {
        let json = try await requestJSON(
            base: server.activeURL,
            path: "/Users/\(Self.pathSegment(server.userId))/Items/Resume",
            query: [
                URLQueryItem(name: "Limit", value: "\(limit)"),
                URLQueryItem(name: "Recursive", value: "true"),
                URLQueryItem(name: "MediaTypes", value: "Video"),
                URLQueryItem(name: "Fields", value: "Overview,Genres,MediaSources,ParentId,UserData")
            ],
            token: server.accessToken,
            allowInsecureTLS: server.allowInsecureTLS
        )
        return parseItemsArray(from: json, serverId: server.id)
    }

    func fetchLatestItems(server: EmbyServer, parentId: String, limit: Int = 18) async throws -> [EmbyMediaItem] {
        let json = try await requestJSON(
            base: server.activeURL,
            path: "/Users/\(Self.pathSegment(server.userId))/Items/Latest",
            query: [
                URLQueryItem(name: "ParentId", value: parentId),
                URLQueryItem(name: "Limit", value: "\(limit)"),
                URLQueryItem(name: "Fields", value: "Overview,Genres,MediaSources,UserData,ProductionYear,PremiereDate,DateCreated,CommunityRating")
            ],
            token: server.accessToken,
            allowInsecureTLS: server.allowInsecureTLS
        )
        return parseItemsArray(from: json, serverId: server.id)
    }

    private func mediaPage(_ json: Any, serverId: UUID, start: Int, limit: Int) throws -> MediaPage {
        let dict = json as? [String: Any]
        guard let rows = (dict?["Items"] ?? json) as? [Any] else {
            throw EmbyClientError.decodingError("缺少媒体列表")
        }
        let items = rows.compactMap { $0 as? [String: Any] }.compactMap { parseItem($0, serverId: serverId) }
        let total = (dict?["TotalRecordCount"] as? NSNumber)?.intValue
            ?? (dict?["TotalRecordCount"] as? String).flatMap(Int.init)
        return MediaPage(items: items, rawCount: rows.count, rawTotal: total, start: start, limit: limit)
    }

    func fetchLibraryItems(
        server: EmbyServer,
        parentId: String?,
        includeItemTypes: String = "Movie,Series",
        sortBy: String = "DateCreated",
        sortOrder: String = "Descending",
        startIndex: Int = 0,
        limit: Int = 60
    ) async throws -> MediaPage {
        var query = [
            URLQueryItem(name: "Recursive", value: "true"),
            URLQueryItem(name: "IncludeItemTypes", value: includeItemTypes),
            URLQueryItem(name: "SortBy", value: sortBy),
            URLQueryItem(name: "SortOrder", value: sortOrder),
            URLQueryItem(name: "StartIndex", value: "\(startIndex)"),
            URLQueryItem(name: "Limit", value: "\(limit)"),
            URLQueryItem(name: "EnableTotalRecordCount", value: "true"),
            URLQueryItem(name: "Fields", value: "Overview,Genres,MediaSources,UserData,ProductionYear,PremiereDate,DateCreated,CommunityRating")
        ]
        if let parentId, !parentId.isEmpty {
            query.append(URLQueryItem(name: "ParentId", value: parentId))
        }
        let json = try await requestJSON(
            base: server.activeURL,
            path: "/Users/\(Self.pathSegment(server.userId))/Items",
            query: query,
            token: server.accessToken,
            allowInsecureTLS: server.allowInsecureTLS
        )
        return try mediaPage(json, serverId: server.id, start: startIndex, limit: limit)
    }

    func searchItems(
        server: EmbyServer,
        term: String,
        parentId: String? = nil,
        includeItemTypes: String = "Movie,Series",
        sortBy: String? = nil,
        sortOrder: String? = nil,
        startIndex: Int = 0,
        limit: Int = 60
    ) async throws -> MediaPage {
        let trimmed = term.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return MediaPage(items: [], rawCount: 0, rawTotal: 0, start: 0, limit: limit) }
        var query = [
            URLQueryItem(name: "Recursive", value: "true"),
            URLQueryItem(name: "SearchTerm", value: trimmed),
            URLQueryItem(name: "IncludeItemTypes", value: includeItemTypes),
            URLQueryItem(name: "StartIndex", value: "\(startIndex)"),
            URLQueryItem(name: "Limit", value: "\(limit)"),
            URLQueryItem(name: "EnableTotalRecordCount", value: "true"),
            URLQueryItem(name: "Fields", value: "Overview,Genres,MediaSources,UserData,ProductionYear,PremiereDate,DateCreated,CommunityRating,OriginalTitle")
        ]
        if let parentId, !parentId.isEmpty {
            query.append(URLQueryItem(name: "ParentId", value: parentId))
        }
        if let sortBy, !sortBy.isEmpty {
            query.append(URLQueryItem(name: "SortBy", value: sortBy))
            if let sortOrder, !sortOrder.isEmpty {
                query.append(URLQueryItem(name: "SortOrder", value: sortOrder))
            }
        }
        let json = try await requestJSON(
            base: server.activeURL,
            path: "/Users/\(Self.pathSegment(server.userId))/Items",
            query: query,
            token: server.accessToken,
            allowInsecureTLS: server.allowInsecureTLS
        )
        return try mediaPage(json, serverId: server.id, start: startIndex, limit: limit)
    }

    func fetchBoxSetItems(server: EmbyServer, boxSetId: String, limit: Int = 100) async throws -> [EmbyMediaItem] {
        try await fetchBoxSetPage(server: server, boxSetId: boxSetId, start: 0, limit: limit).items
    }

    func fetchBoxSetPage(server: EmbyServer, boxSetId: String, start: Int, limit: Int = 100) async throws -> MediaPage {
        let json = try await requestJSON(
            base: server.activeURL,
            path: "/Users/\(Self.pathSegment(server.userId))/Items",
            query: [
                URLQueryItem(name: "ParentId", value: boxSetId),
                URLQueryItem(name: "StartIndex", value: "\(start)"),
                URLQueryItem(name: "EnableTotalRecordCount", value: "true"),
                URLQueryItem(name: "SortBy", value: "PremiereDate,ProductionYear,SortName"),
                URLQueryItem(name: "SortOrder", value: "Ascending"),
                URLQueryItem(name: "Limit", value: "\(limit)"),
                URLQueryItem(name: "Fields", value: "Overview,Genres,MediaSources,UserData,ProductionYear,PremiereDate,DateCreated,CommunityRating,OriginalTitle")
            ],
            token: server.accessToken,
            allowInsecureTLS: server.allowInsecureTLS
        )
        return try mediaPage(json, serverId: server.id, start: start, limit: limit)
    }

    func fetchFavorites(server: EmbyServer, start: Int = 0, limit: Int = 80) async throws -> MediaPage {
        let json = try await requestJSON(
            base: server.activeURL,
            path: "/Users/\(Self.pathSegment(server.userId))/Items",
            query: [
                URLQueryItem(name: "Recursive", value: "true"),
                URLQueryItem(name: "Filters", value: "IsFavorite"),
                URLQueryItem(name: "StartIndex", value: String(start)),
                URLQueryItem(name: "IncludeItemTypes", value: "Movie,Series,BoxSet,Episode,Video"),
                URLQueryItem(name: "EnableTotalRecordCount", value: "true"),
                URLQueryItem(name: "SortBy", value: "SortName"),
                URLQueryItem(name: "Limit", value: "\(limit)"),
                URLQueryItem(name: "Fields", value: "Overview,Genres,MediaSources,UserData,ProductionYear,PremiereDate,DateCreated,CommunityRating")
            ],
            token: server.accessToken,
            allowInsecureTLS: server.allowInsecureTLS
        )
        return try mediaPage(json, serverId: server.id, start: start, limit: limit)
    }

    func fetchItemDetail(server: EmbyServer, itemId: String, timeout: TimeInterval? = nil) async throws -> EmbyMediaItem {
        let json = try await requestJSON(
            base: server.activeURL,
            path: "/Users/\(Self.pathSegment(server.userId))/Items/\(Self.pathSegment(itemId))",
            query: [
                URLQueryItem(name: "Fields", value: "Overview,Genres,Studios,People,MediaSources,UserData,OriginalTitle,OfficialRating")
            ],
            token: server.accessToken,
            allowInsecureTLS: server.allowInsecureTLS,
            timeout: timeout
        )
        guard let dict = json as? [String: Any],
              let item = parseItem(dict, serverId: server.id) else {
            throw EmbyClientError.decodingError("无法解析影视详情")
        }
        return item
    }

    func fetchSeasons(server: EmbyServer, seriesId: String) async throws -> [EmbyMediaItem] {
        let json = try await requestJSON(
            base: server.activeURL,
            path: "/Shows/\(Self.pathSegment(seriesId))/Seasons",
            query: [
                URLQueryItem(name: "UserId", value: server.userId),
                URLQueryItem(name: "Fields", value: "Overview,UserData")
            ],
            token: server.accessToken,
            allowInsecureTLS: server.allowInsecureTLS
        )
        return parseItemsArray(from: json, serverId: server.id)
    }

    func playbackEpisodes(server: EmbyServer, item: EmbyMediaItem) async throws -> [EmbyMediaItem] {
        try await withThrowingTaskGroup(of: [EmbyMediaItem].self) { group in
            group.addTask { try await self.loadSiblings(server: server, item: item) }
            group.addTask {
                try await Task.sleep(for: .seconds(13))
                throw URLError(.timedOut)
            }
            defer { group.cancelAll() }
            guard let result = try await group.next() else { throw CancellationError() }
            return result
        }
    }

    private func loadSiblings(server: EmbyServer, item: EmbyMediaItem) async throws -> [EmbyMediaItem] {
        var series = item.seriesId.flatMap { $0.isEmpty ? nil : $0 }
        var season = item.seasonId.flatMap { $0.isEmpty ? nil : $0 }
        var fetchedDetail = false
        if series == nil && season == nil {
            let detail = try await fetchItemDetail(server: server, itemId: item.id, timeout: 4)
            series = detail.seriesId.flatMap { $0.isEmpty ? nil : $0 }
            season = detail.seasonId.flatMap { $0.isEmpty ? nil : $0 }
            fetchedDetail = true
        }
        try Task.checkCancellation()
        func siblings(_ list: [EmbyMediaItem]) -> [EmbyMediaItem] {
            guard let current = list.first(where: { $0.id == item.id }) else { return [] }
            var seen = Set<String>()
            return list.filter { ep in
                guard ep.type == "Episode", seen.insert(ep.id).inserted else { return false }
                if let id = current.seasonId, let other = ep.seasonId { return id == other }
                if let number = current.parentIndexNumber ?? item.parentIndexNumber,
                   let other = ep.parentIndexNumber { return number == other }
                return true
            }
        }

        var primary = [EmbyMediaItem]()
        var primaryError: Error?
        if let series, !series.isEmpty {
            do {
                primary = siblings(try await fetchEpisodes(server: server, seriesId: series,
                                                           seasonId: season, lightweight: true))
                if primary.count > 1 { return primary }
            } catch EmbyClientError.unauthorized(let message) {
                throw EmbyClientError.unauthorized(message)
            } catch is CancellationError {
                throw CancellationError()
            } catch {
                try Task.checkCancellation()
                primaryError = error
            }
        }
        try Task.checkCancellation()
        // If we only had SeriesId (missing SeasonId) and the full-series list failed/timed out
        // or was incomplete, look up the item's SeasonId within the remaining budget so we can
        // query just the single season folder.
        if season == nil && !fetchedDetail {
            do {
                let detail = try await fetchItemDetail(server: server, itemId: item.id, timeout: 4)
                season = detail.seasonId.flatMap { $0.isEmpty ? nil : $0 }
                fetchedDetail = true
            } catch EmbyClientError.unauthorized(let message) {
                throw EmbyClientError.unauthorized(message)
            } catch is CancellationError {
                throw CancellationError()
            } catch {
                try Task.checkCancellation()
                if let primaryError { throw primaryError }
            }
        }
        try Task.checkCancellation()
        // An episode may only carry SeasonId. Some servers expose the full
        // list via the parent folder but omit it on Shows/{id}/Episodes.
        if let season, !season.isEmpty {
            PlaybackLogger.shared.record(level: "info", category: "episodes", message: "trying season folder")
            let folder = try await episodePages(
                server: server, path: "/Users/\(Self.pathSegment(server.userId))/Items",
                query: [
                    URLQueryItem(name: "ParentId", value: season),
                    URLQueryItem(name: "IncludeItemTypes", value: "Episode"),
                    URLQueryItem(name: "SortBy", value: "ParentIndexNumber,IndexNumber,SortName"),
                    URLQueryItem(name: "SortOrder", value: "Ascending"),
                    URLQueryItem(name: "Fields", value: "UserData")
                ], timeout: 5)
            let alternate = siblings(folder)
            if !alternate.isEmpty { return alternate }
        }
        if let primaryError, primary.isEmpty { throw primaryError }
        guard !primary.isEmpty else { throw EmbyClientError.decodingError("列表中未找到当前集") }
        return primary
    }

    func fetchEpisodes(server: EmbyServer, seriesId: String, seasonId: String?, lightweight: Bool = false) async throws -> [EmbyMediaItem] {
        try await episodePages(
            server: server, path: "/Shows/\(Self.pathSegment(seriesId))/Episodes",
            query: [
                URLQueryItem(name: "UserId", value: server.userId),
                URLQueryItem(name: "Fields", value: lightweight ? "UserData" : "Overview,MediaSources,UserData")
            ] + (seasonId.flatMap { $0.isEmpty ? nil : [URLQueryItem(name: "SeasonId", value: $0)] } ?? []),
            timeout: lightweight ? 6 : nil
        )
    }

    // Follow the server's raw row count even when it caps Limit or returns duplicate items.
    private func episodePages(server: EmbyServer, path: String, query: [URLQueryItem],
                              timeout: TimeInterval?) async throws -> [EmbyMediaItem] {
        let limit = 200
        var offset = 0
        var seen = Set<String>()
        var episodes = [EmbyMediaItem]()
        while true {
            try Task.checkCancellation()
            let json = try await requestJSON(
                base: server.activeURL, path: path, query: query + [
                    URLQueryItem(name: "StartIndex", value: String(offset)),
                    URLQueryItem(name: "Limit", value: String(limit))
                ], token: server.accessToken, allowInsecureTLS: server.allowInsecureTLS, timeout: timeout)
            let page = try mediaPage(json, serverId: server.id, start: offset, limit: limit)
            let before = episodes.count
            episodes.append(contentsOf: page.items.filter { seen.insert($0.id).inserted })
            guard page.hasMore else {
                if page.nextOffset < page.totalCount { throw EmbyClientError.decodingError("剧集列表不完整") }
                return episodes
            }
            // Do not spin forever on servers ignoring StartIndex.
            guard page.nextOffset > offset, episodes.count > before else {
                throw EmbyClientError.decodingError("服务器未返回后续剧集")
            }
            offset = page.nextOffset
        }
    }

    func fetchNextUp(server: EmbyServer, seriesId: String) async throws -> [EmbyMediaItem] {
        let json = try await requestJSON(
            base: server.activeURL,
            path: "/Shows/NextUp",
            query: [
                URLQueryItem(name: "UserId", value: server.userId),
                URLQueryItem(name: "SeriesId", value: seriesId),
                URLQueryItem(name: "Fields", value: "Overview,MediaSources,UserData")
            ],
            token: server.accessToken,
            allowInsecureTLS: server.allowInsecureTLS
        )
        return parseItemsArray(from: json, serverId: server.id)
    }

    func fetchSimilar(server: EmbyServer, itemId: String, limit: Int = 12) async throws -> [EmbyMediaItem] {
        let json = try await requestJSON(
            base: server.activeURL,
            path: "/Items/\(Self.pathSegment(itemId))/Similar",
            query: [
                URLQueryItem(name: "UserId", value: server.userId),
                URLQueryItem(name: "Limit", value: "\(limit)"),
                URLQueryItem(name: "Fields", value: "Overview,UserData,ProductionYear,CommunityRating")
            ],
            token: server.accessToken,
            allowInsecureTLS: server.allowInsecureTLS
        )
        return parseItemsArray(from: json, serverId: server.id)
    }

    // MARK: - Playback Stream & Sync

    static func hasPlaybackInfoError(_ raw: Any?) -> Bool {
        guard let raw, !(raw is NSNull) else { return false }
        if let s = raw as? String {
            let trimmed = s.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
            return !trimmed.isEmpty && trimmed != "0" && trimmed != "none"
        }
        if let n = raw as? NSNumber {
            if CFGetTypeID(n) == CFBooleanGetTypeID() {
                return n.boolValue
            }
            return n.intValue != 0
        }
        return true
    }

    /// Prefer the freshly resolved PlaybackInfo source bitrate; only fall back to the
    /// matching `MediaSourceId` entry on `item` (never an unrelated version's bitrate).
    static func resolvedBitrate(resolution: EmbyPlaybackResolution, item: EmbyMediaItem) -> Int? {
        if let br = resolution.selectedSource.bitrate, br > 0 { return br }
        if let id = resolution.mediaSourceId, !id.isEmpty,
           let matched = item.mediaSources.first(where: { $0.id == id }),
           let br = matched.bitrate, br > 0 {
            return br
        }
        return nil
    }

    /// Infer the actual server-delivered subtitle format (checking the delivery URL first in case
    /// the server transcodes e.g. `subrip` -> `.vtt` or `.srt`, then falling back to stream codec).
    static func subtitleFileExtension(deliveryURL: URL, codec: String?) -> String? {
        let known: Set<String> = ["srt", "vtt", "ass", "ssa", "sub", "sup", "idx", "smi"]
        func normalize(_ raw: String?) -> String? {
            guard let raw else { return nil }
            let token = raw.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
            guard !token.isEmpty else { return nil }
            switch token {
            case "subrip": return "srt"
            case "webvtt": return "vtt"
            case "sami": return "smi"
            case "pgssub", "hdmv_pgs_subtitle": return "sup"
            default: return known.contains(token) ? token : nil
            }
        }
        if let pathExt = normalize(deliveryURL.pathExtension) { return pathExt }
        if let queryFmt = URLComponents(url: deliveryURL, resolvingAgainstBaseURL: false)?
            .queryItems?
            .first(where: { $0.name.lowercased() == "fmt" })?
            .value,
           let fmtExt = normalize(queryFmt) {
            return fmtExt
        }
        return normalize(codec)
    }

    static func chooseSource(_ sources: [EmbyMediaSource], preferred: String?) throws -> EmbyMediaSource {
        let playable = sources.filter {
            !$0.id.isEmpty && (
                $0.supportsDirectPlay
                || $0.supportsDirectStream
                || !($0.directStreamUrl ?? "").isEmpty
                || ($0.supportsTranscoding && !($0.transcodingUrl ?? "").isEmpty)
            )
        }
        if let preferred, !preferred.isEmpty {
            guard let exact = playable.first(where: { $0.id == preferred }) else {
                throw EmbyClientError.mediaSourceUnavailable
            }
            return exact
        }
        guard let first = playable.first else { throw EmbyClientError.noPlayableStream }
        return first
    }

    func resolvePlayback(
        server: EmbyServer,
        item: EmbyMediaItem,
        preferredMediaSourceId: String? = nil,
        preview: Bool = false
    ) async throws -> EmbyPlaybackResolution {
        if ["Series", "BoxSet", "Season", "Folder"].contains(item.type) {
            throw EmbyClientError.noPlayableStream
        }

        // Fetch fresh PlaybackInfo to ensure accurate DirectStreamUrl & MediaSources
        let sources: [EmbyMediaSource]
        var sessionID: String?
        var playbackQuery = [
            URLQueryItem(name: "UserId", value: server.userId),
            URLQueryItem(name: "IsPlayback", value: preview ? "false" : "true"),
            URLQueryItem(name: "AutoOpenLiveStream", value: preview ? "false" : "true")
        ]
        if let preferredMediaSourceId, !preferredMediaSourceId.isEmpty {
            playbackQuery.append(URLQueryItem(name: "MediaSourceId", value: preferredMediaSourceId))
        }

        do {
            let rawResp = try await requestJSON(
                base: server.activeURL,
                path: "/Items/\(Self.pathSegment(item.id))/PlaybackInfo",
                method: "POST",
                query: playbackQuery,
                body: [
                    "DeviceProfile": [
                        "Name": "Lumino macOS (libmpv)",
                        "MaxStreamingBitrate": 140_000_000,
                        "MaxStaticBitrate": 140_000_000,
                        "DirectPlayProfiles": [
                            [
                                "Type": "Video",
                                "Container": "mkv,mp4,m4v,mov,ts,m2ts,webm,avi,flv,wmv,asf,mpg,mpeg,ogv,3gp,iso,strm",
                                "VideoCodec": "h264,hevc,h265,av1,vp9,vp8,mpeg4,mpeg2video,mpeg1video,vc1,wmv3,prores,mjpeg",
                                "AudioCodec": "aac,mp3,ac3,eac3,dts,dca,truehd,flac,opus,vorbis,alac,pcm,pcm_s16le,pcm_s24le,pcm_f32le,wmav2,mp2"
                            ],
                            [
                                "Type": "Video"
                            ],
                            [
                                "Type": "Audio"
                            ]
                        ],
                        "SubtitleProfiles": [
                            ["Format": "srt", "Method": "External"],
                            ["Format": "ass", "Method": "External"],
                            ["Format": "ssa", "Method": "External"],
                            ["Format": "vtt", "Method": "External"],
                            ["Format": "sub", "Method": "External"],
                            ["Format": "smi", "Method": "External"],
                            ["Format": "srt", "Method": "Embed"],
                            ["Format": "ass", "Method": "Embed"],
                            ["Format": "ssa", "Method": "Embed"],
                            ["Format": "vtt", "Method": "Embed"],
                            ["Format": "pgssub", "Method": "Embed"],
                            ["Format": "dvdsub", "Method": "Embed"],
                            ["Format": "dvbsub", "Method": "Embed"]
                        ]
                    ]
                ],
                token: server.accessToken,
                allowInsecureTLS: server.allowInsecureTLS
            )
            try Task.checkCancellation()
            guard let info = rawResp as? [String: Any],
                  !Self.hasPlaybackInfoError(info["ErrorCode"]),
                  let rawSources = info["MediaSources"] as? [[String: Any]] else {
                throw EmbyClientError.noPlayableStream
            }
            sessionID = (info["PlaySessionId"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines)
            sources = rawSources.compactMap(parseMediaSource)
        } catch EmbyClientError.httpError(let status, _) where [405, 501].contains(status) {
            // Older servers explicitly lacking this endpoint only.
            try Task.checkCancellation()
            if item.mediaSources.isEmpty {
                let detail = try await fetchItemDetail(server: server, itemId: item.id, timeout: 6)
                guard detail.id == item.id else { throw EmbyClientError.noPlayableStream }
                sources = detail.mediaSources
            } else {
                sources = item.mediaSources
            }
        } catch URLError.cancelled {
            throw CancellationError()
        }
        try Task.checkCancellation()
        let selectedSource = try Self.chooseSource(sources, preferred: preferredMediaSourceId)

        let serverOriginURL = URL(string: server.activeURL)
        var streamURL: URL
        var isTranscoding = false
        var method: EmbyPlaybackSession.Method = .directStream
        if let directPath = selectedSource.directStreamUrl, !directPath.isEmpty {
            if directPath.lowercased().hasPrefix("http://") || directPath.lowercased().hasPrefix("https://"),
               let direct = URL(string: directPath) {
                guard SystemProxyDetector.isAllowedRemoteTarget(direct, from: serverOriginURL) else {
                    throw EmbyClientError.invalidURL
                }
                streamURL = direct
            } else {
                streamURL = try buildURL(
                    base: server.activeURL,
                    path: directPath,
                    query: []
                )
            }
        } else if !selectedSource.supportsDirectPlay,
                  !selectedSource.supportsDirectStream,
                  selectedSource.supportsTranscoding,
                  let transcodePath = selectedSource.transcodingUrl, !transcodePath.isEmpty {
            isTranscoding = true
            method = .transcode
            if transcodePath.lowercased().hasPrefix("http://") || transcodePath.lowercased().hasPrefix("https://"),
               let direct = URL(string: transcodePath) {
                guard SystemProxyDetector.isAllowedRemoteTarget(direct, from: serverOriginURL) else {
                    throw EmbyClientError.invalidURL
                }
                streamURL = direct
            } else {
                streamURL = try buildURL(
                    base: server.activeURL,
                    path: transcodePath,
                    query: []
                )
            }
        } else {
            method = .directPlay
            var q = [
                URLQueryItem(name: "Static", value: "true"),
                URLQueryItem(name: "api_key", value: server.accessToken),
                URLQueryItem(name: "DeviceId", value: deviceId),
                URLQueryItem(name: "MediaSourceId", value: selectedSource.id)
            ]
            if let container = selectedSource.container, !container.isEmpty {
                q.append(URLQueryItem(name: "Container", value: container))
            }
            streamURL = try buildURL(base: server.activeURL, path: "/Videos/\(Self.pathSegment(item.id))/stream", query: q)
        }

        let streamIsSameOrigin: Bool = {
            guard let origin = serverOriginURL else { return false }
            return Self.isSameOrigin(streamURL, origin)
        }()

        // Ensure same-origin Emby/Jellyfin stream URLs carry api_key in the query string rather than
        // Authorization/X-Emby-Token HTTP headers. FFmpeg/libmpv forwards http-header-fields across
        // cross-origin 302 redirects verbatim, which leaks tokens to third-party CDNs and causes
        // presigned cloud storage (S3/R2/OSS/OneDrive/115) to reject requests with HTTP 400 Bad Request.
        if streamIsSameOrigin {
            let query = URLComponents(url: streamURL, resolvingAgainstBaseURL: false)?.queryItems ?? []
            if sessionID?.isEmpty != false {
                sessionID = query.first { $0.name.lowercased() == "playsessionid" }?.value
            }
            if !isTranscoding, selectedSource.supportsDirectPlay,
               query.contains(where: { $0.name.lowercased() == "static" && $0.value?.lowercased() == "true" }) {
                method = .directPlay
            }
            streamURL = Self.ensureQueryAPIKey(url: streamURL, token: server.accessToken)
        }

        var externalSubs: [ExternalSubtitleTrack] = []
        for stream in selectedSource.mediaStreams where stream.type == "Subtitle" && stream.isExternal {
            let title = stream.displayTitle ?? stream.title ?? stream.language ?? "外挂字幕 #\(stream.index)"
            let subURL: URL?
            if let delivery = stream.deliveryUrl, !delivery.isEmpty {
                if delivery.lowercased().hasPrefix("http://") || delivery.lowercased().hasPrefix("https://") {
                    if let parsed = URL(string: delivery),
                       SystemProxyDetector.isAllowedRemoteTarget(parsed, from: serverOriginURL) {
                        subURL = parsed
                    } else {
                        subURL = nil
                    }
                } else {
                    subURL = try? buildURL(
                        base: server.activeURL,
                        path: delivery,
                        query: []
                    )
                }
            } else {
                let ext = stream.codec ?? "srt"
                subURL = try? buildURL(
                    base: server.activeURL,
                    path: "/Videos/\(Self.pathSegment(item.id))/\(Self.pathSegment(selectedSource.id))/Subtitles/\(stream.index)/Stream.\(Self.pathSegment(ext))",
                    query: []
                )
            }
            if let subURL {
                let sameOrigin = serverOriginURL.map { Self.isSameOrigin(subURL, $0) } ?? false
                externalSubs.append(ExternalSubtitleTrack(
                    title: title,
                    language: stream.language,
                    url: subURL,
                    headers: sameOrigin ? imageAuthHeaders(for: server) : [:],
                    allowSelfSigned: sameOrigin && server.allowInsecureTLS,
                    isEmby: true,
                    fileExtension: Self.subtitleFileExtension(deliveryURL: subURL, codec: stream.codec)
                ))
            }
        }

        // Do not attach Authorization/X-Emby-Token headers to libmpv stream requests (auth is carried via
        // same-origin ?api_key= query param; avoids breaking 302 redirects to S3/OSS/R2/115 with HTTP 400).
        return EmbyPlaybackResolution(
            streamURL: streamURL,
            headers: [:],
            allowInsecureTLS: server.allowInsecureTLS && streamIsSameOrigin,
            mediaSourceId: selectedSource.id,
            selectedSource: selectedSource,
            isTranscoding: isTranscoding,
            externalSubtitles: externalSubs,
            playbackSession: EmbyPlaybackSession(id: sessionID?.isEmpty == false ? sessionID : nil, method: method)
        )
    }

    func reportPlaybackStart(server: EmbyServer, itemId: String, mediaSourceId: String?, session: EmbyPlaybackSession, positionSeconds: Double) async {
        let body = session.report(itemId: itemId, sourceId: mediaSourceId, position: positionSeconds, paused: false)
        _ = try? await requestJSON(
            base: server.activeURL,
            path: "/Sessions/Playing",
            method: "POST",
            body: body,
            token: server.accessToken,
            allowInsecureTLS: server.allowInsecureTLS
        )
    }

    func reportPlaybackProgress(server: EmbyServer, itemId: String, mediaSourceId: String?, session: EmbyPlaybackSession, positionSeconds: Double, isPaused: Bool) async {
        let body = session.report(itemId: itemId, sourceId: mediaSourceId, position: positionSeconds, paused: isPaused)
        _ = try? await requestJSON(
            base: server.activeURL,
            path: "/Sessions/Playing/Progress",
            method: "POST",
            body: body,
            token: server.accessToken,
            allowInsecureTLS: server.allowInsecureTLS
        )
    }

    func reportPlaybackStopped(server: EmbyServer, itemId: String, mediaSourceId: String?, session: EmbyPlaybackSession, positionSeconds: Double) async {
        let body = session.report(itemId: itemId, sourceId: mediaSourceId, position: positionSeconds, paused: nil)
        _ = try? await requestJSON(
            base: server.activeURL,
            path: "/Sessions/Playing/Stopped",
            method: "POST",
            body: body,
            token: server.accessToken,
            allowInsecureTLS: server.allowInsecureTLS
        )
    }

    func setFavorite(server: EmbyServer, itemId: String, isFavorite: Bool) async throws {
        _ = try await requestJSON(
            base: server.activeURL,
            path: "/Users/\(Self.pathSegment(server.userId))/FavoriteItems/\(Self.pathSegment(itemId))",
            method: isFavorite ? "POST" : "DELETE",
            token: server.accessToken,
            allowInsecureTLS: server.allowInsecureTLS
        )
    }

    func setPlayed(server: EmbyServer, itemId: String, isPlayed: Bool) async throws {
        _ = try await requestJSON(
            base: server.activeURL,
            path: "/Users/\(Self.pathSegment(server.userId))/PlayedItems/\(Self.pathSegment(itemId))",
            method: isPlayed ? "POST" : "DELETE",
            token: server.accessToken,
            allowInsecureTLS: server.allowInsecureTLS
        )
    }

    // MARK: - Image URLs (authenticated via imageAuthHeaders; omit ?api_key= to keep tokens out of URLs, logs & cache keys)

    func imageURL(server: EmbyServer, itemId: String, kind: EmbyImageKind, maxWidth: Int = 520) -> URL? {
        let path: String
        switch kind {
        case .primary, .thumb:
            path = "/Items/\(Self.pathSegment(itemId))/Images/Primary"
        case .backdrop:
            path = "/Items/\(Self.pathSegment(itemId))/Images/Backdrop/0"
        }
        return try? buildURL(
            base: server.activeURL,
            path: path,
            query: [
                URLQueryItem(name: "maxWidth", value: "\(maxWidth)"),
                URLQueryItem(name: "quality", value: "90")
            ]
        )
    }

    func imageURL(server: EmbyServer, item: EmbyMediaItem, kind: EmbyImageKind, maxWidth: Int = 520) -> URL? {
        switch kind {
        case .primary:
            if let tag = item.primaryImageTag {
                return try? buildURL(
                    base: server.activeURL,
                    path: "/Items/\(Self.pathSegment(item.id))/Images/Primary",
                    query: [
                        URLQueryItem(name: "maxWidth", value: "\(maxWidth)"),
                        URLQueryItem(name: "tag", value: tag),
                        URLQueryItem(name: "quality", value: "90")
                    ]
                )
            }
            if let seriesId = item.seriesId {
                return try? buildURL(
                    base: server.activeURL,
                    path: "/Items/\(Self.pathSegment(seriesId))/Images/Primary",
                    query: [
                        URLQueryItem(name: "maxWidth", value: "\(maxWidth)"),
                        URLQueryItem(name: "quality", value: "90")
                    ]
                )
            }
            return nil

        case .backdrop:
            if let tag = item.backdropImageTag {
                return try? buildURL(
                    base: server.activeURL,
                    path: "/Items/\(Self.pathSegment(item.id))/Images/Backdrop/0",
                    query: [
                        URLQueryItem(name: "maxWidth", value: "\(maxWidth)"),
                        URLQueryItem(name: "tag", value: tag),
                        URLQueryItem(name: "quality", value: "90")
                    ]
                )
            }
            if let pid = item.parentBackdropItemId, let tag = item.parentBackdropImageTag {
                return try? buildURL(
                    base: server.activeURL,
                    path: "/Items/\(Self.pathSegment(pid))/Images/Backdrop/0",
                    query: [
                        URLQueryItem(name: "maxWidth", value: "\(maxWidth)"),
                        URLQueryItem(name: "tag", value: tag),
                        URLQueryItem(name: "quality", value: "90")
                    ]
                )
            }
            if let seriesId = item.seriesId {
                return try? buildURL(
                    base: server.activeURL,
                    path: "/Items/\(Self.pathSegment(seriesId))/Images/Backdrop/0",
                    query: [
                        URLQueryItem(name: "maxWidth", value: "\(maxWidth)"),
                        URLQueryItem(name: "quality", value: "90")
                    ]
                )
            }
            return imageURL(server: server, item: item, kind: .primary, maxWidth: maxWidth)

        case .thumb:
            if let tag = item.primaryImageTag {
                return try? buildURL(
                    base: server.activeURL,
                    path: "/Items/\(Self.pathSegment(item.id))/Images/Primary",
                    query: [
                        URLQueryItem(name: "maxWidth", value: "\(maxWidth)"),
                        URLQueryItem(name: "tag", value: tag),
                        URLQueryItem(name: "quality", value: "88")
                    ]
                )
            }
            return imageURL(server: server, item: item, kind: .backdrop, maxWidth: maxWidth)
        }
    }

    // MARK: - JSON Parsing

    private func parseItemsArray(from json: Any, serverId: UUID) -> [EmbyMediaItem] {
        if let arr = json as? [[String: Any]] {
            return arr.compactMap { parseItem($0, serverId: serverId) }
        }
        if let dict = json as? [String: Any], let arr = dict["Items"] as? [[String: Any]] {
            return arr.compactMap { parseItem($0, serverId: serverId) }
        }
        return []
    }

    private func parseItem(_ dict: [String: Any], serverId: UUID) -> EmbyMediaItem? {
        guard let id = dict["Id"] as? String,
              let name = dict["Name"] as? String else {
            return nil
        }

        let userData = dict["UserData"] as? [String: Any]
        let imageTags = dict["ImageTags"] as? [String: Any]
        let backdropTags = dict["BackdropImageTags"] as? [String]
        let parentBackdropTags = dict["ParentBackdropImageTags"] as? [String]

        let peopleRaw = dict["People"] as? [[String: Any]] ?? []
        let people: [EmbyPerson] = peopleRaw.prefix(12).compactMap { p in
            guard let pname = p["Name"] as? String else { return nil }
            let pid = (p["Id"] as? String) ?? UUID().uuidString
            return EmbyPerson(id: pid, name: pname, role: p["Role"] as? String, type: p["Type"] as? String)
        }

        let studiosRaw = dict["Studios"] as? [[String: Any]] ?? []
        let studios = studiosRaw.compactMap { $0["Name"] as? String }

        let sourcesRaw = dict["MediaSources"] as? [[String: Any]] ?? []
        let sources = sourcesRaw.compactMap(parseMediaSource)

        let rating: Double?
        if let d = dict["CommunityRating"] as? Double {
            rating = d
        } else if let n = dict["CommunityRating"] as? NSNumber {
            rating = n.doubleValue
        } else {
            rating = nil
        }

        let runTimeTicks = (dict["RunTimeTicks"] as? NSNumber)?.int64Value
        let posTicks = (userData?["PlaybackPositionTicks"] as? NSNumber)?.int64Value ?? 0

        return EmbyMediaItem(
            id: id,
            serverId: serverId,
            name: name,
            originalTitle: dict["OriginalTitle"] as? String,
            type: (dict["Type"] as? String) ?? "Video",
            overview: dict["Overview"] as? String,
            productionYear: dict["ProductionYear"] as? Int,
            premiereDate: dict["PremiereDate"] as? String,
            dateCreated: dict["DateCreated"] as? String,
            communityRating: rating,
            officialRating: dict["OfficialRating"] as? String,
            runTimeTicks: runTimeTicks,
            genres: (dict["Genres"] as? [String]) ?? [],
            studios: studios,
            people: people,
            seriesId: dict["SeriesId"] as? String,
            seriesName: dict["SeriesName"] as? String,
            seasonId: dict["SeasonId"] as? String,
            seasonName: dict["SeasonName"] as? String,
            parentIndexNumber: dict["ParentIndexNumber"] as? Int,
            indexNumber: dict["IndexNumber"] as? Int,
            playbackPositionTicks: posTicks,
            isPlayed: (userData?["Played"] as? Bool) ?? false,
            isFavorite: (userData?["IsFavorite"] as? Bool) ?? false,
            primaryImageTag: imageTags?["Primary"] as? String,
            backdropImageTag: backdropTags?.first,
            parentBackdropItemId: dict["ParentBackdropItemId"] as? String,
            parentBackdropImageTag: parentBackdropTags?.first,
            mediaSources: sources,
            localFilePath: nil
        )
    }

    private func parseMediaSource(_ dict: [String: Any]) -> EmbyMediaSource? {
        guard let id = dict["Id"] as? String else { return nil }
        let streamsRaw = dict["MediaStreams"] as? [[String: Any]] ?? []
        let streams: [EmbyMediaStream] = streamsRaw.compactMap { s in
            guard let index = s["Index"] as? Int,
                  let type = s["Type"] as? String else { return nil }
            return EmbyMediaStream(
                index: index,
                type: type,
                codec: s["Codec"] as? String,
                language: s["Language"] as? String,
                displayTitle: s["DisplayTitle"] as? String,
                title: s["Title"] as? String,
                width: s["Width"] as? Int,
                height: s["Height"] as? Int,
                videoRange: (s["VideoRange"] as? String) ?? (s["VideoRangeType"] as? String),
                isDefault: (s["IsDefault"] as? Bool) ?? false,
                isExternal: (s["IsExternal"] as? Bool) ?? false,
                deliveryUrl: s["DeliveryUrl"] as? String
            )
        }

        return EmbyMediaSource(
            id: id,
            name: dict["Name"] as? String,
            container: dict["Container"] as? String,
            size: (dict["Size"] as? NSNumber)?.int64Value,
            bitrate: (dict["Bitrate"] as? NSNumber)?.intValue,
            directStreamUrl: dict["DirectStreamUrl"] as? String,
            transcodingUrl: dict["TranscodingUrl"] as? String,
            supportsDirectPlay: (dict["SupportsDirectPlay"] as? Bool) ?? true,
            supportsDirectStream: (dict["SupportsDirectStream"] as? Bool) ?? true,
            supportsTranscoding: (dict["SupportsTranscoding"] as? Bool) ?? ((dict["TranscodingUrl"] as? String)?.isEmpty == false),
            mediaStreams: streams
        )
    }
}
