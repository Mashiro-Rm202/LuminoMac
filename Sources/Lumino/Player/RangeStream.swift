import Foundation
import CLibMPV

// Registered once per mpv handle. Never call back into mpv from a stream callback.
// Only the current, opaque URI can claim the reader. No credentials in mpv paths.
final class RangeStreamRegistry: @unchecked Sendable {
    private let lock = NSLock()
    private var current: (String, RangeStream)?
    private var installed = false

    func register(_ handle: OpaquePointer) {
        installed = mpv_stream_cb_add_ro(handle, "luminorange", Unmanaged.passUnretained(self).toOpaque()) { context, uri, info in
            guard let context, let uri, let info else { return Int32(MPV_ERROR_LOADING_FAILED.rawValue) }
            let owner = Unmanaged<RangeStreamRegistry>.fromOpaque(context).takeUnretainedValue()
            guard let reader = owner.claim(String(cString: uri)) else { return Int32(MPV_ERROR_LOADING_FAILED.rawValue) }
            info.pointee.cookie = Unmanaged.passRetained(reader).toOpaque()
            info.pointee.read_fn = { ptr, buf, size in
                guard let ptr, let buf else { return -1 }
                return Unmanaged<RangeStream>.fromOpaque(ptr).takeUnretainedValue().read(buf, size)
            }
            info.pointee.seek_fn = { ptr, offset in
                guard let ptr else { return -1 }
                return Unmanaged<RangeStream>.fromOpaque(ptr).takeUnretainedValue().seek(offset)
            }
            info.pointee.size_fn = { ptr in
                guard let ptr else { return -1 }
                return Unmanaged<RangeStream>.fromOpaque(ptr).takeUnretainedValue().size()
            }
            info.pointee.cancel_fn = { ptr in
                guard let ptr else { return }
                Unmanaged<RangeStream>.fromOpaque(ptr).takeUnretainedValue().cancel()
            }
            info.pointee.close_fn = { ptr in
                guard let ptr else { return }
                Unmanaged<RangeStream>.fromOpaque(ptr).takeRetainedValue().cancel()
            }
            return 0
        } >= 0
    }

    func prepare(url: URL, allowSelfSigned: Bool, onFailure: @escaping (String) -> Void) -> String? {
        guard installed else { return nil }
        let key = "luminorange://\(UUID().uuidString)/video"
        let reader = RangeStream(url: url, allowSelfSigned: allowSelfSigned, onFailure: onFailure)
        lock.withLock { current = (key, reader) }
        return key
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
    private var exhausted = false
    private var data = Data()
    private var prefix = Data()
    private let firstPage = 1024 * 1024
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

    init(url: URL, allowSelfSigned: Bool, onFailure: @escaping (String) -> Void) {
        policy = OriginPolicy(url, allowSelfSigned: allowSelfSigned, allowsPublicRedirect: true)
        self.onFailure = onFailure
        super.init()
        let config = URLSessionConfiguration.ephemeral
        config.connectionProxyDictionary = [:]
        config.httpCookieStorage = nil
        config.urlCredentialStorage = nil
        config.urlCache = nil
        config.timeoutIntervalForRequest = 5
        config.timeoutIntervalForResource = 45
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
        let budget: Int64 = start == 0 ? Int64(firstPage) : 8 * 1024 * 1024
        limit = start + min(budget, (total ?? Int64.max) - start) - 1
        failed = nil
        exhausted = false
        receivedHeader = false
        data = Data()
        guard let session else { failed = "session unavailable"; return }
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

    func size() -> Int64 {
        condition.lock()
        defer { condition.unlock() }
        if total == nil { _ = ensureAvailable(headerOnly: true) }
        return total ?? -1
    }

    func read(_ buffer: UnsafeMutablePointer<CChar>, _ count: UInt64) -> Int64 {
        condition.lock()
        defer { condition.unlock() }
        guard !cancelled else { return -1 }
        if total == offset || count == 0 { return 0 }
        if offset < prefix.count { return copy(prefix, base: 0, buffer, count) }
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
                if reason == "transport", retries == 0 {
                    retries += 1
                    PlaybackLogger.shared.record(level: "warn", category: "stream", message: "retry offset=\(offset)")
                    finalURL = nil
                    begin()
                    continue
                }
                onFailure(reason)
                return false
            }
            if task == nil || exhausted || offset < start || offset > limit || (receivedHeader && offset > responseEnd) {
                begin()
                if failed != nil { continue }
            }
            let deadline = Date(timeIntervalSinceNow: 6)
            if !condition.wait(until: deadline) { failed = "transport" }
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
        data.append(chunk)
        if start == 0 && data.count == responseEnd + 1 { prefix = data }
    }

    func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: Error?) {
        condition.lock()
        defer { condition.broadcast(); condition.unlock() }
        guard !cancelled, self.task === task else { return }
        exhausted = true
        if failed == nil && (!receivedHeader || Int64(data.count) != responseEnd - start + 1) {
            failed = "transport"
        }
    }
}
