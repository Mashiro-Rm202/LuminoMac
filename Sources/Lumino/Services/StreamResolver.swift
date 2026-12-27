import Foundation
import CFNetwork

enum SystemProxyDetector {
    /// Returns the active HTTP/HTTPS/SOCKS proxy URL from environment variables or macOS system network settings.
    nonisolated static func currentProxyURL() -> String? {
        let env = ProcessInfo.processInfo.environment
        for key in ["HTTPS_PROXY", "https_proxy", "HTTP_PROXY", "http_proxy", "ALL_PROXY", "all_proxy"] {
            if let val = env[key]?.trimmingCharacters(in: .whitespacesAndNewlines), !val.isEmpty {
                return val
            }
        }

        guard let raw = CFNetworkCopySystemProxySettings()?.takeRetainedValue() as? [String: Any] else {
            return nil
        }

        if (raw[kCFNetworkProxiesHTTPEnable as String] as? NSNumber)?.boolValue == true,
           let host = raw[kCFNetworkProxiesHTTPProxy as String] as? String, !host.isEmpty,
           let port = raw[kCFNetworkProxiesHTTPPort as String] as? NSNumber, port.intValue > 0 {
            return "http://\(host):\(port.intValue)"
        }
        if (raw[kCFNetworkProxiesHTTPSEnable as String] as? NSNumber)?.boolValue == true,
           let host = raw[kCFNetworkProxiesHTTPSProxy as String] as? String, !host.isEmpty,
           let port = raw[kCFNetworkProxiesHTTPSPort as String] as? NSNumber, port.intValue > 0 {
            return "http://\(host):\(port.intValue)"
        }
        if (raw[kCFNetworkProxiesSOCKSEnable as String] as? NSNumber)?.boolValue == true,
           let host = raw[kCFNetworkProxiesSOCKSProxy as String] as? String, !host.isEmpty,
           let port = raw[kCFNetworkProxiesSOCKSPort as String] as? NSNumber, port.intValue > 0 {
            return "socks5://\(host):\(port.intValue)"
        }
        return nil
    }

    nonisolated static func mpvCompatibleHTTPProxy(_ proxy: String?) -> String? {
        guard let proxy = proxy?.trimmingCharacters(in: .whitespacesAndNewlines), !proxy.isEmpty else {
            return nil
        }
        let lower = proxy.lowercased()
        if lower.hasPrefix("http://") || lower.hasPrefix("https://") {
            return proxy
        }
        return nil
    }

    nonisolated static func isLANHost(_ host: String) -> Bool {
        let name = host.lowercased()
        if name.hasSuffix(".local") && name.count > 6 { return true }
        let parts = name.split(separator: ".", omittingEmptySubsequences: false)
        guard parts.count == 4 else { return false }
        let bytes = parts.compactMap { UInt8($0) }
        guard bytes.count == 4, bytes.map(String.init).joined(separator: ".") == name else { return false }
        return bytes[0] == 10 || (bytes[0] == 192 && bytes[1] == 168) ||
               (bytes[0] == 172 && (16...31).contains(bytes[1]))
    }

    nonisolated static func isLocalOrPrivateHost(_ host: String) -> Bool {
        let lower = host.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        if lower == "localhost" || lower == "::1" || lower == "127.0.0.1" || lower.hasSuffix(".local") {
            return true
        }
        if lower.hasPrefix("127.") {
            let octets = lower.split(separator: ".", omittingEmptySubsequences: false)
            return octets.count == 4 && octets.allSatisfy { UInt8($0) != nil }
        }
        return lower == "[::1]" || isLANHost(lower)
    }
}

struct ResolvedRemoteStream: Sendable {
    let title: String
    let streamURL: URL
    let externalAudioURL: URL?
    let headers: [String: String]
    let httpProxy: String?
    let duration: Double
    let isLive: Bool
    let externalSubtitles: [ExternalSubtitleTrack]
    let resolvedViaYtDlp: Bool
}

enum StreamResolverError: LocalizedError {
    case invalidURL(String)
    case ytDlpNotInstalled
    case ytDlpFailed(String)
    case ytDlpTimedOut
    case noPlayableURL

