import Foundation
import CryptoKit
import CLibMPV

// Registered once per mpv handle. Never call back into mpv from a stream callback.
// Only the current, opaque URI can claim the reader. No credentials in mpv paths.
final class RangeStreamRegistry: @unchecked Sendable {
    private static let handleLock = NSLock()
    private static var handles: [UInt: RangeStream] = [:]
    private static var nextHandle: UInt = 1

    private static func registerHandle(_ reader: RangeStream) -> UnsafeMutableRawPointer? {
        let token: UInt = handleLock.withLock {
            let id = nextHandle
            nextHandle = nextHandle == UInt.max ? 1 : nextHandle + 1
            handles[id] = reader
            return id
        }
        return UnsafeMutableRawPointer(bitPattern: token)
    }

    private static func lookupHandle(_ ptr: UnsafeMutableRawPointer?) -> RangeStream? {
        guard let ptr else { return nil }
        let token = UInt(bitPattern: ptr)
        return handleLock.withLock { handles[token] }
    }

    private static func removeHandle(_ ptr: UnsafeMutableRawPointer?) -> RangeStream? {
        guard let ptr else { return nil }
        let token = UInt(bitPattern: ptr)
        return handleLock.withLock { handles.removeValue(forKey: token) }
    }

    private let lock = NSLock()
    private var current: (String, RangeStream)?
    private var installed = false

    func register(_ handle: OpaquePointer) {
        installed = mpv_stream_cb_add_ro(handle, "luminorange", Unmanaged.passUnretained(self).toOpaque()) { context, uri, info in
            guard let context, let uri, let info else { return Int32(MPV_ERROR_LOADING_FAILED.rawValue) }
            let owner = Unmanaged<RangeStreamRegistry>.fromOpaque(context).takeUnretainedValue()
            guard let reader = owner.claim(String(cString: uri)) else { return Int32(MPV_ERROR_LOADING_FAILED.rawValue) }
            guard let cookie = RangeStreamRegistry.registerHandle(reader) else { return Int32(MPV_ERROR_LOADING_FAILED.rawValue) }
            info.pointee.cookie = cookie
            info.pointee.read_fn = { ptr, buf, size in
                guard let buf, let reader = RangeStreamRegistry.lookupHandle(ptr) else { return -1 }
                return reader.read(buf, size)
            }
            info.pointee.seek_fn = { ptr, offset in
                guard let reader = RangeStreamRegistry.lookupHandle(ptr) else { return -1 }
                return reader.seek(offset)
            }
            info.pointee.size_fn = { ptr in
                guard let reader = RangeStreamRegistry.lookupHandle(ptr) else { return -1 }
                return reader.size()
            }
            info.pointee.cancel_fn = { ptr in
                RangeStreamRegistry.lookupHandle(ptr)?.cancel()
            }
            info.pointee.close_fn = { ptr in
                RangeStreamRegistry.removeHandle(ptr)?.cancel()
            }
            return 0
        } >= 0
    }

    func prepare(
        url: URL,
        allowSelfSigned: Bool,
        seed: RangeStream.Seed? = nil,
        matchKey: String? = nil,
        onFailure: @escaping (String) -> Void
    ) -> String? {
        guard installed else { return nil }
        let key = "luminorange://\(UUID().uuidString)/video"
        let reader = RangeStream(
            url: url,
            allowSelfSigned: allowSelfSigned,
            seed: seed,
            matchKey: matchKey,
            onFailure: onFailure
        )
        let replaced: RangeStream? = lock.withLock {
            let old = current?.1
            current = (key, reader)
            return old
        }
        replaced?.cancel()
        return key
    }

    deinit {
        reset()
    }

    private func claim(_ key: String) -> RangeStream? {
        lock.withLock {
            guard let (expected, reader) = current, key == expected else { return nil }
            current = ("", reader)
            return reader
        }
    }

    func reset() {
        let old = lock.withLock { () -> RangeStream? in
            defer { current = nil }
            return current?.1
        }
        old?.cancel()
    }
}

