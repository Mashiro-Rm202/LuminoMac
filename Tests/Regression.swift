import Foundation
import CryptoKit
import CLibMPV

private final class MockHTTP: URLProtocol {
    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func stopLoading() {}
    override func startLoading() {
        guard let url = request.url else { return }
        let body: String
        var status = 200
        var imageData: Data?
        switch url.path {
        case "/image", "/large":
            if url.query == "private", request.value(forHTTPHeaderField: "X-Emby-Token") != "fixture-a" {
                status = 403
            }
            Thread.sleep(forTimeInterval: 0.06)
            imageData = Data(base64Encoded: "iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAQAAAC1HAwCAAAAC0lEQVR42mNk+A8AAQUBAScY42YAAAAASUVORK5CYII=")
            body = ""
        case "/Users/u/Items/e1":
            body = #"{"Id":"e1","Name":"one","Type":"Episode","SeriesId":"series","ParentIndexNumber":1}"#
        case "/Shows/paged/Episodes", "/Users/paged-user/Items":
            let query = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems ?? []
            let offset = query.first { $0.name == "StartIndex" }?.value
            let favorites = query.contains(URLQueryItem(name: "Filters", value: "IsFavorite"))
            if favorites {
                precondition(query.contains(URLQueryItem(name: "EnableTotalRecordCount", value: "true")))
                precondition(query.first { $0.name == "IncludeItemTypes" }?.value?.split(separator: ",").contains("BoxSet") == true)
            }
            if favorites && offset == "0" {
                body = #"{"Items":[{"Id":"one","Name":"One","Type":"BoxSet"},{"Id":"two","Name":"Two","Type":"Episode"}],"TotalRecordCount":3}"#
            } else if offset == "0" {
                body = #"{"Items":[{"Id":"one","Name":"One","Type":"Episode"},{"Id":"two","Name":"Two","Type":"Episode"}],"TotalRecordCount":3}"#
            } else {
                precondition(offset == "2")
                body = #"{"Items":[{"Id":"three","Name":"Three","Type":"Episode"}],"TotalRecordCount":3}"#
            }
        case "/Items/three/PlaybackInfo":
            status = 405
            body = "{}"
        case "/Users/u/Items/three":
            body = #"{"Id":"three","Name":"Three","Type":"Episode","MediaSources":[{"Id":"m","SupportsDirectPlay":true,"Container":"mp4"}]}"#
        case "/Shows/series/Episodes":
            precondition(url.query?.contains("SeasonId") != true)
            body = #"{"Items":[{"Id":"e1","Name":"one","Type":"Episode","ParentIndexNumber":1},{"Id":"e2","Name":"two","Type":"Episode","ParentIndexNumber":1},{"Id":"e2","Name":"two","Type":"Episode","ParentIndexNumber":1},{"Id":"e3","Name":"three","Type":"Episode","ParentIndexNumber":2}]}"#
        case "/Users/partial/Items/Latest", "/Users/partial/Items/Resume":
            status = 403
            body = "{}"
        case "/Users/u/Views", "/Users/partial/Views":
            body = #"{"Items":[{"Id":"lib","Name":"Movie"}]}"#
        case "/Users/u/Items/Latest":
            Thread.sleep(forTimeInterval: 0.10)
            body = "[]"
        case "/Users/u/Items/Resume":
            body = #"{"Items":[]}"#
        case "/Users/u/Items":
            body = #"{"Items":[{"Id":"fav","Name":"Fav","Type":"Movie","ProductionYear":2017,"PremiereDate":"2017-04-15T00:00:00.0000000Z","DateCreated":"2026-01-02T03:04:05.0000000Z"}]}"#
        case "/Users/u/Items/a", "/Users/u/Items/empty", "/Users/u/Items/blocked", "/Users/u/Items/zeroerr", "/Users/u/Items/sameorigin":
            body = #"{"Id":"\#(url.lastPathComponent)","Name":"A","Type":"Movie","MediaSources":[{"Id":"m"}]}"#
        case "/Items/empty/PlaybackInfo": body = #"{"MediaSources":[]}"#
        case "/Items/blocked/PlaybackInfo": body = #"{"MediaSources":[{"Id":"m","SupportsDirectPlay":false,"SupportsDirectStream":false}]}"#
        case "/Items/zeroerr/PlaybackInfo": body = #"{"ErrorCode":0,"PlaySessionId":"transcode-session","MediaSources":[{"Id":"m","SupportsDirectPlay":false,"SupportsDirectStream":false,"SupportsTranscoding":true,"TranscodingUrl":"/videos/zeroerr/master.m3u8"}]}"#
        case "/Items/sameorigin/PlaybackInfo":
            body = #"{"MediaSources":[{"Id":"m","DirectStreamUrl":"/videos/138358/stream.mkv?MediaSourceId=m&Static=true&PlaySessionId=ps1"}]}"#
        case "/Items/a/PlaybackInfo":
            Thread.sleep(forTimeInterval: 0.08)
            body = #"{"MediaSources":[{"Id":"m","DirectStreamUrl":"https://cdn.test/a","MediaStreams":[{"Index":1,"Type":"Subtitle","IsExternal":true,"DeliveryUrl":"https://media.test/a.srt"},{"Index":2,"Type":"Subtitle","IsExternal":true,"DeliveryUrl":"https://cdn.test/a.vtt"}]}]}"#
        case "/api/v2/search/episodes":
            body = #"{"success":true,"animes":[{"animeTitle":"A","episodes":[{"episodeId":1,"episodeTitle":"第1集"}]},{"animeTitle":"A","episodes":[{"episodeId":2,"episodeTitle":"开幕"}]}]}"#
        case "/prefix/api/v2/comment/ep:42":
            let timestamp = request.value(forHTTPHeaderField: "X-Timestamp")!
            let path = url.path(percentEncoded: true)
            precondition(path == "/prefix/api/v2/comment/ep%3A42")
            let signed = "test" + timestamp + path + "fixture"
            let signature = Data(SHA256.hash(data: Data(signed.utf8))).base64EncodedString()
            precondition(request.value(forHTTPHeaderField: "X-Signature") == signature)
            body = #"{"comments":[{"cid":"remote","p":"2,1,1","m":"ok"}]}"#
        case "/barrage/base/error":
            body = #"{"segment_index":{"1":{"segment_name":"1"}}}"#
        case "/barrage/base/partial":
            body = #"{"segment_index":{"1":{"segment_name":"../bad?query"},"2":{"segment_name":"2"}}}"#
        case "/barrage/segment/partial/2":
            body = #"{"barrage_list":[{"id":"x","content":"test","time_offset":1}]}"#
        default:
            status = 503
            body = "{}"
        }
        guard let response = HTTPURLResponse(url: url, statusCode: status, httpVersion: nil,
            headerFields: url.path == "/large" ? ["Content-Length": "17825792"] : nil) else { return }
        client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: imageData ?? Data(body.utf8))
        client?.urlProtocolDidFinishLoading(self)
    }
}

private final class MemoryCredentials: CredentialStorage, @unchecked Sendable {
    // The test only mutates this fixture between synchronous store operations.
    var values: [UUID: Data] = [:]
    var denyRead = false
    func add(_ data: Data, id: UUID) throws { values[id] = data }
    func remove(_ id: UUID) { values.removeValue(forKey: id) }
    func read(_ id: UUID) throws -> Data {
        guard !denyRead, let data = values[id] else { throw CredentialError.unavailable }
        return data
    }
}