    var errorDescription: String? {
        switch self {
        case .invalidURL(let msg):
            return msg
        case .ytDlpNotInstalled:
            return "未检测到本机 yt-dlp。可在终端运行 brew install yt-dlp 后重试，或直接粘贴 .m3u8 / .mp4 等直链地址。"
        case .ytDlpFailed(let msg):
            return msg
        case .ytDlpTimedOut:
            return "网页解析超时，请检查网络连接或系统代理状态后重试。"
        case .noPlayableURL:
            return "未能从该链接提取到可播放的视频流地址。"
        }
    }
}

enum StreamResolver {
    private static let allowedSchemes: Set<String> = ["http", "https", "rtmp", "rtmps", "rtsp", "rtsps"]

    private static let directMediaExtensions: Set<String> = [
        "m3u8", "m3u", "mpd", "mp4", "m4v", "mkv", "webm", "mov", "flv",
        "ts", "m2ts", "avi", "wmv", "ogg", "ogv", "mp3", "aac", "flac", "wav", "opus"
    ]

    private static let knownWebVideoHosts: [String] = [
        "youtube.com", "youtu.be", "bilibili.com", "b23.tv",
        "twitch.tv", "vimeo.com", "nicovideo.jp", "dailymotion.com",
        "tiktok.com", "douyin.com", "twitter.com", "x.com",
        "kick.com", "rumble.com", "acfun.cn", "iqiyi.com",
        "v.qq.com", "youku.com", "mgtv.com"
    ]

    nonisolated static func validateURL(_ raw: String) throws -> URL {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else {
            throw StreamResolverError.invalidURL("请输入有效的视频链接或直播流地址。")
        }
        guard !trimmed.contains(where: { $0 == "\r" || $0 == "\n" || $0 == "\0" }) else {
            throw StreamResolverError.invalidURL("链接包含非法换行或控制字符。")
        }
        guard let url = URL(string: trimmed),
              let scheme = url.scheme?.lowercased(),
              allowedSchemes.contains(scheme),
              let host = url.host,
              !host.isEmpty else {
            throw StreamResolverError.invalidURL("仅支持 http / https / rtmp / rtsp 开头的有效网络地址。")
        }
        return url
    }

    nonisolated static func locateYtDlp() -> String? {
        let fm = FileManager.default
        let home = NSHomeDirectory()
        var candidates = [
            "/opt/homebrew/bin/yt-dlp",
            "/usr/local/bin/yt-dlp",
            "\(home)/.local/bin/yt-dlp",
            "\(home)/bin/yt-dlp"
        ]
        if let pathEnv = ProcessInfo.processInfo.environment["PATH"] {
            for dir in pathEnv.split(separator: ":") {
                let candidate = "\(dir)/yt-dlp"
                if !candidates.contains(candidate) {
                    candidates.append(candidate)
                }
            }
        }
        for path in candidates where fm.isExecutableFile(atPath: path) {
            return path
        }
        return nil
    }

    nonisolated static func isYouTubeURL(_ url: URL) -> Bool {
        guard let host = url.host?.lowercased() else { return false }
        return host == "youtube.com" || host.hasSuffix(".youtube.com") || host == "youtu.be" || host.hasSuffix(".youtu.be")
    }

    nonisolated static func shouldPreferYtDlp(url: URL) -> Bool {
        guard let scheme = url.scheme?.lowercased(), scheme == "http" || scheme == "https" else {
            return false
        }
        let ext = url.pathExtension.lowercased()
        if !ext.isEmpty && directMediaExtensions.contains(ext) {
            return false
        }
        guard let host = url.host?.lowercased() else { return false }
        return knownWebVideoHosts.contains { known in
            host == known || host.hasSuffix(".\(known)")
        }
    }

    nonisolated static func isDefinitelyDirect(url: URL) -> Bool {
        guard let scheme = url.scheme?.lowercased() else { return false }
        if scheme == "rtmp" || scheme == "rtmps" || scheme == "rtsp" || scheme == "rtsps" {
            return true
        }
        let ext = url.pathExtension.lowercased()
        return !ext.isEmpty && directMediaExtensions.contains(ext)
    }