// A bounded, progressive HTTP reader. Keep the first MiB across MKV cue/tag probes.
// The demux thread is the only consumer. URLSession callbacks just append and signal.
// No wait on main/mpvQueue, including when cancelling an outstanding range.
final class RangeStream: NSObject, URLSessionDataDelegate, @unchecked Sendable {
    private let condition = NSCondition()
    private let policy: OriginPolicy
    private let onFailure: (String) -> Void
    private var session: URLSession?
    private var task: URLSessionDataTask?
    private var cancelled = false
    private var total: Int64?
    private var validator: String?
    private var offset: Int64 = 0
    private var start: Int64 = 0
    private var limit: Int64 = 0
    private var responseEnd: Int64 = 0
    private var receivedHeader = false
    private var failed: String?
    private var recoverableTimeout = false
    private var exhausted = false
    private var data = Data()
    private var prefix = Data()
    private var pendingSeed: Seed?
    private var requireValidator = false
    private(set) var seedMatchMode: String?
    static let firstPage = 1024 * 1024
    private var initialBudget = RangeStream.firstPage
    private var probeBudget: Int64?
    // A cold origin may need more than one normal read timeout just to
    // redirect to storage. Keep a single deadline across redirects/retries.
    private var openingDeadline: TimeInterval?
    private var retries = 0
    private var finalURL: URL?

    static func eligible(_ url: URL) -> Bool {
        guard ["https", "http"].contains(url.scheme?.lowercased() ?? ""),
              url.user == nil, url.password == nil else { return false }
        let path = url.lastPathComponent.lowercased()
        return ["mkv", "mp4", "m4v", "webm", "mov"].contains(url.pathExtension.lowercased())
            || (path == "stream" && URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems?.contains {
                $0.name.lowercased() == "static" && $0.value?.lowercased() == "true"
            } == true)
    }

    /// Builds an entity match key for verified same-origin static Emby direct streams that
    /// ignores ONLY `PlaySessionId` query differences while keeping server origin, user auth
    /// scope (`api_key`), item ID, mediaSourceId, path, and all remaining query items (including
    /// duplicate names and exact values) strictly identical. Never modifies the actual request URL.
    /// Returns `nil` for transcodes, third-party URLs, or streams lacking explicit identity.
    static func sameOriginStaticMatchKey(
        for url: URL,
        serverOrigin: URL?,
        itemId: String?,
        mediaSourceId: String?,
        isTranscoding: Bool
    ) -> String? {
        guard !isTranscoding,
              let serverOrigin,
              let itemId, !itemId.isEmpty,
              let mediaSourceId, !mediaSourceId.isEmpty,
              eligible(url),
              EmbyClient.isSameOrigin(url, serverOrigin),
              let comps = URLComponents(url: url, resolvingAgainstBaseURL: false),
              let scheme = comps.scheme?.lowercased(),
              let host = comps.host?.lowercased() else {
            return nil
        }
        let port = comps.port ?? (scheme == "https" ? 443 : 80)
        let query = comps.queryItems ?? []
        let sessions = query.filter { $0.name.lowercased() == "playsessionid" }
        let sources = query.filter { $0.name.lowercased() == "mediasourceid" }
        let flags = query.filter { $0.name.lowercased() == "static" }
        let staticEndpoint = flags.count == 1 && flags[0].value?.lowercased() == "true"
        let canRotate = staticEndpoint && sessions.count == 1 && !(sessions[0].value ?? "").isEmpty
            && sources.count == 1 && sources[0].value == mediaSourceId
        // Retain raw spelling, duplicate ordering, nil vs empty values and encoded delimiters.
        // Endpoints without explicit static identity are eligible only for byte-identical URLs.
        let raw = (comps.percentEncodedQuery ?? "").components(separatedBy: "&")
        let pieces = canRotate ? raw.filter {
            $0.components(separatedBy: "=").first?.lowercased() != "playsessionid"
        } : [url.absoluteString]
        let identity = [scheme, host, String(port), itemId, mediaSourceId, comps.percentEncodedPath,
                        canRotate ? "static" : "exact"] + pieces
        guard let encoded = try? JSONEncoder().encode(identity) else { return nil }
        return SHA256.hash(data: encoded).map { String(format: "%02x", $0) }.joined()
    }