@main
struct Regression {
    @MainActor static func checkPrivateStore(_ directory: URL, server: EmbyServer, api: EmbyClient) throws {
        let memory = MemoryCredentials()
        func open() -> AppStore { AppStore(storageDirectory: directory, client: api, credentials: memory) }
        let primary = directory.appendingPathComponent("store.json")
        let backup = directory.appendingPathComponent("store.backup.json")
        let original = open()
        original.servers = [server]
        original.history = [try JSONDecoder().decode(WatchHistoryEntry.self, from: Data(#"{"id":"kept","positionSeconds":42}"#.utf8))]
        original.preferences.danmaku.appSecret = "fixture-secret"
        try original.flushSavesSync()
        let originalBytes = try Data(contentsOf: primary)
        memory.denyRead = true
        original.setCredentialProtection(true)
        let unchanged = try Data(contentsOf: primary)
        precondition(original.isStoreWriteBlocked && originalBytes == unchanged && memory.values.isEmpty)
        memory.denyRead = false
        let store = open()
        store.setCredentialProtection(true)
        try store.flushSavesSync()
        let bytes = try Data(contentsOf: primary)
        let mirror = try Data(contentsOf: backup)
        let text = String(decoding: bytes, as: UTF8.self)
        precondition(store.protectsCredentials && bytes == mirror && memory.values.count == 1)
        precondition(!text.contains(server.accessToken) && !text.contains("fixture-secret"))
        memory.denyRead = true
        let denied = open()
        try denied.flushSavesSync()
        let afterDenial = try Data(contentsOf: primary)
        precondition(denied.isStoreWriteBlocked && bytes == afterDenial)
        memory.denyRead = false
        let modified = text.replacingOccurrences(of: "media.test", with: "other.test")
        try Data(modified.utf8).write(to: primary)
        precondition(open().isStoreWriteBlocked)
        try bytes.write(to: primary)
        do {
            // Recovery copies keep their credential alive. Isolate them from the
            // normal disable-and-cleanup case below.
            let recovery = directory.appendingPathComponent("recovery")
            try FileManager.default.createDirectory(at: recovery, withIntermediateDirectories: true)
            let primary = recovery.appendingPathComponent("store.json")
            let backup = recovery.appendingPathComponent("store.backup.json")
            try mirror.write(to: backup)
            func reopen() -> AppStore { AppStore(storageDirectory: recovery, client: api, credentials: memory) }
            var fields = try JSONSerialization.jsonObject(with: bytes) as! [String: Any]
            fields.removeValue(forKey: "history")
            fields["recentSearches"] = ["fresh"]
            let incomplete = try JSONSerialization.data(withJSONObject: fields)
            try incomplete.write(to: primary)
            let recovered = reopen()
            precondition(!recovered.isStoreWriteBlocked && recovered.protectsCredentials)
            precondition(recovered.history.first?.id == "kept" && recovered.recentSearches == ["fresh"])
            precondition(recovered.servers.first?.accessToken == server.accessToken)
            fields["credentialID"] = UUID().uuidString
            try JSONSerialization.data(withJSONObject: fields).write(to: primary)
            precondition(reopen().isStoreWriteBlocked)
            try bytes.write(to: primary)
            try incomplete.write(to: backup)
            let withPartialBackup = reopen()
            precondition(!withPartialBackup.isStoreWriteBlocked && withPartialBackup.history.count == 1)
            try mirror.write(to: backup)
            var empty = try JSONSerialization.jsonObject(with: bytes) as! [String: Any]
            empty["history"] = []
            try JSONSerialization.data(withJSONObject: empty).write(to: primary)
            let cleared = reopen()
            precondition(!cleared.isStoreWriteBlocked && cleared.history.isEmpty)
            try bytes.write(to: primary)
            print("PASS protected partial recovery, credential mismatch, incomplete backup and explicit empty history")

            var stale = try JSONSerialization.jsonObject(with: mirror) as! [String: Any]
            var damaged = stale
            damaged["history"] = (damaged["history"] as? [Any] ?? []) + [42]
            let partial = try JSONSerialization.data(withJSONObject: damaged)
            stale["credentialID"] = UUID().uuidString
            for bad in [try JSONSerialization.data(withJSONObject: stale), Data(modified.utf8)] {
                try bad.write(to: backup)
                try bytes.write(to: primary)
                let healthy = reopen()
                precondition(!healthy.isStoreWriteBlocked && healthy.history.first?.id == "kept")
                precondition(healthy.servers.first?.accessToken == server.accessToken)
                precondition(healthy.preferences.danmaku.appSecret == "fixture-secret")
                let before = Set(try FileManager.default.contentsOfDirectory(atPath: recovery.path))
                try partial.write(to: primary)
                let repaired = reopen()
                precondition(!repaired.isStoreWriteBlocked && repaired.protectsCredentials)
                precondition(repaired.history.map(\.id) == ["kept"] && repaired.servers.first?.accessToken == server.accessToken)
                let copies = Set(try FileManager.default.contentsOfDirectory(atPath: recovery.path)).subtracting(before)
                precondition(copies.contains { $0.hasPrefix("store.partial.") })
                precondition(!copies.contains { $0.hasPrefix("store.last-good.") })
                let archived = try copies.filter { $0.hasPrefix("store.unverified-backup.") }
                    .map { try Data(contentsOf: recovery.appendingPathComponent($0)) }
                precondition(archived == [bad])
                try Data("{".utf8).write(to: primary)
                precondition(reopen().isStoreWriteBlocked)
                try incomplete.write(to: primary)
                precondition(reopen().isStoreWriteBlocked)
                try partial.write(to: primary)
                try repaired.flushSavesSync()
                let healed = try Data(contentsOf: backup)
                let saved = try Data(contentsOf: primary)
                let reloaded = reopen()
                precondition(healed == saved && !reloaded.isStoreWriteBlocked && reloaded.history.first?.id == "kept")
            }
            try originalBytes.write(to: primary)
            try mirror.write(to: backup)
            precondition(reopen().isStoreWriteBlocked)
            print("PASS stale vault backup cannot block healthy primary, unsafe recovery and downgrade blocked")
        }
        let restored = open()
        precondition(restored.protectsCredentials && restored.servers.first?.accessToken == server.accessToken)
        precondition(restored.preferences.danmaku.appSecret == "fixture-secret")
        restored.setCredentialProtection(false)
        let legacy = open()
        precondition(!legacy.protectsCredentials && legacy.servers.first?.accessToken == server.accessToken)
        precondition(memory.values.isEmpty && legacy.preferences.danmaku.appSecret == "fixture-secret")
        print("PASS credential opt-in, redacted mirror, denied access, changed origin, legacy restore")
    }

    static func checkCommentInputs(_ dm: DanmakuService, settings: DanmakuSettings, root: URL) async throws {
        var options = settings
        for invalid in ["file:///tmp", "ftp://host", "javascript:alert(1)", "http:///path", "https://", "https://name@host", "https://host?query=1"] {
            options.customApiURL = invalid
            precondition(!options.permitsEndpoint)
        }
        options.customApiURL = ""
        precondition(options.permitsEndpoint && options.needsOfficialCredentials)
        options.customApiURL = "https://media.test/prefix/api/v2/"
        options.appId = "test"
        options.appSecret = "fixture"
        func entry(_ platform: String, _ id: String) -> DanmakuCandidate {
            DanmakuCandidate(id: id, platform: platform, platformLabel: "", title: "", subtitle: "",
                             episodeTitle: nil, episodeNumber: nil, targetId: id, extraId: nil)
        }
        for id in ["", ".", "..", "../../admin?x=1", "bad#x", "a/b", "a\\b", "%2e%2e", "a\nb"] {
            for platform in ["dandanplay", "qq"] {
                do {
                    _ = try await dm.fetchComments(for: entry(platform, id), settings: options)
                    fatalError("invalid identifier accepted")
                } catch let error as URLError { precondition(error.code == .badURL) }
            }
        }
        let signed = try await dm.fetchComments(for: entry("dandanplay", "ep:42"), settings: options)
        precondition(signed.comments.first?.id == "dandanplay:remote:0")
        print("PASS comment endpoint, single path segment and signed encoded path")
        for ext in ["xml", "json"] {
            let file = root.appendingPathComponent("comments." + ext)
            let count = 200_000
            let text: String
            if ext == "xml" {
                text = "<i>" + String(repeating: #"<d p="1,1,25,1">x</d>"#, count: count) + "</i>"
            } else {
                let row = #"{"p":"1,1,1","m":"x"}"#
                text = #"{"comments":["# + String(repeating: row + ",", count: count - 1) + row + "]}"
            }
            try Data(text.utf8).write(to: file)
            let result = try dm.loadLocalResult(url: file)
            precondition(result.budgetReached && !result.incompleteXML && result.comments.count == 150_000)
            precondition(result.coverageText.contains("上限") && result.comments.first?.source == "local")
            print("PASS bounded \(ext) import 200000 -> 150000")
        }
    }

    @MainActor static func main() async throws {
        let fm = FileManager.default
        let root = fm.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try fm.createDirectory(at: root, withIntermediateDirectories: false)
        defer { try? fm.removeItem(at: root) }
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [MockHTTP.self]
        let session = URLSession(configuration: config)
        let api = EmbyClient(session: session, deviceId: "mock")
        let backup = #"{"history":[{"id":"original"}]}"#
        let newer = #"{"schemaVersion":99,"unknown":42}"#
        let scenarios: [(String?, String?, Bool, String?)] = [
            (nil,nil,false,nil), (nil,backup,false,"original"), ("{",backup,false,"original"),
            (#"{"servers":"bad","history":[]}"#,backup,false,"original"),
            (#"{"history":{}}"#,nil,true,nil), ("{","{}",true,nil),
            (newer,backup,true,nil), (backup,newer,true,nil),
            (#"{"history":[42,{"id":"keep"}]}"#,backup,false,"keep"),
            (#"{"preferences":{"themeMode":"unknown"},"history":[{"id":"old"}]}"#,nil,false,"old")
        ]
        for (idx, row) in scenarios.enumerated() {
            let dir = root.appendingPathComponent(String(idx))
            try fm.createDirectory(at: dir, withIntermediateDirectories: false)
            let p = dir.appendingPathComponent("store.json")
            let b = dir.appendingPathComponent("store.backup.json")
            try row.0.map { try Data($0.utf8).write(to: p) }
            try row.1.map { try Data($0.utf8).write(to: b) }
            let store = AppStore(storageDirectory: dir, client: api)
            precondition(store.isStoreWriteBlocked == row.2 && store.history.first?.id == row.3, "store scenario \(idx)")
            try store.flushSavesSync()
            if idx == 9 {
                let names = try fm.contentsOfDirectory(atPath: dir.path)
                precondition(names.contains { $0.hasPrefix("store.partial.") })
            }
            if row.2 {
                let contents = try String(contentsOf: p, encoding: .utf8)
                precondition(contents == row.0)
            } else {
                let result = try JSONDecoder().decode(PersistedStore.self, from: Data(contentsOf: b))
                let attrs = try fm.attributesOfItem(atPath: p.path)
                precondition(result.history.first?.id == row.3 && attrs[.posixPermissions] as? Int == 0o600)
            }
        }
        let incomplete = root.appendingPathComponent("incomplete")
        try fm.createDirectory(at: incomplete, withIntermediateDirectories: true)
        let partialURL = incomplete.appendingPathComponent("store.json")
        let goodURL = incomplete.appendingPathComponent("store.backup.json")
        let partialConfig = Data(#"{"schemaVersion":2,"preferences":{},"history":[]}"#.utf8)
        try partialConfig.write(to: partialURL)
        let blockedStore = AppStore(storageDirectory: incomplete, client: api)
        precondition(blockedStore.isStoreWriteBlocked)
        try blockedStore.flushSavesSync()
        let unchanged = try Data(contentsOf: partialURL)
        precondition(unchanged == partialConfig && !fm.fileExists(atPath: goodURL.path))
        let complete = Data(#"{"schemaVersion":2,"preferences":{},"history":[{"id":"old"}],"servers":[{"baseURL":"https://media.test","userId":"u","accessToken":"fixture"}],"localFavorites":[],"recentSearches":["keep"]}"#.utf8)
        try complete.write(to: goodURL)
        blockedStore.retryLoadStore()
        precondition(!blockedStore.isStoreWriteBlocked && blockedStore.history.isEmpty)
        precondition(blockedStore.servers.count == 1 && blockedStore.recentSearches == ["keep"])
        try blockedStore.flushSavesSync()
        let archived = try fm.contentsOfDirectory(atPath: incomplete.path)
        precondition(archived.contains { $0.hasPrefix("store.last-good.") })
        let restoredBackup = try JSONDecoder().decode(PersistedStore.self, from: Data(contentsOf: goodURL))
        precondition(restoredBackup.history.isEmpty && restoredBackup.servers.count == 1)
        print("PASS missing sections protected, explicit empty history retained")

        let testDir = root.appendingPathComponent("serial")
        let store = AppStore(storageDirectory: testDir, client: api)
        for i in 0..<120 {
            store.recentSearches = ["\(i)"]
            store.saveToDisk(immediate: i % 5 == 0)
        }
        try store.flushSavesSync()
        let restored = AppStore(storageDirectory: testDir, client: api)
        precondition(restored.recentSearches == ["119"])
        let testBackup = testDir.appendingPathComponent("store.backup.json")
        try fm.removeItem(at: testBackup)
        try fm.createDirectory(at: testBackup, withIntermediateDirectories: false)
        do { try store.flushSavesSync(); fatalError("hidden backup error") } catch {}
        print("PASS storage, rollback, permissions, ordered writes, error propagation")

        let a = EmbyServer(name: "a", baseURL: "https://media.test", username: "demo", accessToken: "fake", userId: "u", allowInsecureTLS: true)
        try checkPrivateStore(root.appendingPathComponent("credentials"), server: a, api: api)
        do {
            let dir = root.appendingPathComponent("archive")
            let owner = AppStore(storageDirectory: dir, client: api)
            owner.servers = [a]
            owner.activeServerId = a.id
            let old = try JSONDecoder().decode(WatchHistoryEntry.self, from: Data(#"{"id":"old","itemType":"Episode","serverId":"\#(a.id.uuidString)","positionSeconds":60}"#.utf8))
            let local = try JSONDecoder().decode(WatchHistoryEntry.self, from: Data(#"{"id":"local","itemType":"Local"}"#.utf8))
            owner.history = [old, local]
            precondition(owner.historyEntries(archived: false).count == 2)
            let replacement = EmbyServer(name: "b", baseURL: a.baseURL, username: "b", accessToken: "fixture", userId: "partial")
            owner.addOrUpdateServer(replacement, replacing: a.id)
            try owner.flushSavesSync()
            let reopened = AppStore(storageDirectory: dir, client: api)
            precondition(reopened.historyEntries(archived: true).map(\.id) == ["old"])
            precondition(reopened.historyEntries(archived: false).map(\.id) == ["local"])
            reopened.clearHistory(ids: ["local"])
            try reopened.flushSavesSync()
            precondition(reopened.history.first?.id == "old" && reopened.history.count == 1)
            let saved = try await api.fetchItemDetail(server: a, itemId: "e1")
            reopened.resumeItems = [saved]
            await reopened.refreshHome()
            precondition(reopened.homeError?.contains("继续观看") == true && reopened.homeError?.contains("Movie") == true)
            precondition(reopened.resumeItems.first?.id == saved.id)
            print("PASS account replacement archive, scoped clear and partial home failure")
        }
        do {
            let paged = AppStore(storageDirectory: root.appendingPathComponent("favorites"), client: api)
            var server = a
            server.userId = "paged-user"
            paged.servers = [server]
            paged.activeServerId = server.id
            await paged.refreshFavorites()
            precondition(paged.hasMoreFavorites && paged.favoriteItems.count == 2)
            precondition(paged.favoriteItems.first?.type == "BoxSet")
            await paged.refreshFavorites(more: true)
            precondition(!paged.hasMoreFavorites && paged.favoriteItems.map(\.id) == ["one", "two", "three"])
            let first = try await api.fetchBoxSetPage(server: server, boxSetId: "box", start: 0)
            let more = try await api.fetchBoxSetPage(server: server, boxSetId: "box", start: first.nextOffset)
            precondition(first.hasMore && first.nextOffset == 2 && more.items.first?.id == "three" && !more.hasMore)
            precondition(SearchScope.all.embyItemTypes.contains("Video") && SearchScope.movies.embyItemTypes.contains("Video"))
            print("PASS short favorites and collection pages with server count, video search")
        }
        let item = try await api.fetchItemDetail(server: a, itemId: "a")
        let info = try await api.resolvePlayback(server: a, item: item)
        precondition(info.headers.isEmpty && !info.allowInsecureTLS && info.externalSubtitles.count == 2)
        let subs = info.externalSubtitles
        precondition(subs[0].headers["Authorization"] != nil && subs[0].allowSelfSigned)
        precondition(subs[1].headers.isEmpty && !subs[1].allowSelfSigned)
        var redirect = URLRequest(url: info.streamURL)
        redirect.allHTTPHeaderFields = subs[0].headers
        let policy = OriginPolicy(subs[0].url, allowSelfSigned: true, allowsPublicRedirect: true)
        let clean = policy.redirected(redirect, from: subs[0].url)
        precondition(clean != nil && clean?.value(forHTTPHeaderField: "X-Emby-Token") == nil)
        for id in ["empty","blocked"] {
            let source = try await api.fetchItemDetail(server: a, itemId: id)
            do { _ = try await api.resolvePlayback(server: a, item: source); fatalError("stale source") }
            catch EmbyClientError.noPlayableStream {}
        }
        // Same-origin stream URL: strips default :443, appends api_key in query, and omits Authorization headers
        // so FFmpeg never forwards Emby auth across 302 redirects to S3/OSS/R2/115 (avoids HTTP 400).
        precondition(EmbyServer.normalizeURL("https://media.example.com:443/") == "https://media.example.com")
        precondition(EmbyServer.normalizeURL("http://nas.local:80/") == "http://nas.local")
        precondition(EmbyServer.normalizeURL("https://emby.test:8920/") == "https://emby.test:8920")
        let port443Server = EmbyServer(name: "media-demo", baseURL: "https://media.test:443", username: "demo", accessToken: "fake", userId: "u")
        var prefs = try JSONDecoder().decode(AppPreferences.self, from: Data(#"{"defaultSpeed":1.25}"#.utf8))
        precondition(prefs.rememberSpeed && !prefs.prefetchNextEpisode && !prefs.speedShortcuts && prefs.previousSpeed == 1.25)
        prefs.selectSpeed(prefs.defaultSpeed + 0.1)
        prefs.selectSpeed(1)
        prefs.speedShortcuts = true
        prefs.prefetchNextEpisode = true
        let decodedPrefs = try JSONDecoder().decode(AppPreferences.self, from: JSONEncoder().encode(prefs))
        precondition(decodedPrefs.previousSpeed == 1.35 && decodedPrefs.defaultSpeed == 1 && decodedPrefs == prefs)
        prefs.selectSpeed(8)
        precondition(prefs.defaultSpeed == 4)
        prefs.selectSpeed(0)
        precondition(prefs.defaultSpeed == 0.25)
        let episode = try await api.fetchItemDetail(server: port443Server, itemId: "e1")
        let siblings = try await api.playbackEpisodes(server: port443Server, item: episode)
        precondition(siblings.map(\.id) == ["e1", "e2"])
        print("PASS speed preference migration, bounds and same-season list without SeasonId")
        let sameOriginItem = try await api.fetchItemDetail(server: port443Server, itemId: "sameorigin")
        let sameOriginInfo = try await api.resolvePlayback(server: port443Server, item: sameOriginItem)
        precondition(sameOriginInfo.streamURL.port == nil)
        precondition(sameOriginInfo.streamURL.absoluteString.contains("api_key=fake"))
        precondition(sameOriginInfo.headers.isEmpty && sameOriginInfo.playbackSession.id == "ps1")

        // ErrorCode: 0 + TranscodingUrl fallback
        let zeroErrItem = try await api.fetchItemDetail(server: a, itemId: "zeroerr")
        let transcodeInfo = try await api.resolvePlayback(server: a, item: zeroErrItem)
        precondition(transcodeInfo.streamURL.path == "/videos/zeroerr/master.m3u8")
        let started = transcodeInfo.playbackSession.report(itemId: "a", sourceId: "m", position: 1.25, paused: false)
        let stopped = transcodeInfo.playbackSession.report(itemId: "a", sourceId: "m", position: .nan, paused: nil)
        precondition(started["PlayMethod"] as? String == "Transcode" && started["PositionTicks"] as? Int64 == 12_500_000)
        precondition(stopped["PlaySessionId"] as? String == "transcode-session" && stopped["PositionTicks"] as? Int64 == 0)
        precondition(EmbyPlaybackSession.ticks(.greatestFiniteMagnitude) == .max)
        precondition(EmbyClient.pathSegment("a/b?#") == "a%2Fb%3F%23")
        do {
            let nas = URL(string: "http://192.168.1.25:8096/image?api_key=fixture")!
            let policy = OriginPolicy(nas, allowSelfSigned: false, allowsPublicRedirect: true)
            func redirect(_ target: String) -> URLRequest? {
                var request = URLRequest(url: URL(string: target)!)
                request.setValue("fixture", forHTTPHeaderField: "X-Emby-Token")
                return policy.redirected(request, from: nas)
            }
            let otherPort = redirect("http://192.168.1.25:8097/poster")
            precondition(otherPort != nil && otherPort?.value(forHTTPHeaderField: "X-Emby-Token") == nil)
            precondition(redirect("http://192.168.1.25:8097/poster?token=fixture") == nil)
            precondition(redirect("http://192.168.1.26:8097/poster") == nil)
            precondition(!SystemProxyDetector.isLANHost("10.untrusted.test"))
            precondition(redirect("HTTP://192.168.1.25:8097/poster") != nil)
            for invalid in ["", " ", ".", "...", "[]", "a b", "-", "-invalid"] {
                precondition(!SystemProxyDetector.isLocalOrPrivateHost(invalid))
            }
            for address in ["0.0.0.0", "224.0.0.1", "[::]", "[ff02::1]"] {
                precondition(SystemProxyDetector.isLocalOrPrivateHost(address))
                precondition(!SystemProxyDetector.isLocalOrPrivateHost(address, unicastOnly: true))
            }
            let web = URL(string: "https://media.test/image")!
            let publicPolicy = OriginPolicy(web, allowSelfSigned: false, allowsPublicRedirect: true)
            for host in ["nas", "100.64.0.1", "169.254.1.9", "[fd00::1]", "[fe80::1]", "[::ffff:127.0.0.1]", "[::1]"] {
                precondition(SystemProxyDetector.isLocalOrPrivateHost(host), host)
                let destination = URL(string: "https://\(host)/image")!
                precondition(publicPolicy.redirected(URLRequest(url: destination), from: web) == nil)
                var head = URLRequest(url: destination)
                head.httpMethod = "HEAD"
                precondition(publicPolicy.redirected(head, from: web) == nil)
                let local = URL(string: "http://\(host):8096/image?api_key=fixture")!
                let policy = OriginPolicy(local, allowSelfSigned: false, allowsPublicRedirect: true)
                var get = URLRequest(url: URL(string: "http://\(host):5244/public")!)
                get.setValue("fixture", forHTTPHeaderField: "Authorization")
                let forwarded = policy.redirected(get, from: local)
                precondition(forwarded != nil && forwarded?.value(forHTTPHeaderField: "Authorization") == nil)
                get.url = URL(string: "http://\(host):5244/public?api_key=private")
                precondition(policy.redirected(get, from: local) == nil)
            }
            do {
                var head = URLRequest(url: URL(string: "https://public.test/poster")!)
                head.httpMethod = "HEAD"
                precondition(publicPolicy.redirected(head, from: web)?.httpMethod == "HEAD")
                print("PASS local port redirects and public HEAD method isolation")
            }
            for rule in ["*", ".test", "*.test", "example.test,media.test:443"] {
                precondition(SystemProxyDetector.bypassesProxy(web, exceptions: [rule]))
            }
            precondition(!SystemProxyDetector.bypassesProxy(web, exceptions: ["edia.test", "media.test:8080"]))
            precondition(SystemProxyDetector.bypassesProxy(URL(string: "https://203.0.113.1")!, exceptions: ["203.0.113.0/24"]))
            precondition(SystemProxyDetector.needsHTTPWarning(nas))
            precondition(!SystemProxyDetector.needsHTTPWarning(URL(string:"http://[::1]:8000")))
            print("PASS proxy exceptions, private literals, HTTP consent and redirect boundaries")
            print("PASS session reporting, ticks, path and LAN redirect isolation")
        }
        precondition(!EmbyClient.hasPlaybackInfoError(nil) && !EmbyClient.hasPlaybackInfoError(NSNull()))
        precondition(!EmbyClient.hasPlaybackInfoError(0) && !EmbyClient.hasPlaybackInfoError("0") && !EmbyClient.hasPlaybackInfoError("None"))
        precondition(EmbyClient.hasPlaybackInfoError("NotAllowed") && EmbyClient.hasPlaybackInfoError(403) && EmbyClient.hasPlaybackInfoError(true))

        // OriginPolicy: allow same-host http->https upgrade, block https->http downgrade & cross-origin API redirect
        if let httpOrigin = URL(string: "http://media.test/api"),
           let httpsUpgraded = URL(string: "https://media.test/api"),
           let evilCross = URL(string: "https://evil.test/api") {
            let apiPolicy = OriginPolicy(httpOrigin, allowSelfSigned: false, allowsPublicRedirect: false)
            var upgradeReq = URLRequest(url: httpsUpgraded)
            upgradeReq.setValue("secret", forHTTPHeaderField: "X-Emby-Token")
            let upgraded = apiPolicy.redirected(upgradeReq, from: httpOrigin)
            precondition(upgraded?.value(forHTTPHeaderField: "X-Emby-Token") == "secret")
            precondition(apiPolicy.redirected(URLRequest(url: evilCross), from: httpOrigin) == nil)
            let httpsPolicy = OriginPolicy(httpsUpgraded, allowSelfSigned: false, allowsPublicRedirect: false)
            precondition(httpsPolicy.redirected(URLRequest(url: httpOrigin), from: httpsUpgraded) == nil)
        }
        let launch = AppStore(storageDirectory: root.appendingPathComponent("launch"), client: api)
        launch.servers = [a]
        var reports: [String] = []
        launch.enqueueReport {
            try? await Task.sleep(nanoseconds: 20_000_000)
            reports.append("start")
        }
        launch.enqueueReport { reports.append("progress") }
        launch.enqueueReport { reports.append("stop") }
        await launch.pendingReport?.value
        precondition(reports == ["start","progress","stop"] && launch.pendingReport == nil)
        print("PASS ordered playback report drain")
        let work = Task { await launch.playEmbyItem(item, server: a) }
        try await Task.sleep(nanoseconds: 15_000_000)
        let local = root.appendingPathComponent("local.mp4")
        try Data().write(to: local)
        let second = root.appendingPathComponent("next.mp4")
        try Data().write(to: second)
        let delegate = LuminoAppDelegate()
        delegate.enqueueFiles([local, second, second])
        delegate.store = launch
        precondition(launch.activePlayback?.localPlaylist == [local, second])
        precondition(launch.localRequest([local, second], at: 1)?.streamURL == second)
        await work.value
        precondition(launch.activePlayback?.isLocal == true && !launch.isPreparingPlayback)
        do {
            var editor = a
            editor.backupURLs = ["https://one.test", "https://two.test"]
            editor.activeURLIndex = 2
            func edit(_ base: String, _ backups: [String]) -> EmbyServer? {
                editor.editingWithoutPassword(base: base, login: a.username, name: "edited",
                                              backups: backups, allowSelfSigned: true)
            }
            let kept = edit(a.baseURL + "/", ["https://two.test"])
            precondition(kept?.activeURLIndex == 1 && kept?.accessToken == a.accessToken)
            precondition(edit(a.baseURL, [])?.activeURLIndex == 0 && edit("https://other.test", []) == nil)
            print("PASS cold launch queue, playlist and safe server editing")
        }
        var otherUser = a
        otherUser.userId = "other"
        precondition(!a.hasSameHistoryOwner(as: otherUser))
        otherUser = a
        otherUser.baseURL = "https://another.test"
        precondition(!a.hasSameHistoryOwner(as: otherUser))
        let paged = try await api.fetchEpisodes(server: a, seriesId: "paged", seasonId: nil, lightweight: true)
        precondition(paged.map(\.id) == ["one", "two", "three"])
        let oldPlayback = try await api.resolvePlayback(server: a, item: paged[2])
        precondition(oldPlayback.selectedSource.id == "m")
        print("PASS account isolation, paged seasons and legacy playback fallback")
        let probe = SearchSession()
        probe.scope = .movies
        probe.singleHasMore = true
        probe.lastSearchedTerm = "old"
        probe.query = "new"
        probe.triggerSearch(server: a, immediate: false)
        probe.loadMore(server: a)
        precondition(!probe.isLoadingMore && probe.isSearching)
        probe.clearQuery()
        print("PASS pagination blocked while a new search is debouncing")
        let index = root.appendingPathComponent("images")
        let cache = LuminoImageCache(directory: index, session: session)
        if let url = URL(string: "https://media.test/image") {
            let oversized = await cache.loadImage(url: url.deletingLastPathComponent().appendingPathComponent("large"))
            precondition(oversized == nil)
            let shared = Task { await cache.loadImage(url: url) }
            let remaining = Task { await cache.loadImage(url: url) }
            try await Task.sleep(nanoseconds: 8_000_000)
            shared.cancel()
            let cancelled = await shared.value
            let kept = await remaining.value
            precondition(cancelled == nil && kept != nil)
            await cache.clearDiskCacheAsync()
            let old = Task { await cache.loadImage(url: url) }
            try await Task.sleep(nanoseconds: 12_000_000)
            await cache.clearDiskCacheAsync()
            let new = await cache.loadImage(url: url)
            let stale = await old.value
            precondition(new != nil && stale == nil)
            await cache.clearDiskCacheAsync()
            let files = try fm.contentsOfDirectory(atPath: index.path)
            precondition(files.isEmpty && cache.cachedImage(for: LuminoImageCache.resourceKey(url, headers: [:], insecure: false) + "|960") == nil)
            print("PASS image cancellation, same-key refill and clear")

            let privateURL = URL(string: "https://media.test/image?private")!
            let allowed = ["X-Emby-Token": "fixture-a"]
            let denied = ["X-Emby-Token": "fixture-b"]
            async let firstImage = cache.loadImage(url: privateURL, headers: allowed)
            async let secondImage = cache.loadImage(url: privateURL, headers: denied)
            let pair = await (firstImage, secondImage)
            precondition(pair.0 != nil && pair.1 == nil)
            let ramHit = await cache.loadImage(url: privateURL, headers: denied)
            _ = await cache.diskCacheSizeStringAsync()
            let fresh = LuminoImageCache(directory: index, session: session)
            let diskHit = await fresh.loadImage(url: privateURL, headers: denied)
            let saved = try fm.contentsOfDirectory(atPath: index.path)
            precondition(ramHit == nil && diskHit == nil && saved.count == 1 && !saved[0].contains("fixture"))
            await cache.clearDiskCacheAsync()
            print("PASS artwork account isolation for concurrent requests, memory and disk")

            var owner: EmbyTransport.Route? = EmbyTransport.Route(URLSession(configuration: session.configuration), owned: true)
            weak var retired: EmbyTransport.Route?
            retired = owner
            do {
                let borrower = owner!
                owner = nil
                try await Task.sleep(nanoseconds: 30_000_000)
                let (bytes, _) = try await LimitedTransfer(OriginPolicy(url, allowSelfSigned: false))
                    .fetch(URLRequest(url: url), via: borrower)
                precondition(!bytes.isEmpty)
            }
            precondition(retired == nil)
            print("PASS retired proxy stays usable through queued transfer")
        }
        let first = MediaPage(items: [], rawCount: 24, rawTotal: 100, start: 0, limit: 24)
        let last = MediaPage(items: [], rawCount: 0, rawTotal: 100, start: 60, limit: 60)
        let partial = MediaPage(items: [], rawCount: 24, rawTotal: nil, start: 0, limit: 24)
        precondition(first.hasMore && !first.isLowerBound && first.nextOffset == 24 && first.totalCount == 100)
        precondition(!last.hasMore && partial.isLowerBound && partial.totalCount == 24)
        precondition(WatchHistoryEntry.completed(position: 20, duration: 20))
        precondition(!WatchHistoryEntry.completed(position: 10, duration: 20))
        precondition(!WatchHistoryEntry.completed(position: 5, duration: 0))

        // Date parsing & search client-side sorting regression tests
        precondition(EmbyDateParser.parseTimestamp("1970-01-01T00:00:00Z") == 0)
        precondition(EmbyDateParser.parseTimestamp("1969-12-31T00:00:00Z") == -86_400)
        precondition(EmbyDateParser.parseTimestamp("1997-04-19T00:00:00.0000000Z") == EmbyDateParser.parseTimestamp("1997-04-19T08:00:00+08:00"))
        precondition(EmbyDateParser.parseTimestamp("1997-04-19T00:00:00Z") == EmbyDateParser.parseTimestamp("1997-04-19"))
        precondition(EmbyDateParser.parseTimestamp("0001-01-01T00:00:00.0000000Z") == nil)
        precondition(EmbyDateParser.parseTimestamp("not-a-date") == nil)

        let searchPage = try await api.searchItems(server: a, term: "Fav", includeItemTypes: "Movie")
        precondition(searchPage.items.first?.premiereDate == "2017-04-15T00:00:00.0000000Z")
        precondition(searchPage.items.first?.dateCreated == "2026-01-02T03:04:05.0000000Z")

        func makeMovie(
            id: String,
            name: String,
            year: Int?,
            premiere: String?,
            created: String?,
            rating: Double?
        ) -> EmbyMediaItem {
            EmbyMediaItem(
                id: id,
                serverId: a.id,
                name: name,
                originalTitle: nil,
                type: "Movie",
                overview: nil,
                productionYear: year,
                premiereDate: premiere,
                dateCreated: created,
                communityRating: rating,
                officialRating: nil,
                runTimeTicks: nil,
                genres: [],
                studios: [],
                people: [],
                seriesId: nil,
                seriesName: nil,
                seasonId: nil,
                seasonName: nil,
                parentIndexNumber: nil,
                indexNumber: nil,
                playbackPositionTicks: 0,
                isPlayed: false,
                isFavorite: false,
                primaryImageTag: nil,
                backdropImageTag: nil,
                parentBackdropItemId: nil,
                parentBackdropImageTag: nil,
                mediaSources: [],
                localFilePath: nil
            )
        }

        let sampleMovies = [
            makeMovie(id: "m2017", name: "名侦探柯南：唐红的恋歌", year: 2017, premiere: "2017-04-15T00:00:00.0000000Z", created: "2025-05-01T00:00:00Z", rating: 6.4),
            makeMovie(id: "mNoYear", name: "名侦探柯南：未知年份", year: nil, premiere: "0001-01-01T00:00:00.0000000Z", created: nil, rating: nil),
            makeMovie(id: "m1997b", name: "名侦探柯南：1997秋", year: 1997, premiere: "1997-10-01T00:00:00Z", created: "2025-01-01T00:00:00Z", rating: 7.3),
            makeMovie(id: "m1997a", name: "名侦探柯南：计时引爆摩天楼", year: 1997, premiere: "1997-04-19T00:00:00.0000000Z", created: "2026-03-01T00:00:00Z", rating: 7.3),
            makeMovie(id: "m2000", name: "名侦探柯南", year: 2000, premiere: "2000-04-22T00:00:00Z", created: "2026-02-01T00:00:00Z", rating: 7.4)
        ]
        precondition(SearchSession.sortItems(sampleMovies, by: .yearAsc, term: "名侦探柯南").map(\.id) == ["m1997a", "m1997b", "m2000", "m2017", "mNoYear"])
        precondition(SearchSession.sortItems(sampleMovies, by: .yearDesc, term: "名侦探柯南").map(\.id) == ["m2017", "m2000", "m1997b", "m1997a", "mNoYear"])
        precondition(SearchSession.sortItems(sampleMovies, by: .ratingDesc, term: "名侦探柯南").map(\.id) == ["m2000", "m1997b", "m1997a", "m2017", "mNoYear"])
        precondition(SearchSession.sortItems(sampleMovies, by: .dateCreatedDesc, term: "名侦探柯南").map(\.id) == ["m1997a", "m2000", "m2017", "m1997b", "mNoYear"])
        precondition(SearchSession.sortItems(sampleMovies, by: .relevance, term: "名侦探柯南").first?.id == "m2000")
        let noDates = [
            makeMovie(id: "x1", name: "B", year: 2020, premiere: nil, created: nil, rating: nil),
            makeMovie(id: "x2", name: "A", year: 2020, premiere: nil, created: nil, rating: nil)
        ]
        precondition(SearchSession.sortItems(noDates, by: .dateCreatedDesc, term: "x").map(\.id) == ["x1", "x2"])
        precondition(SearchSession.sortItems(noDates, by: .nameAsc, term: "x").map(\.id) == ["x2", "x1"])

        // Remote stream URL validation, proxy & yt-dlp JSON parsing tests
        let ytURL = try StreamResolver.validateURL("  https://www.youtube.com/watch?v=dQw4w9WgXcQ  ")
        precondition(StreamResolver.shouldPreferYtDlp(url: ytURL) && !StreamResolver.isDefinitelyDirect(url: ytURL))
        let hlsURL = try StreamResolver.validateURL("https://live.example.com/stream/index.m3u8")
        precondition(StreamResolver.isDefinitelyDirect(url: hlsURL) && !StreamResolver.shouldPreferYtDlp(url: hlsURL))
        let rtmpURL = try StreamResolver.validateURL("rtmp://live.example.com/app/key")
        precondition(StreamResolver.isDefinitelyDirect(url: rtmpURL))
        for bad in ["", "file:///etc/passwd", "javascript:alert(1)", "https://a.com/x\ny", "--exec=whoami"] {
            do { _ = try StreamResolver.validateURL(bad); fatalError("accepted invalid URL: \(bad)") }
            catch StreamResolverError.invalidURL {}
        }
        precondition(SystemProxyDetector.isLocalOrPrivateHost("192.168.1.10"))
        precondition(SystemProxyDetector.isLocalOrPrivateHost("localhost"))
        precondition(!SystemProxyDetector.isLocalOrPrivateHost("www.youtube.com"))
        precondition(SystemProxyDetector.mpvCompatibleHTTPProxy("http://127.0.0.1:7890") == "http://127.0.0.1:7890")
        precondition(SystemProxyDetector.mpvCompatibleHTTPProxy("socks5://127.0.0.1:7891") == nil)

        // A local stub verifies the real Process and Pipe paths without network access.
        do {
            let fixture = root.appendingPathComponent("resolver")
            try """
            #!/bin/sh
            test "$1" = "--ignore-config" && test "$2" = "--no-exec" || exit 1
            test -z "$HTTP_PROXY$HTTPS_PROXY$ALL_PROXY$http_proxy$https_proxy$all_proxy" || exit 2
            case "$*" in
              *large-out*) exec /usr/bin/head -c 16777217 /dev/zero ;;
              *large-err*) exec /usr/bin/head -c 524289 /dev/zero >&2 ;;
              *) printf '%s' '{"title":"ok"}' ;;
            esac
            """.write(to: fixture, atomically: true, encoding: .utf8)
            try fm.setAttributes([.posixPermissions: 0o700], ofItemAtPath: fixture.path)
            for name in ["ok", "large-err", "large-out"] {
                do {
                    let output = try await StreamResolver.runYtDlp(executablePath: fixture.path,
                        url: URL(string: "https://media.test/\(name)")!, quality: .best,
                        proxy: nil, referer: nil, userAgent: nil)
                    precondition(name == "ok" && String(decoding: output, as: UTF8.self).contains("ok"))
                } catch StreamResolverError.ytDlpFailed(let message) {
                    precondition(name != "ok" && message.contains("过大"))
                }
            }
            print("PASS isolated resolver arguments and bounded stdout/stderr")
        }
        let dashJSON = #"""
        {
          "title": "MrBeast 1080P Test",
          "duration": 912,
          "is_live": false,
          "requested_formats": [
            {
              "url": "https://rr1.googlevideo.com/videoplayback?id=v1",
              "vcodec": "vp9",
              "acodec": "none",
              "http_headers": {"User-Agent": "TestUA", "Accept-Encoding": "gzip", "Cookie": "fixture", "Authorization": "fixture"}
            },
            {
              "url": "https://rr1.googlevideo.com/videoplayback?id=a1",
              "vcodec": "none",
              "acodec": "opus",
              "http_headers": {"User-Agent": "TestUA"}
            }
          ],
          "subtitles": {
            "zh-Hans": [{"ext": "vtt", "url": "https://www.youtube.com/api/timedtext?lang=zh-Hans", "name": "中文（简体）"}],
            "en": [{"ext": "vtt", "url": "https://www.youtube.com/api/timedtext?lang=en", "name": "English"}]
          }
        }
        """#
        for fixture in [#"{"url":"file:///tmp/video"}"#, #"{"url":"edl://stream"}"#,
                        #"{"requested_formats":[{"url":"https://media.test/v","vcodec":"h264"},{"url":"file:///tmp/audio","vcodec":"none","acodec":"aac"}]}"#] {
            let parsed = try? StreamResolver.parseYtDlpJSON(data: Data(fixture.utf8), sourceURL: ytURL, mpvProxy: nil)
            precondition(parsed == nil)
        }
        let parsedDash = try StreamResolver.parseYtDlpJSON(
            data: Data(dashJSON.utf8),
            sourceURL: ytURL,
            mpvProxy: "http://127.0.0.1:7890",
            overrideUserAgent: "CustomUA\r\nInjected: bad"
        )
        precondition(parsedDash.title == "MrBeast 1080P Test")
        precondition(parsedDash.streamURL.absoluteString.contains("id=v1"))
        precondition(parsedDash.externalAudioURL?.absoluteString.contains("id=a1") == true)
        precondition(parsedDash.headers["User-Agent"] == "CustomUAInjected: bad" && parsedDash.headers.keys.filter { $0.lowercased() == "user-agent" }.count == 1)
        precondition(parsedDash.headers["Accept-Encoding"] == nil)
        precondition(parsedDash.headers["Cookie"] == nil && parsedDash.headers["Authorization"] == nil)
        precondition(!parsedDash.isLive && parsedDash.duration == 912)
        precondition(parsedDash.externalSubtitles.count == 2 && parsedDash.externalSubtitles.first?.fileExtension == "vtt")
        let bypassCDN = SystemProxyDetector.bypassesProxy(parsedDash.streamURL)
        precondition(parsedDash.httpProxy == (bypassCDN ? nil : "http://127.0.0.1:7890"))
        precondition(StreamResolver.extractShareURL(from: "【野兽先生】 https://b23.tv/abc123 很好看") == "https://b23.tv/abc123")
        precondition(StreamResolver.extractShareURL(from: "file:///etc/passwd") == nil)

        let liveJSON = #"{"title":"Live Stream","is_live":true,"url":"https://live.example.com/a.m3u8"}"#
        let parsedLive = try StreamResolver.parseYtDlpJSON(data: Data(liveJSON.utf8), sourceURL: hlsURL, mpvProxy: nil)
        precondition(parsedLive.isLive && parsedLive.duration == 0 && parsedLive.externalAudioURL == nil)

        // YouTube HLS manifest audio (vcodec="none", acodec=null) must not drop externalAudioURL
        precondition(StreamResolver.isYouTubeURL(ytURL) && !StreamResolver.isYouTubeURL(hlsURL))
        precondition(StreamQualityPreference.best.ytdlpFormatSelector(preferHLS: true).contains("protocol^=m3u8"))
        let hlsDashJSON = #"""
        {
          "title": "MrBeast HLS Test",
          "duration": 1541,
          "is_live": false,
          "requested_formats": [
            {"url": "https://manifest.googlevideo.com/v/index.m3u8", "vcodec": "vp09.00.40.08", "acodec": "none", "height": 1080},
            {"url": "https://manifest.googlevideo.com/a/index.m3u8", "vcodec": "none", "acodec": null}
          ]
        }
        """#
        let parsedHLS = try StreamResolver.parseYtDlpJSON(data: Data(hlsDashJSON.utf8), sourceURL: ytURL, mpvProxy: "http://127.0.0.1:7890")
        precondition(parsedHLS.streamURL.absoluteString.contains("/v/index.m3u8"))
        precondition(parsedHLS.externalAudioURL?.absoluteString.contains("/a/index.m3u8") == true)

        // Diagnostic logger sanitization & Emby proxy mutual-exclusion preference tests
        let redacted = PlaybackLogger.sanitize("https://emby.test/Videos/1/stream?api_key=SECRET123&sig=ABC Authorization: MediaBrowser Token=XYZ")
        precondition(!redacted.contains("SECRET123") && !redacted.contains("ABC") && !redacted.contains("XYZ"))
        precondition(PlaybackLogger.friendlyHint(for: "ffmpeg: https: HTTP error 400 Bad Request")?.contains("400") == true)
        precondition(PlaybackLogger.friendlyHint(for: "https: HTTP error 403 Forbidden")?.contains("403") == true)
        precondition(PlaybackLogger.friendlyHint(for: "tcp: Operation timed out")?.contains("超时") == true)

        // DanmakuSmoothClock PLL test: strictly monotonic 60Hz output despite 0.18s jittery mpv samples & HUD redraws
        var dmClock = DanmakuSmoothClock()
        let baseWall: Double = 1000.0
        dmClock.sync(mediaTime: 10.0, isPlaying: true, isBuffering: false, speed: 1.0, wallTime: baseWall)
        var prevSample = dmClock.sample(at: baseWall)
        var lastMpvTime = 10.0
        for frame in 1...120 {
            let wall = baseWall + Double(frame) / 60.0
            if frame % 11 == 0 {
                // Simulated 0.183s quantized mpv.timePos with alternating +/-14ms jitter
                let jitter = (frame % 22 == 0) ? 0.014 : -0.014
                lastMpvTime = 10.0 + Double(frame) / 60.0 + jitter
                dmClock.sync(mediaTime: lastMpvTime, isPlaying: true, isBuffering: false, speed: 1.0, wallTime: wall)
            } else if frame % 5 == 0 {
                // Simulated unrelated SwiftUI update with unchanged mediaTime (e.g. HUD visibility change)
                dmClock.sync(mediaTime: lastMpvTime, isPlaying: true, isBuffering: false, speed: 1.0, wallTime: wall)
            }
            let cur = dmClock.sample(at: wall)
            let step = cur - prevSample
            precondition(step > 0.014 && step < 0.0195, "non-smooth danmaku frame step \(step) at frame \(frame)")
            let trueTime = 10.0 + Double(frame) / 60.0
            precondition(abs(cur - trueTime) < 0.035, "danmaku clock drift too large: \(cur - trueTime)")
            prevSample = cur
        }
        // Seek snaps immediately; pause freezes cleanly
        dmClock.sync(mediaTime: 45.0, isPlaying: true, isBuffering: false, speed: 1.0, wallTime: baseWall + 2.5)
        precondition(abs(dmClock.sample(at: baseWall + 2.5) - 45.0) < 0.001)
        dmClock.sync(mediaTime: 45.0, isPlaying: false, isBuffering: false, speed: 1.0, wallTime: baseWall + 2.6)
        precondition(abs(dmClock.sample(at: baseWall + 5.0) - 45.0) < 0.001)

        let defaultPrefs = AppPreferences()
        precondition(!defaultPrefs.embyUseSystemProxy && !defaultPrefs.embyAutoFallbackToSystemProxy)
        precondition(defaultPrefs.enableHDRNativeOutput)
        let hdrDisabledPrefs = try JSONDecoder().decode(
            AppPreferences.self,
            from: Data(#"{"enableHDRNativeOutput":false}"#.utf8)
        )
        precondition(!hdrDisabledPrefs.enableHDRNativeOutput)
        let legacyMissingHDRPrefs = try JSONDecoder().decode(
            AppPreferences.self,
            from: Data(#"{"hardwareDecoding":true}"#.utf8)
        )
        precondition(legacyMissingHDRPrefs.enableHDRNativeOutput)
        let corruptHDRPrefs = try JSONDecoder().decode(
            AppPreferences.self,
            from: Data(#"{"enableHDRNativeOutput":"invalid"}"#.utf8)
        )
        precondition(corruptHDRPrefs.enableHDRNativeOutput)
        let conflictingPrefs = try JSONDecoder().decode(
            AppPreferences.self,
            from: Data(#"{"embyUseSystemProxy":true,"embyAutoFallbackToSystemProxy":true}"#.utf8)
        )
        precondition(conflictingPrefs.embyUseSystemProxy && !conflictingPrefs.embyAutoFallbackToSystemProxy)
        let fallbackOnlyPrefs = try JSONDecoder().decode(
            AppPreferences.self,
            from: Data(#"{"embyUseSystemProxy":false,"embyAutoFallbackToSystemProxy":true}"#.utf8)
        )
        precondition(!fallbackOnlyPrefs.embyUseSystemProxy && fallbackOnlyPrefs.embyAutoFallbackToSystemProxy)

        precondition(Anime4KManager.shaderChain(mode: .realVideo, videoHeight: 1080).count == 1)
        precondition(Anime4KManager.shaderChain(mode: .realVideo, videoHeight: 2160).isEmpty)
        precondition(Anime4KManager.shaderChain(mode: .realVideo, videoWidth: 3840, videoHeight: 1600).isEmpty)
        precondition(Anime4KManager.shaderChain(mode: .quality, videoWidth: 3840, videoHeight: 1600).count == 1)

        // EpisodeNavigator chunking, reverse ordering & jump/search tests (e.g. 1282-episode Conan)
        func makeEp(_ num: Int, title: String? = nil) -> EmbyMediaItem {
            EmbyMediaItem(
                id: "ep-\(num)", serverId: a.id, name: title ?? "第\(num)集", originalTitle: nil,
                type: "Episode", overview: nil, productionYear: nil, premiereDate: nil, dateCreated: nil,
                communityRating: nil, officialRating: nil, runTimeTicks: nil, genres: [], studios: [],
                people: [], seriesId: "s1", seriesName: "柯南", seasonId: "sea1", seasonName: "第1季",
                parentIndexNumber: 1, indexNumber: num, playbackPositionTicks: 0, isPlayed: false,
                isFavorite: false, primaryImageTag: nil, backdropImageTag: nil, parentBackdropItemId: nil,
                parentBackdropImageTag: nil, mediaSources: [], localFilePath: nil
            )
        }
        let shortSeries = (1...24).map { makeEp($0) }
        precondition(EpisodeNavigator.chunks(for: shortSeries).isEmpty)
        var longSeries = (1...1282).map { makeEp($0, title: $0 == 345 ? "与黑衣组织直面对决" : nil) }
        longSeries.insert(makeEp(0, title: "特别篇"), at: 0)
        let conanOnly = Array(longSeries.dropFirst()) // 1...1282
        let fwdChunks = EpisodeNavigator.chunks(for: conanOnly)
        precondition(fwdChunks.count == 13 && fwdChunks.first?.label == "1–100" && fwdChunks.last?.label == "1201–1282")
        precondition(EpisodeNavigator.chunkIndex(containingEpisodeId: "ep-1270", in: fwdChunks, orderedEpisodes: conanOnly) == 12)
        let revEpisodes = EpisodeNavigator.ordered(conanOnly, reversed: true)
        let revChunks = EpisodeNavigator.chunks(for: revEpisodes)
        precondition(revChunks.count == 13 && revChunks.first?.label == "1282–1183" && revChunks.last?.label == "82–1")
        precondition(EpisodeNavigator.chunkIndex(containingEpisodeId: "ep-1282", in: revChunks, orderedEpisodes: revEpisodes) == 0)
        precondition(EpisodeNavigator.filter(conanOnly, query: "1200").matches.first?.indexNumber == 1200)
        precondition(EpisodeNavigator.filter(conanOnly, query: "第1282集").matches.first?.indexNumber == 1282)
        precondition(EpisodeNavigator.filter(conanOnly, query: "黑衣组织").matches.first?.indexNumber == 345)
        precondition(EpisodeNavigator.filter(longSeries, query: "E0").matches.first?.indexNumber == 0)

        // HistoryView static relative time formatting tests (replaces live 1s SwiftUI timers)
        let refNow = Date(timeIntervalSince1970: 1_797_740_000) // fixed reference timestamp
        precondition(HistoryView.formatRelativeTime(refNow.addingTimeInterval(-20), relativeTo: refNow) == "刚刚")
        precondition(HistoryView.formatRelativeTime(refNow.addingTimeInterval(-15 * 60), relativeTo: refNow) == "15 分钟前")
        precondition(HistoryView.formatRelativeTime(refNow.addingTimeInterval(-3 * 3600), relativeTo: refNow) == "3 小时前")
        precondition(HistoryView.formatRelativeTime(refNow.addingTimeInterval(-4 * 86_400), relativeTo: refNow) == "4 天前")
        precondition(HistoryView.formatRelativeTime(refNow.addingTimeInterval(-400 * 86_400), relativeTo: refNow).count == 10)

        print("PASS playback selection, scoped auth, late network completion, pagination, short videos, search sorting, stream resolver")

        let dm = DanmakuService(session: session)
        var settings = DanmakuSettings()
        let blocked = await dm.searchCandidates(keyword: "A", episodeNumber: 12, settings: settings)
        precondition(blocked.candidates.isEmpty && !blocked.warnings.isEmpty)
        settings.customApiURL = "http://nas/api/v2"
        precondition(!settings.permitsEndpoint)
        settings.confirmedHTTPHost = settings.httpHost
        precondition(settings.permitsEndpoint)
        settings.customApiURL = "http://nas:8080/api/v2"
        precondition(!settings.permitsEndpoint)
        settings.customApiURL = "https://api.dandanplay.net"
        settings.onlineMatching = true
        settings.sourceMode = .dandanplay
        precondition(settings.needsOfficialCredentials)
        settings.customApiURL = "https://media.test"
        let result = await dm.searchCandidates(keyword: "A", episodeNumber: 12, settings: settings)
        precondition(result.candidates.count == 2 && result.candidates.allSatisfy { !$0.isAutoLoadEligible(forTargetEpisode: 12) })
        try await checkCommentInputs(dm, settings: settings, root: root)
        let ep = DanmakuService.extractSeasonAndEpisode(from: "Anime_S02E08_1080p")
        precondition(ep.season == 2 && ep.episode == 8)
        for (name, episode, title) in [
            ("[Group] Show - 08 (1080p) [E482].mkv", 8, "Show"),
            ("[字幕组][某部番剧][08][1080p][JPSC].mkv", 8, "某部番剧"),
            ("[Group] Title [07][HEVC-10bit 1080p].mkv", 7, "Title"),
            ("[Group] Name - 12v2 [1080P][Baha].mp4", 12, "Name"),
            ("Title EP21.mp4", 21, "Title"),
            ("[组][葬送的芙莉莲][第01话][1080p].mkv", 1, "葬送的芙莉莲"),
            ("【组】【番剧】第01话【1080p】.mkv", 1, "番剧"),
            ("[Group][Title][S02E03][1080p].mkv", 3, "Title"),
            ("[Group][Title][E03][1080p].mkv", 3, "Title"),
            ("Title EP03v2.mkv", 3, "Title"),
            ("Title Season 2 Episode 3.mkv", 3, "Title"),
            ("Title 2x03.mkv", 3, "Title"),
            ("动画 第2季 第3集.mkv", 3, "动画"),
            ("Show_S02E03_720p.mkv", 3, "Show"),
            ("第04集 中文剧.mkv", 4, "中文剧"),
            ("动画 第 5 话.mkv", 5, "动画"),
            ("[Group] Title - 05 [WebRip 1080p].mkv", 5, "Title"),
            ("[字幕组] 番剧 - 12 [1080P][Baha].mp4", 12, "番剧"),
            ("Title E8.mp4", 8, "Title"),
            ("[Group] Another - 102 [E012].mkv", 102, "Another")
        ] {
            precondition(DanmakuService.extractSeasonAndEpisode(from: name).episode == episode, name)
            precondition(DanmakuService.cleanTitleForSearch(name) == title, name)
        }
        let releases: [(String, Int?, String)] = [
            ("[LoliHouse][你的名字][1080p][HEVC].mkv", nil, "你的名字"),
            ("【喵萌奶茶屋】【铃芽之旅】【BDRip 1080p】.mkv", nil, "铃芽之旅"),
            ("[Group][某番剧][OVA][1080p].mkv", nil, "某番剧"),
            ("[Group][某番剧][SP01][1080p].mkv", nil, "某番剧"),
            ("名侦探柯南 第1100集.mp4", 1100, "名侦探柯南"),
            ("[Group][海贼王][1050][1080p].mkv", 1050, "海贼王"),
            ("[Group] 海贼王 - 1050 [1080p].mkv", 1050, "海贼王"),
            ("Dune.Part.Two.2024.2160p.WEB-DL.H265.AAC-GROUP.mkv", nil, "Dune Part Two"),
            ("Oppenheimer.2023.2160p.UHD.BluRay.REMUX.HEVC.DTS-HD.MA.5.1-FGT.mkv", nil, "Oppenheimer"),
            ("Show.S02E03.1080p.WEB-DL.H.265.AAC-ADWeb.mkv", 3, "Show"),
            ("Show.S02.1080p.BluRay.x264-GROUP.mkv", nil, "Show"),
            ("Blade.Runner.2049.2017.2160p.BluRay.x265-GROUP.mkv", nil, "Blade Runner 2049"),
            ("1917.2019.1080p.WEB-DL.H264.AAC-FGT.mkv", nil, "1917"),
            ("Movie [2024][1080p].mkv", nil, "Movie"),
            ("Movie - 2024 [1080p].mkv", nil, "Movie"),
            ("Blade.Runner.2049.2160p.BluRay.mkv", nil, "Blade Runner 2049"),
            ("[Group][海贼王][1080][1080p].mkv", 1080, "海贼王"),
            ("动画 第2024集.mp4", 2024, "动画"),
            ("[组][动画][1050][1080p].mkv", 1050, "动画")
        ]
        for (name, number, title) in releases {
            let actual = DanmakuService.cleanTitleForSearch(name)
            precondition(actual == title, "\(name) -> \(actual)")
            precondition(DanmakuService.extractSeasonAndEpisode(from: name).episode == number, name)
        }
        precondition(DanmakuService.extractSeasonAndEpisode(from: "Movie (2024) [E012].mkv").episode == nil)
        precondition(DanmakuService.extractSeasonAndEpisode(from: "Film (2025) [2160p].mp4").episode == nil)
        precondition(DanmakuService.extractSeasonAndEpisode(from: "Show 2x03").season == 2)
        precondition(DanmakuService.extractSeasonAndEpisode(from: "Movie 1920x1080").episode == nil)
        precondition(DanmakuService.cleanTitleForSearch("Title.2024.1080p.WEB-DL.x265-GROUP.mkv") == "Title")
        let packed = Data([171, 168, 24, 217, 0, 0])
        precondition(dm.streamInflate(packed, limit: 256) == Data(repeating: 120, count: 256))
        precondition(dm.streamInflate(packed, limit: 255) == nil)
        let slow = DanmakuComment(id: "test", time: 0, mode: .scroll, colorHex: 0,
                                  text: String(repeating: "a", count: 32) + "!", source: "test")
        precondition(DanmakuOverlayView.runFilterStage(comments: [slow], keywords: [], regexPatterns: ["^(a+)+$", "!$"]).isEmpty)
        print("PASS release titles, bounded deflate and regex fallback")
        for vid in ["error","partial"] {
            let target = DanmakuCandidate(id: vid, platform: "qq", platformLabel: "", title: "", subtitle: "", episodeTitle: nil, episodeNumber: nil, targetId: vid, extraId: nil)
            do {
                let r = try await dm.fetchComments(for: target, settings: settings)
                precondition(vid == "partial" && r.comments.count == 1 && r.missingSegments == 1)
            } catch { precondition(vid == "error") }
        }
        for mode in [DanmakuMode.top, .bottom, .scroll] {
            let input = (0..<7).map { DanmakuComment(id: String($0), time: 5, mode: mode, colorHex: 0, text: String($0), source: "test") }
            let filtered = DanmakuOverlayView.runFilterStage(comments: input, keywords: ["1"], regexPatterns: [])
            precondition(filtered.count == 6)
            let layout = DanmakuOverlayView.runLayoutStage(filtered: filtered, canvasSize: CGSize(width: 1280, height: 720), fontSize: 22, scrollDur: 9, areaRatio: 0.25)
            precondition(layout.items.count == 5 && Set(layout.items.map(\.lane)).count == 5)
        }
        let mixed = [DanmakuMode.scroll, .top, .bottom].enumerated().map { index, mode in
            DanmakuComment(id: String(index), time: 3 + Double(index), mode: mode, colorHex: 0, text: "test", source: "test")
        }
        let inputs = DanmakuOverlayView.runFilterStage(comments: mixed, keywords: [], regexPatterns: [])
        let full = DanmakuOverlayView.runLayoutStage(filtered: inputs, canvasSize: CGSize(width: 800, height: 300), fontSize: 22, scrollDur: 9, areaRatio: 1)
        precondition(full.items.count == 3 && full.items[0].lane != full.items[1].lane)
        for hud in [true, false] {
            let bottom = DanmakuOverlayView.bottomRow(300, 22 * 1.32, hud) - full.items[2].lane
            precondition(!full.items.prefix(2).contains { $0.lane == bottom })
        }
        let top = DanmakuOverlayView.runLayoutStage(filtered: inputs, canvasSize: CGSize(width: 800, height: 300), fontSize: 22, scrollDur: 9, areaRatio: 1, modes: (false, true, false))
        precondition(top.items.count == 1 && top.items[0].lane == 0)
        var tiny = DanmakuService.CommentBudget(remainingRows: 1, remainingBytes: 1)
        precondition(!tiny.accept(mixed[0]))
        var budget = DanmakuService.CommentBudget(remainingRows: 1, remainingBytes: 128)
        precondition(budget.accept(mixed[0]) && !budget.accept(mixed[1]))
        print("PASS mixed danmaku lanes, filters, privacy gating and aggregate budget")
        print("PASS episode matching, failed segments, blacklist and lane saturation")

        try await DanmakuRegression.run()
        precondition(!MPVController.isNaturalEnd(position: 1.917, duration: 30, live: false))
        precondition(MPVController.isNaturalEnd(position: 29.85, duration: 30, live: false))
        precondition(!MPVController.isNaturalEnd(position: 20, duration: 0, live: true))
        precondition(PlaybackLogger.friendlyHint(for: "Seek failed (to 1234030, size 6614507)") == nil)
        for input in ["proxy=http://user:secret@localhost:8000", "Authorization: MediaBrowser Client=app, Token=secret",
                      "Cookie: a=1; b=secret", "https://server/secret?x=1"] {
            precondition(!PlaybackLogger.sanitize(input).contains("secret"))
        }
        let reportKey = UUID()
        launch.enqueueProgress(id: reportKey) { reports.append("stale") }
        launch.enqueueProgress(id: reportKey) { reports.append("latest") }
        await launch.pendingReport?.value
        precondition(reports.last == "latest" && !reports.contains("stale"))
        launch.enqueueProgress(id: reportKey) { reports.append("superseded") }
        launch.discardProgress(id: reportKey)
        await launch.pendingReport?.value
        precondition(reports.last == "latest")
        print("PASS EOF protection, diagnostic redaction and progress coalescing")

        let testMedia = root.appendingPathComponent("silence.wav")
        var wave = Data("RIFF".utf8)
        func append<T: FixedWidthInteger>(_ number: T) {
            withUnsafeBytes(of: number.littleEndian) { wave.append(contentsOf: $0) }
        }
        append(UInt32(36 + 8000))
        wave.append(Data("WAVEfmt ".utf8))
        append(UInt32(16))
        append(UInt16(1))
        append(UInt16(1))
        append(UInt32(8000))
        append(UInt32(16000))
        append(UInt16(2))
        append(UInt16(16))
        wave.append(Data("data".utf8))
        append(UInt32(8000))
        wave.append(Data(count: 8000))
        try wave.write(to: testMedia)
        let mpv = MPVController()
        var loaded: [UInt64] = []
        var finished: [UInt64] = []
        mpv.onFileLoaded = { loaded.append($0) }
        mpv.onEOFReached = { finished.append($0) }
        for _ in 0..<8 {
            mpv.load(url: root.appendingPathComponent("missing.mp4"))
            try await Task.sleep(nanoseconds: 500_000)
        }
        let latest = mpv.load(url: testMedia)
        for _ in 0..<100 where finished.isEmpty { try await Task.sleep(nanoseconds: 40_000_000) }
        print("mpv session", latest, "loaded", loaded, "EOF", finished, "error", mpv.errorMessage ?? "none")
        guard loaded == [latest] && finished == [latest] && mpv.errorMessage == nil else { exit(1) }
        var sawReplay = false
        mpv.onPlaybackRestart = { id, _ in if id == latest { sawReplay = true } }
        print("at EOF", mpv.isAtEOF, mpv.isPaused, mpv.timePos)
        mpv.togglePlayPause()
        for _ in 0..<60 where finished.count < 2 { try await Task.sleep(nanoseconds: 40_000_000) }
        print("mpv replay", sawReplay, finished, mpv.isAtEOF, mpv.isPaused, mpv.timePos)
        guard sawReplay, finished == [latest, latest] else { exit(2) }
        let extAudioSession = mpv.load(url: testMedia, externalAudioURL: testMedia, headers: ["User-Agent": "LuminoTest", "Referer": "https://example.com/"], volume: 65, speed: 1.5)
        for _ in 0..<100 where !finished.contains(extAudioSession) { try await Task.sleep(nanoseconds: 40_000_000) }
        guard loaded.contains(extAudioSession), finished.contains(extAudioSession), mpv.errorMessage == nil else { exit(3) }
        guard abs(mpv.volume - 65) < 0.5 && abs(mpv.speed - 1.5) < 0.05 else {
            print("volume/speed mismatch:", mpv.volume, mpv.speed)
            exit(4)
        }
        // Clearing externalAudioURL back to nil must not trigger libmpv "Cannot open file ''" errors
        let clearedAudioSession = mpv.load(url: testMedia, externalAudioURL: nil, headers: [:])
        for _ in 0..<100 where !finished.contains(clearedAudioSession) { try await Task.sleep(nanoseconds: 40_000_000) }
        guard loaded.contains(clearedAudioSession), finished.contains(clearedAudioSession),
              mpv.errorMessage == nil, mpv.errorDetail == nil else {
            print("cleared audio error:", mpv.errorMessage ?? "none", mpv.errorDetail ?? "none")
            exit(5)
        }
        // Round 21 (v1.7.1) audit regression tests:
        // 1. Non-canonical IPv4 literals (shortened/hex/octal) must be classified as loopback/private
        for sneaky in ["127.1", "0x7f.0.0.1", "0177.0.0.1", "2130706433", "169.254.43518", "10.1", "192.168.1"] {
            precondition(SystemProxyDetector.isLocalOrPrivateHost(sneaky), "missed private literal: \(sneaky)")
        }
        precondition(SystemProxyDetector.isLoopback("127.1") && SystemProxyDetector.isLoopback("0177.0.0.1"))
        precondition(!SystemProxyDetector.isLocalOrPrivateHost("8.8.8.8") && !SystemProxyDetector.isLocalOrPrivateHost("example.com"))
        // 2. Public -> private SSRF target guard on yt-dlp extracted stream/audio/subtitle URLs
        let ssrfStreamJSON = #"{"title":"SSRF","url":"http://127.0.0.1:8080/secret.mp4"}"#
        let ssrfCaught: Bool = {
            do {
                _ = try StreamResolver.parseYtDlpJSON(data: Data(ssrfStreamJSON.utf8), sourceURL: ytURL, mpvProxy: nil)
                return false
            } catch { return true }
        }()
        precondition(ssrfCaught, "public yt-dlp JSON must reject loopback media URL")
        let ssrfSubJSON = #"""
        {
          "title": "Public With Private Sub",
          "url": "https://cdn.example.com/v.mp4",
          "subtitles": {
            "zh-hans": [{"ext": "vtt", "url": "http://169.254.169.254/latest/meta-data"}]
          }
        }
        """#
        let parsedSafeSub = try StreamResolver.parseYtDlpJSON(data: Data(ssrfSubJSON.utf8), sourceURL: ytURL, mpvProxy: nil)
        precondition(parsedSafeSub.externalSubtitles.isEmpty, "private subtitle URL from public page must be dropped")
        // 3. Proxy validation rejects control chars and accepts bracketed IPv6
        precondition(SystemProxyDetector.mpvCompatibleHTTPProxy("http://[::1]:7890") == "http://[::1]:7890")
        precondition(SystemProxyDetector.mpvCompatibleHTTPProxy("http://127.0.0.1:7890\r\nEvil: 1") == nil)
        // 4. Empty sensitive query param on origin must not over-block redirects with valueless params
        let emptySecretOrigin = URL(string: "https://cdn.example.com/v?api_key=")!
        let redirectTarget = URL(string: "https://other.example.com/file?download")!
        let emptySecretPolicy = OriginPolicy(emptySecretOrigin, allowSelfSigned: false, allowsPublicRedirect: true)
        precondition(emptySecretPolicy.redirected(URLRequest(url: redirectTarget), from: emptySecretOrigin) != nil)
        // 5. Emby imageURL omits ?api_key= (auth is sent via imageAuthHeaders)
        let imgSrv = EmbyServer(name: "ImgTest", baseURL: "https://emby.example.com", username: "u", accessToken: "SECRET_TOK", userId: "u1", serverId: "s1")
        if let imgURL = EmbyClient.shared.imageURL(server: imgSrv, itemId: "item1", kind: .primary) {
            precondition(!imgURL.absoluteString.contains("SECRET_TOK") && !imgURL.absoluteString.contains("api_key"))
        }
        // 6. Bilibili WBI RFC 3986 encoding handles ':', '/', ';', '+', ','
        let wbiQuery = DanmakuService.buildSignedWBIQuery(
            ["keyword": "Re:Zero Fate/stay;Gate+1,2", "page": "1", "search_type": "media_bangumi"],
            mixinKey: "0123456789abcdef0123456789abcdef",
            timestamp: 1700000000
        )
        precondition(wbiQuery.contains("Re%3AZero%20Fate%2Fstay%3BGate%2B1%2C2") && wbiQuery.contains("&w_rid="))
        // 7. Dandanplay JSON skips malformed/null rows instead of aborting entire import
        let mixedDandanURL = root.appendingPathComponent("mixed_dandan.json")
        try Data(#"{"comments":[null,42,"bad",{"p":"12.5,1,16777215","m":"valid row","cid":7}]}"#.utf8).write(to: mixedDandanURL)
        let mixedDandan = try DanmakuService.shared.loadLocalResult(url: mixedDandanURL)
        precondition(mixedDandan.comments.count == 1 && mixedDandan.comments[0].text == "valid row")
        // 8. Subtitle score uses token boundaries so English "Description"/"Dutch"/"Bengali" don't spoof Chinese/English
        let descTrack = MPVTrack(id: 1, type: "sub", title: "English Audio Description", lang: "en", codec: "srt", isSelected: false, isDefault: false, isExternal: false)
        let dutchTrack = MPVTrack(id: 2, type: "sub", title: "Dutch", lang: "nl", codec: "srt", isSelected: false, isDefault: false, isExternal: false)
        let bengaliTrack = MPVTrack(id: 3, type: "sub", title: "Bengali", lang: "bn", codec: "srt", isSelected: false, isDefault: false, isExternal: false)
        let scTrack = MPVTrack(id: 4, type: "sub", title: "简中 [SC]", lang: "zh", codec: "ass", isSelected: false, isDefault: false, isExternal: false)
        precondition(MPVController.subtitleScore(descTrack, preference: .simplifiedChinese) < 50)
        precondition(MPVController.subtitleScore(dutchTrack, preference: .traditionalChinese) < 50)
        precondition(MPVController.subtitleScore(bengaliTrack, preference: .english) < 50)
        precondition(MPVController.subtitleScore(scTrack, preference: .simplifiedChinese) >= 100)
        print("PASS v1.7.1 SSRF literals, public->private URLs, WBI RFC3986, lossy JSON, subtitle tokens & header-only artwork")

        mpv.shutdown()
        mpv.shutdown()
        try await Task.sleep(nanoseconds: 200_000_000)
        print("PASS libmpv rapid replace, external audio, EOF and idempotent teardown")
    }
}