    nonisolated static func sanitizeHeaderValue(_ raw: String?) -> String? {
        guard let raw else { return nil }
        let cleaned = raw
            .replacingOccurrences(of: "\r", with: "")
            .replacingOccurrences(of: "\n", with: "")
            .replacingOccurrences(of: "\0", with: "")
            .trimmingCharacters(in: .whitespacesAndNewlines)
        return cleaned.isEmpty ? nil : cleaned
    }

    nonisolated static func extractShareURL(from raw: String) -> String? {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }
        if (try? validateURL(trimmed)) != nil {
            return trimmed
        }
        // Extract first http(s)/rtmp(s)/rtsp(s) URL from mobile/web share text (e.g. "【标题】 https://b23.tv/xxx")
        let pattern = #"(?i)\b(?:https?|rtmps?|rtsps?)://[^\s<>"'\]）】》]+"#
        guard let regex = try? NSRegularExpression(pattern: pattern),
              let match = regex.firstMatch(in: trimmed, range: NSRange(trimmed.startIndex..., in: trimmed)),
              let range = Range(match.range, in: trimmed) else {
            return nil
        }
        let candidate = String(trimmed[range])
        return (try? validateURL(candidate)) != nil ? candidate : nil
    }

    nonisolated private static func setHeaderCaseInsensitive(
        _ headers: inout [String: String],
        key: String,
        value: String,
        overwrite: Bool = true
    ) {
        let lower = key.lowercased()
        let existingKeys = headers.keys.filter { $0.lowercased() == lower }
        if !overwrite && !existingKeys.isEmpty {
            return
        }
        for k in existingKeys {
            headers.removeValue(forKey: k)
        }
        headers[key] = value
    }

    static func resolve(
        rawURL: String,
        quality: StreamQualityPreference = .best,
        mode: StreamResolverMode = .auto,
        customReferer: String? = nil,
        customUserAgent: String? = nil
    ) async throws -> ResolvedRemoteStream {
        let url = try validateURL(rawURL)
        let referer = sanitizeHeaderValue(customReferer)
        let userAgent = sanitizeHeaderValue(customUserAgent)

        let host = url.host ?? ""
        let rawProxy = SystemProxyDetector.isLocalOrPrivateHost(host) ? nil : SystemProxyDetector.currentProxyURL()
        let mpvProxy = SystemProxyDetector.mpvCompatibleHTTPProxy(rawProxy)

        let useYtDlp: Bool
        switch mode {
        case .direct:
            useYtDlp = false
        case .ytdlp:
            useYtDlp = true
        case .auto:
            if isDefinitelyDirect(url: url) {
                useYtDlp = false
            } else if shouldPreferYtDlp(url: url) {
                useYtDlp = true
            } else if referer != nil {
                useYtDlp = false
            } else {
                // Unknown extensionless HTTP(S) URL: quickly check if it serves HTML (webpage) vs direct media
                let looksLikeHTML = await probeIsHTMLPage(url: url)
                useYtDlp = looksLikeHTML && (locateYtDlp() != nil)
            }
        }

        if !useYtDlp {
            var headers: [String: String] = [:]
            if let referer { headers["Referer"] = referer }
            if let userAgent { headers["User-Agent"] = userAgent }
            let scheme = url.scheme?.lowercased() ?? ""
            let isLiveScheme = scheme == "rtmp" || scheme == "rtmps" || scheme == "rtsp" || scheme == "rtsps"
            return ResolvedRemoteStream(
                title: fallbackTitle(for: url),
                streamURL: url,
                externalAudioURL: nil,
                headers: headers,
                httpProxy: mpvProxy,
                duration: 0,
                isLive: isLiveScheme,
                externalSubtitles: [],
                resolvedViaYtDlp: false
            )
        }

        guard let ytdlpPath = locateYtDlp() else {
            throw StreamResolverError.ytDlpNotInstalled
        }

        let jsonData = try await runYtDlp(
            executablePath: ytdlpPath,
            url: url,
            quality: quality,
            proxy: rawProxy,
            referer: referer,
            userAgent: userAgent
        )

        return try parseYtDlpJSON(
            data: jsonData,
            sourceURL: url,
            mpvProxy: mpvProxy,
            overrideReferer: referer,
            overrideUserAgent: userAgent
        )
    }

    private static func probeIsHTMLPage(url: URL) async -> Bool {
        var req = URLRequest(url: url)
        req.httpMethod = "HEAD"
        req.timeoutInterval = 3.0
        req.setValue("Lumino/1.0 (macOS; Apple Silicon)", forHTTPHeaderField: "User-Agent")

        let config = URLSessionConfiguration.ephemeral
        config.timeoutIntervalForRequest = 3.0
        config.timeoutIntervalForResource = 4.0
        let session = URLSession(configuration: config)
        defer { session.finishTasksAndInvalidate() }

        do {
            let (_, response) = try await session.data(for: req)
            if let http = response as? HTTPURLResponse,
               let contentType = http.value(forHTTPHeaderField: "Content-Type")?.lowercased() {
                return contentType.contains("text/html") || contentType.contains("application/xhtml")
            }
        } catch {
            return false
        }
        return false
    }

    private static func runYtDlp(
        executablePath: String,
        url: URL,
        quality: StreamQualityPreference,
        proxy: String?,
        referer: String?,
        userAgent: String?
    ) async throws -> Data {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: executablePath)

        let formatSelector = quality.ytdlpFormatSelector(preferHLS: isYouTubeURL(url))
        var args: [String] = [
            "--no-playlist",
            "--dump-single-json",
            "--no-warnings",
            "--no-color",
            "--socket-timeout", "15",
            "-f", formatSelector
        ]
        if let proxy, !proxy.isEmpty {
            args.append(contentsOf: ["--proxy", proxy])
        }
        if let referer {
            args.append(contentsOf: ["--referer", referer])
        }
        if let userAgent {
            args.append(contentsOf: ["--user-agent", userAgent])
        }
        args.append("--")
        args.append(url.absoluteString)
        process.arguments = args

        // Ensure yt-dlp can locate Homebrew tools like deno/node/ffmpeg when launched from Finder GUI app
        var env = ProcessInfo.processInfo.environment
        let existingPath = env["PATH"] ?? "/usr/bin:/bin:/usr/sbin:/sbin"
        env["PATH"] = "/opt/homebrew/bin:/usr/local/bin:\(existingPath)"
        if let proxy, !proxy.isEmpty {
            env["HTTP_PROXY"] = proxy
            env["HTTPS_PROXY"] = proxy
            env["http_proxy"] = proxy
            env["https_proxy"] = proxy
        }
        process.environment = env

        let stdoutPipe = Pipe()
        let stderrPipe = Pipe()
        process.standardOutput = stdoutPipe
        process.standardError = stderrPipe
        process.standardInput = FileHandle.nullDevice

        final class ProcessBox: @unchecked Sendable {
            let lock = NSLock()
            let process: Process
            var started = false
            var timedOut = false
            var cancelled = false
            var finished = false
            var stdoutData = Data()
            var stderrData = Data()

            init(_ process: Process) {
                self.process = process
            }

            func markFinished() {
                lock.lock()
                finished = true
                lock.unlock()
            }

            func terminateIfRunning(timedOut: Bool = false, cancelled: Bool = false) {
                lock.lock()
                if finished {
                    lock.unlock()
                    return
                }
                if timedOut { self.timedOut = true }
                if cancelled { self.cancelled = true }
                let shouldTerminate = started && process.isRunning
                let pid = process.processIdentifier
                lock.unlock()
                if shouldTerminate {
                    process.terminate()
                    // Hard-kill fallback if a stuck yt-dlp subprocess ignores SIGTERM
                    DispatchQueue.global(qos: .utility).asyncAfter(deadline: .now() + 2.0) {
                        self.lock.lock()
                        let stillAlive = !self.finished && self.process.isRunning
                        self.lock.unlock()
                        if stillAlive && pid > 0 {
                            kill(pid, SIGKILL)
                        }
                    }
                }
            }
        }

        let box = ProcessBox(process)

        return try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { continuation in
                let group = DispatchGroup()

                box.lock.lock()
                let cancelledBeforeLaunch = box.cancelled || Task.isCancelled
                if cancelledBeforeLaunch {
                    box.cancelled = true
                    box.finished = true
                }
                box.lock.unlock()

                if cancelledBeforeLaunch {
                    try? stdoutPipe.fileHandleForReading.close()
                    try? stderrPipe.fileHandleForReading.close()
                    continuation.resume(throwing: CancellationError())
                    return
                }

                do {
                    try process.run()
                } catch {
                    box.markFinished()
                    try? stdoutPipe.fileHandleForReading.close()
                    try? stderrPipe.fileHandleForReading.close()
                    continuation.resume(throwing: StreamResolverError.ytDlpFailed("无法启动 yt-dlp：\(error.localizedDescription)"))
                    return
                }

                box.lock.lock()
                box.started = true
                let cancelledDuringLaunch = box.cancelled
                box.lock.unlock()
                if cancelledDuringLaunch {
                    box.terminateIfRunning(cancelled: true)
                }

                // Drain stdout & stderr concurrently to prevent 64KB pipe buffer deadlock on large JSON payloads
                group.enter()
                DispatchQueue.global(qos: .userInitiated).async {
                    defer { try? stdoutPipe.fileHandleForReading.close() }
                    let data = stdoutPipe.fileHandleForReading.readDataToEndOfFile()
                    box.lock.lock()
                    box.stdoutData = data
                    box.lock.unlock()
                    group.leave()
                }

                group.enter()
                DispatchQueue.global(qos: .userInitiated).async {
                    defer { try? stderrPipe.fileHandleForReading.close() }
                    let data = stderrPipe.fileHandleForReading.readDataToEndOfFile()
                    box.lock.lock()
                    box.stderrData = data
                    box.lock.unlock()
                    group.leave()
                }

                // 30-second hard timeout
                DispatchQueue.global(qos: .utility).asyncAfter(deadline: .now() + 30.0) {
                    box.terminateIfRunning(timedOut: true)
                }

                DispatchQueue.global(qos: .userInitiated).async {
                    process.waitUntilExit()
                    box.markFinished()
                    group.wait()

                    box.lock.lock()
                    let timedOut = box.timedOut
                    let cancelled = box.cancelled
                    let outData = box.stdoutData
                    let errData = box.stderrData
                    box.lock.unlock()

                    if cancelled {
                        continuation.resume(throwing: CancellationError())
                        return
                    }
                    if timedOut {
                        continuation.resume(throwing: StreamResolverError.ytDlpTimedOut)
                        return
                    }
                    if process.terminationStatus != 0 || outData.isEmpty {
                        let rawErr = String(data: errData, encoding: .utf8) ?? ""
                        continuation.resume(throwing: StreamResolverError.ytDlpFailed(Self.friendlyYtDlpError(rawErr)))
                        return
                    }
                    continuation.resume(returning: outData)
                }
            }
        } onCancel: {
            box.terminateIfRunning(cancelled: true)
        }
    }

    nonisolated static func parseYtDlpJSON(
        data: Data,
        sourceURL: URL,
        mpvProxy: String?,
        overrideReferer: String? = nil,
        overrideUserAgent: String? = nil
    ) throws -> ResolvedRemoteStream {
        guard let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            throw StreamResolverError.ytDlpFailed("yt-dlp 返回的数据无法解析。")
        }

        let titleRaw = (json["title"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines)
        let title = titleRaw.flatMap { $0.isEmpty ? nil : $0 } ?? fallbackTitle(for: sourceURL)

        let liveStatus = (json["live_status"] as? String)?.lowercased()
        let isLive = (json["is_live"] as? Bool) == true || liveStatus == "is_live"
        let durationVal = (json["duration"] as? NSNumber)?.doubleValue ?? 0
        let duration = (!isLive && durationVal.isFinite && durationVal > 0) ? durationVal : 0

        var streamURL: URL?
        var audioURL: URL?
        var mergedHeaders: [String: String] = [:]

        if let topHeaders = json["http_headers"] as? [String: String] {
            for (k, v) in topHeaders {
                if let clean = sanitizeHeaderValue(v) {
                    setHeaderCaseInsensitive(&mergedHeaders, key: k, value: clean)
                }
            }
        }

        if let requested = json["requested_formats"] as? [[String: Any]], !requested.isEmpty {
            var videoFmt: [String: Any]?
            var audioFmt: [String: Any]?
            for fmt in requested {
                let vcodec = (fmt["vcodec"] as? String)?.lowercased()
                let acodec = (fmt["acodec"] as? String)?.lowercased()
                let hasVideo = (vcodec != nil && vcodec != "none") || ((fmt["height"] as? NSNumber)?.intValue ?? 0) > 0
                // HLS audio manifests (e.g. YouTube itag 234) report vcodec="none" and acodec=null until probed
                let isAudioStream = (vcodec == "none" && acodec != "none") || (acodec != nil && acodec != "none")
                if videoFmt == nil && hasVideo {
                    videoFmt = fmt
                } else if audioFmt == nil && isAudioStream {
                    audioFmt = fmt
                }
            }
            if videoFmt == nil {
                videoFmt = requested.first
            }
            if audioFmt == nil, requested.count >= 2 {
                audioFmt = requested[1]
            }

            if let vf = videoFmt,
               let vStr = vf["url"] as? String,
               let parsedV = URL(string: vStr) {
                streamURL = parsedV
                if let vh = vf["http_headers"] as? [String: String] {
                    for (k, v) in vh {
                        if let clean = sanitizeHeaderValue(v) {
                            setHeaderCaseInsensitive(&mergedHeaders, key: k, value: clean)
                        }
                    }
                }
            }
            if let af = audioFmt,
               let aStr = af["url"] as? String,
               let parsedA = URL(string: aStr) {
                audioURL = parsedA
                if let ah = af["http_headers"] as? [String: String] {
                    for (k, v) in ah {
                        if let clean = sanitizeHeaderValue(v) {
                            setHeaderCaseInsensitive(&mergedHeaders, key: k, value: clean, overwrite: false)
                        }
                    }
                }
            }
        } else if let directStr = json["url"] as? String, let parsed = URL(string: directStr) {
            streamURL = parsed
        }

        guard let finalVideoURL = streamURL else {
            throw StreamResolverError.noPlayableURL
        }
        _ = try validateURL(finalVideoURL.absoluteString)
        if let audioURL { _ = try validateURL(audioURL.absoluteString) }

        if let overrideReferer = sanitizeHeaderValue(overrideReferer) {
            setHeaderCaseInsensitive(&mergedHeaders, key: "Referer", value: overrideReferer)
        }
        if let overrideUserAgent = sanitizeHeaderValue(overrideUserAgent) {
            setHeaderCaseInsensitive(&mergedHeaders, key: "User-Agent", value: overrideUserAgent)
        }

        // Never forward arbitrary proxy-breaking headers like Accept-Encoding (libmpv/FFmpeg handles compression itself)
        mergedHeaders = mergedHeaders.filter { key, _ in
            let lower = key.lowercased()
            return lower != "accept-encoding" && lower != "accept"
        }

        let subtitles = extractPreferredSubtitles(from: json, headers: mergedHeaders)

        return ResolvedRemoteStream(
            title: title,
            streamURL: finalVideoURL,
            externalAudioURL: audioURL,
            headers: mergedHeaders,
            httpProxy: mpvProxy,
            duration: duration,
            isLive: isLive,
            externalSubtitles: subtitles,
            resolvedViaYtDlp: true
        )
    }

    nonisolated private static func extractPreferredSubtitles(
        from json: [String: Any],
        headers: [String: String]
    ) -> [ExternalSubtitleTrack] {
        guard let subtitlesDict = json["subtitles"] as? [String: [[String: Any]]], !subtitlesDict.isEmpty else {
            return []
        }

        // Priority order: Chinese -> English -> Japanese (official/manual subtitles only)
        let preferredLangPrefixes = [
            "zh-hans", "zh-cn", "zh-sg",
            "zh-hant", "zh-tw", "zh-hk",
            "zh", "en", "en-us", "en-gb", "ja"
        ]
        let preferredExts = ["vtt", "srt", "ass", "ssa"]

        var pickedKeys: [String] = []
        let allKeys = subtitlesDict.keys.sorted()
        for prefix in preferredLangPrefixes {
            for key in allKeys {
                let lower = key.lowercased()
                if lower == prefix || lower.hasPrefix("\(prefix)-") {
                    if !pickedKeys.contains(key) {
                        pickedKeys.append(key)
                    }
                }
            }
            if pickedKeys.count >= 6 { break }
        }

        var safeSubHeaders: [String: String] = [:]
        if let ua = headers.first(where: { $0.key.lowercased() == "user-agent" })?.value {
            safeSubHeaders["User-Agent"] = ua
        }
        if let ref = headers.first(where: { $0.key.lowercased() == "referer" })?.value {
            safeSubHeaders["Referer"] = ref
        }

        var tracks: [ExternalSubtitleTrack] = []
        for langKey in pickedKeys.prefix(6) {
            guard let variants = subtitlesDict[langKey], !variants.isEmpty else { continue }
            var chosen: [String: Any]?
            var chosenExt: String?
            for ext in preferredExts {
                if let hit = variants.first(where: {
                    (($0["ext"] as? String)?.lowercased() == ext) && (($0["url"] as? String)?.isEmpty == false)
                }) {
                    chosen = hit
                    chosenExt = ext
                    break
                }
            }
            guard let trackDict = chosen,
                  let urlStr = trackDict["url"] as? String,
                  let subURL = URL(string: urlStr),
                  let scheme = subURL.scheme?.lowercased(),
                  scheme == "http" || scheme == "https" else {
                continue
            }
            let displayName = (trackDict["name"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines)
            let label = displayName.flatMap { $0.isEmpty ? nil : $0 } ?? langKey
            tracks.append(ExternalSubtitleTrack(
                title: label,
                language: langKey,
                url: subURL,
                headers: safeSubHeaders,
                allowSelfSigned: false,
                fileExtension: chosenExt
            ))
        }
        return tracks
    }

    nonisolated private static func fallbackTitle(for url: URL) -> String {
        let last = url.deletingPathExtension().lastPathComponent
        if !last.isEmpty && last != "/" {
            return last
        }
        return url.host ?? "网络视频流"
    }

    nonisolated private static func friendlyYtDlpError(_ stderr: String) -> String {
        let lower = stderr.lowercased()
        if lower.contains("sign in to confirm") || lower.contains("confirm you’re not a bot") || lower.contains("not a bot") {
            return "YouTube 触发了风控验证（需要登录或更换代理节点）。可尝试切换代理节点，或更新 yt-dlp（brew upgrade yt-dlp）。"
        }
        if lower.contains("video unavailable") || lower.contains("private video") {
            return "该视频不可用、已被设为私密或存在地区限制。"
        }
        if lower.contains("unable to download webpage") || lower.contains("timed out") || lower.contains("proxyerror") || lower.contains("connection refused") {
            return "无法连接到目标站点，请检查网络或系统代理是否正常开启。"
        }
        if lower.contains("unsupported url") {
            return "yt-dlp 不支持解析此网页；如果是直链或直播流，请在「高级选项」切换为「直链 / 直播流」。"
        }
        let firstLine = stderr
            .split(separator: "\n")
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .first(where: { $0.lowercased().hasPrefix("error:") })
            ?? stderr.trimmingCharacters(in: .whitespacesAndNewlines)
        let clipped = firstLine.count > 180 ? String(firstLine.prefix(180)) + "…" : firstLine
        return clipped.isEmpty ? "网页解析失败，请稍后重试或更新 yt-dlp。" : "解析失败：\(clipped)"
    }
}