    // A signed CDN URL can be reused only verbatim, even when its query looks like Emby.
    static func previewMatchKey(for url: URL, serverOrigin: URL?, itemId: String?,
                                mediaSourceId: String?, isTranscoding: Bool) -> String? {
        guard !isTranscoding, let serverOrigin, let itemId, !itemId.isEmpty,
              let mediaSourceId, !mediaSourceId.isEmpty, eligible(url) else { return nil }
        if EmbyClient.isSameOrigin(url, serverOrigin) {
            return sameOriginStaticMatchKey(for: url, serverOrigin: serverOrigin, itemId: itemId,
                                            mediaSourceId: mediaSourceId, isTranscoding: false)
        }
        let identity = ["external", serverOrigin.absoluteString, itemId, mediaSourceId, url.absoluteString]
        guard let encoded = try? JSONEncoder().encode(identity) else { return nil }
        return SHA256.hash(data: encoded).map { String(format: "%02x", $0) }.joined()
    }

    private static func strongETag(_ raw: String?) -> String? {
        guard let tag = raw?.trimmingCharacters(in: .whitespacesAndNewlines),
              tag.utf8.count >= 2, tag.first == "\"", tag.last == "\"",
              tag.utf8.dropFirst().dropLast().allSatisfy({ $0 == 33 || (35...126).contains($0) || $0 >= 128 })
        else { return nil }
        return tag
    }

    struct Seed {
        fileprivate let url: URL
        fileprivate let matchKey: String?
        fileprivate let total: Int64
        fileprivate let etag: String?
        fileprivate let bytes: Data
        fileprivate let created: TimeInterval
        var byteCount: Int { bytes.count }
    }

    // Own the delegate separately so an abandoned preview invalidates its session.
    final class Preview {
        private let reader: RangeStream
        private let matchKey: String?
        private let started = ProcessInfo.processInfo.systemUptime

        var needsRefresh: Bool {
            if ProcessInfo.processInfo.systemUptime - started >= 90 { return true }
            return reader.condition.withLock {
                reader.failed != nil && !reader.recoverableTimeout && reader.failed != "no validator"
            }
        }

        static func byteBudget(bitrate: Int?, size: Int64?, duration: Double, startPosition: Double = 0) -> Int {
            // When resuming deep into the next episode, prefetch only the 1 MiB container header
            // instead of up to 64 MiB of opening frames that mpv will immediately skip over.
            if startPosition.isFinite && startPosition > 15 {
                return RangeStream.firstPage
            }
            let mib = 1024 * 1024
            let bytesPerSecond: Double
            if let bitrate, bitrate > 0 {
                bytesPerSecond = Double(bitrate) / 8
            } else if let size, size > 0, duration.isFinite, duration > 0 {
                bytesPerSecond = Double(size) / duration
            } else {
                return 16 * mib
            }
            return Int(min(Double(64 * mib), max(Double(4 * mib), ceil(bytesPerSecond * 10))))
        }

        init(
            url: URL,
            allowSelfSigned: Bool,
            bitrate: Int?,
            size: Int64?,
            duration: Double,
            matchKey: String? = nil,
            startPosition: Double = 0,
            resourceTimeout: TimeInterval = 45
        ) {
            self.matchKey = matchKey
            reader = RangeStream(url: url, allowSelfSigned: allowSelfSigned, resourceTimeout: resourceTimeout) { _ in }
            reader.condition.withLock {
                reader.requireValidator = true
                reader.initialBudget = Self.byteBudget(bitrate: bitrate, size: size, duration: duration, startPosition: startPosition)
                reader.begin()
            }
        }

        func snapshot(allowPartial: Bool = false) -> Seed? {
            reader.condition.withLock {
                // Only retain a partial prefix on an explicit resource/read timeout after a valid
                // 206 byte-0 header and contiguous bytes arrived; never reuse on invalid range,
                // changed media, cancellation, or unknown transport failures.
                let partialFromTimeout = allowPartial && reader.failed == "transport" && reader.recoverableTimeout
                guard let size = reader.total, !reader.cancelled,
                      reader.receivedHeader, reader.start == 0,
                      reader.failed == nil || partialFromTimeout else { return nil }
                // A switch may arrive mid-download. Hand off only the contiguous
                // bytes already received under a validated 206 response.
                let bytes = allowPartial ? reader.data : reader.prefix
                guard !bytes.isEmpty else { return nil }
                if allowPartial { reader.task?.cancel() }
                return Seed(url: reader.policy.origin, matchKey: matchKey, total: size, etag: reader.validator,
                            bytes: bytes, created: started)
            }
        }

        deinit { reader.cancel() }
    }

    init(
        url: URL,
        allowSelfSigned: Bool,
        seed: Seed? = nil,
        matchKey: String? = nil,
        resourceTimeout: TimeInterval = 45,
        onFailure: @escaping (String) -> Void
    ) {
        policy = OriginPolicy(url, allowSelfSigned: allowSelfSigned, allowsPublicRedirect: true)
        self.onFailure = onFailure
        if let seed {
            let age = ProcessInfo.processInfo.systemUptime - seed.created
            let exact = seed.url.absoluteString == url.absoluteString
            let identityMatches = seed.matchKey == matchKey && (matchKey != nil || exact)
            if age >= 0, age < 90, identityMatches, Self.strongETag(seed.etag) != nil {
                pendingSeed = seed
            } else {
                let reason = !identityMatches ? "identity" : (age >= 90 ? "expired" : "validator")
                PlaybackLogger.shared.record(level: "info", category: "prefetch", message: "seed miss reason=\(reason)")
            }
        }
        super.init()
        let config = URLSessionConfiguration.ephemeral
        config.connectionProxyDictionary = [:]
        config.httpCookieStorage = nil
        config.urlCredentialStorage = nil
        config.urlCache = nil
        config.timeoutIntervalForRequest = 5
        config.timeoutIntervalForResource = resourceTimeout
        session = URLSession(configuration: config, delegate: self, delegateQueue: nil)
    }

    func cancel() {
        condition.lock()
        let first = !cancelled
        cancelled = true
        condition.broadcast()
        condition.unlock()
        if first { session?.invalidateAndCancel() }
    }

    private func request(_ url: URL) -> URLRequest {
        var req = URLRequest(url: url)
        if let openingDeadline {
            req.timeoutInterval = max(0.1, openingDeadline - ProcessInfo.processInfo.systemUptime)
        } else {
            req.timeoutInterval = 5
        }
        req.setValue("bytes=\(start)-\(limit)", forHTTPHeaderField: "Range")
        req.setValue("identity", forHTTPHeaderField: "Accept-Encoding")
        req.setValue("Lumino/1.0 (macOS)", forHTTPHeaderField: "User-Agent")
        return req
    }

    private func begin() {
        task?.cancel()
        // MKV can jump to the cues before the first response has finished.
        if start == 0 && data.count > prefix.count { prefix = data }
        start = offset
        // Subsequent ranges are streamed progressively, not accumulated before first read.
        let budget: Int64 = probeBudget ?? (start == 0 ? Int64(initialBudget) : 8 * 1024 * 1024)
        limit = start + min(budget, (total ?? Int64.max) - start) - 1
        failed = nil
        recoverableTimeout = false
        exhausted = false
        receivedHeader = false
        data = Data()
        guard let session else { failed = "session unavailable"; return }
        if total == nil && openingDeadline == nil {
            openingDeadline = ProcessInfo.processInfo.systemUptime + 13
        }
        let next = session.dataTask(with: request(finalURL ?? policy.origin))
        task = next
        next.resume()
    }

    func seek(_ pos: Int64) -> Int64 {
        condition.lock()
        defer { condition.unlock() }
        guard !cancelled, pos >= 0, pos <= (total ?? 0) else { return -1 }
        // Do not wait for a slow in-flight response to fill an uncached gap.
        if pos > start + Int64(data.count) && pos - start - Int64(data.count) > 256 * 1024 {
            exhausted = true
        }
        offset = pos
        return pos
    }

    // Called only by the serial demux consumer with condition held. Reuse the
    // first real follow-up range as the probe. Never publish speculative size or bytes.
    private func validatePendingSeed() {
        guard let seed = pendingSeed else { return }
        pendingSeed = nil
        let saved = offset
        offset = min(Int64(seed.bytes.count), seed.total - 1)
        // Header-only prefetch for an existing resume point should not pull another 8 MiB.
        probeBudget = seed.bytes.count <= Self.firstPage ? 1 : 8 * 1024 * 1024
        let ok = ensureAvailable(headerOnly: true)
        probeBudget = nil
        offset = saved
        guard !cancelled else { return }
        guard ok, total == seed.total, Self.strongETag(validator) == Self.strongETag(seed.etag),
              ProcessInfo.processInfo.systemUptime - seed.created < 90 else {
            // A changed/shorter object may return a 416. Reopen at zero even in that case.
            task?.cancel()
            task = nil
            failed = nil
            validator = nil
            total = nil
            finalURL = nil
            data = Data()
            prefix = Data()
            receivedHeader = false
            retries = 0
            PlaybackLogger.shared.record(level: "info", category: "prefetch", message: "seed miss reason=entity")
            return
        }
        requireValidator = true
        openingDeadline = nil
        prefix = seed.bytes
        seedMatchMode = seed.url.absoluteString == policy.origin.absoluteString ? "exact" : "session-id"
        PlaybackLogger.shared.record(level: "info", category: "prefetch",
            message: "seed hit bytes=\(prefix.count) mode=\(seedMatchMode ?? "")")
    }

    func size() -> Int64 {
        condition.lock()
        defer { condition.unlock() }
        validatePendingSeed()
        if total == nil { _ = ensureAvailable(headerOnly: true) }
        return total ?? -1
    }

    func read(_ buffer: UnsafeMutablePointer<CChar>, _ count: UInt64) -> Int64 {
        condition.lock()
        defer { condition.unlock() }
        validatePendingSeed()
        guard !cancelled else { return -1 }
        if total == offset || count == 0 { return 0 }
        if offset < prefix.count {
            let length = copy(prefix, base: 0, buffer, count)
            if offset == prefix.count && prefix.count > Self.firstPage {
                // Keep only a small header for probes once mpv has consumed the preview.
                prefix = prefix.subdata(in: 0..<Self.firstPage)
            }
            return length
        }
        guard ensureAvailable(headerOnly: false) else { return -1 }
        return copy(data, base: start, buffer, count)
    }

    private func copy(_ bytes: Data, base: Int64, _ destination: UnsafeMutablePointer<CChar>, _ count: UInt64) -> Int64 {
        let index = Int(offset - base)
        let length = min(bytes.count - index, Int(clamping: count))
        guard length > 0 else { return -1 }
        bytes.withUnsafeBytes { raw in
            if let src = raw.baseAddress { memcpy(destination, src.advanced(by: index), length) }
        }
        offset += Int64(length)
        retries = 0
        return Int64(length)
    }

    private func ensureAvailable(headerOnly: Bool) -> Bool {
        while !cancelled {
            if headerOnly && total != nil { return true }
            if offset >= start && offset < start + Int64(data.count) { return true }
            if let reason = failed {
                let remaining = openingDeadline.map { $0 - ProcessInfo.processInfo.systemUptime }
                if reason == "transport", retries == 0, (remaining ?? 13) > 1 {
                    retries += 1
                    PlaybackLogger.shared.record(level: "warn", category: "stream", message: "retry offset=\(offset)")
                    finalURL = nil
                    begin()
                    continue
                }
                if probeBudget == nil { onFailure(reason) }
                return false
            }
            if task == nil || exhausted || offset < start || offset > limit || (receivedHeader && offset > responseEnd) {
                begin()
                if failed != nil { continue }
            }
            let wait = openingDeadline.map { $0 - ProcessInfo.processInfo.systemUptime } ?? 6
            if wait <= 0 || !condition.wait(until: Date(timeIntervalSinceNow: wait)) {
                failed = openingDeadline == nil ? "transport" : "first byte timeout"
            }
        }
        return false
    }

    func urlSession(_ session: URLSession, task: URLSessionTask, didReceive challenge: URLAuthenticationChallenge,
                    completionHandler: @escaping (URLSession.AuthChallengeDisposition, URLCredential?) -> Void) {
        policy.urlSession(session, task: task, didReceive: challenge, completionHandler: completionHandler)
    }

    func urlSession(_ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse,
                    newRequest req: URLRequest, completionHandler: @escaping (URLRequest?) -> Void) {
        condition.lock()
        let redirected = !cancelled && self.task === task
            && req.url?.user == nil && req.url?.password == nil
            ? policy.redirected(req, from: response.url)?.url.map(request) : nil
        condition.unlock()
        completionHandler(redirected)
    }

    func urlSession(_ session: URLSession, dataTask: URLSessionDataTask, didReceive response: URLResponse,
                    completionHandler: @escaping (URLSession.ResponseDisposition) -> Void) {
        condition.lock()
        var disposition = URLSession.ResponseDisposition.cancel
        defer {
            condition.broadcast()
            condition.unlock()
            completionHandler(disposition)
        }
        guard !cancelled, task === dataTask, let http = response as? HTTPURLResponse else { return }
        guard http.statusCode == 206 else {
            failed = finalURL != nil || http.statusCode >= 500 ? "transport" : "HTTP \(http.statusCode)"
            return
        }
        let parts = http.value(forHTTPHeaderField: "Content-Range")?.lowercased().split(whereSeparator: { " -/".contains($0) }) ?? []
        guard parts.count == 4, parts[0] == "bytes", Int64(parts[1]) == start,
              let end = Int64(parts[2]), end >= start, end <= limit,
              let size = Int64(parts[3]), size > end, total == nil || total == size,
              (http.value(forHTTPHeaderField: "Content-Encoding") ?? "identity").lowercased() == "identity" else {
            failed = "invalid range"
            return
        }
        let etag = http.value(forHTTPHeaderField: "ETag")
        if requireValidator && Self.strongETag(etag) == nil {
            failed = "no validator"
            return
        }
        if let validator, let etag, validator != etag { failed = "changed media"; return }
        if let etag { validator = etag }
        if http.url != policy.origin { finalURL = http.url }
        total = size
        responseEnd = end
        receivedHeader = true
        disposition = .allow
    }

    func urlSession(_ session: URLSession, dataTask: URLSessionDataTask, didReceive chunk: Data) {
        condition.lock()
        defer { condition.broadcast(); condition.unlock() }
        guard !cancelled, task === dataTask, failed == nil else { return }
        guard receivedHeader, chunk.count <= responseEnd - start + 1 - Int64(data.count) else {
            failed = "invalid range"
            dataTask.cancel()
            return
        }
        if !chunk.isEmpty { openingDeadline = nil }
        data.append(chunk)
        if start == 0 && data.count == responseEnd + 1 { prefix = data }
    }

    func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: Error?) {
        condition.lock()
        defer { condition.broadcast(); condition.unlock() }
        guard !cancelled, self.task === task else { return }
        exhausted = true
        if failed == nil && (!receivedHeader || Int64(data.count) != responseEnd - start + 1) {
            let urlError = error as? URLError
            let code = urlError?.code.rawValue ?? 0
            PlaybackLogger.shared.record(level: "warn", category: "stream",
                message: "range offset=\(start) header=\(receivedHeader) bytes=\(data.count) code=\(code)")
            if urlError?.code == .timedOut && receivedHeader && start == 0 && !data.isEmpty {
                recoverableTimeout = true
            }
            failed = "transport"
        }
    }
}
