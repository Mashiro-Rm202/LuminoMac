import Foundation
import CryptoKit
import AppKit
import ImageIO
import CFNetwork
import SwiftUI

// Keep API, artwork and subtitle routing aligned with video on the next request.
// Separate reusable sessions avoid mutating a session while a transfer is in flight.
final class EmbyTransport: @unchecked Sendable {
    static let shared = EmbyTransport()
    private let lock = NSLock()
    private var useProxy = false
    // A queued request may still be waiting for a slot or a disk read when
    // proxy settings change. Retire a proxy only after its last borrower leaves.
    final class Route: Sendable {
        fileprivate let session: URLSession
        private let owned: Bool

        init(_ session: URLSession, owned: Bool = false) {
            self.session = session
            self.owned = owned
        }

        deinit {
            if owned { session.finishTasksAndInvalidate() }
        }
    }

    private var routes: [ObjectIdentifier: (String, Route)] = [:]
    func configure(proxy: Bool) { lock.withLock { useProxy = proxy } }

    func route(for url: URL, system: URLSession, direct: URLSession) -> Route {
        guard lock.withLock({ useProxy }), system !== direct,
              !SystemProxyDetector.bypassesProxy(url),
              let raw = SystemProxyDetector.mpvCompatibleHTTPProxy(SystemProxyDetector.currentProxyURL())
        else { return Route(direct) }
        // Mirror mpv's selected HTTP endpoint for both HTTP and HTTPS requests.
        // Leave proxy authentication and HTTPS proxy negotiation to the system.
        guard let proxy = URL(string: raw), proxy.scheme?.lowercased() == "http",
              let host = proxy.host, proxy.user == nil, proxy.password == nil else { return Route(system) }
        return lock.withLock {
            let key = ObjectIdentifier(system)
            if let cached = routes[key], cached.0 == raw { return cached.1 }
            let config = system.configuration
            let port = proxy.port ?? 80
            config.connectionProxyDictionary = [
                kCFNetworkProxiesHTTPEnable as String: 1, kCFNetworkProxiesHTTPProxy as String: host,
                kCFNetworkProxiesHTTPPort as String: port, kCFNetworkProxiesHTTPSEnable as String: 1,
                kCFNetworkProxiesHTTPSProxy as String: host, kCFNetworkProxiesHTTPSPort as String: port
            ]
            let route = Route(URLSession(configuration: config), owned: true)
            routes[key] = (raw, route)
            return route
        }
    }

    static func directSession(_ system: URLSession) -> URLSession {
        let cfg = system.configuration
        cfg.connectionProxyDictionary = [:]
        return URLSession(configuration: cfg)
    }
}

// Each request owns its trust exception. Never forward server credentials on
// a cross-origin redirect. Only public GETs and HEAD probes may follow one.
final class OriginPolicy: NSObject, URLSessionTaskDelegate, Sendable {
    let origin: URL
    let allowSelfSigned: Bool
    let allowsPublicRedirect: Bool

    init(_ origin: URL, allowSelfSigned: Bool, allowsPublicRedirect: Bool = false) {
        self.origin = origin
        self.allowSelfSigned = allowSelfSigned
        self.allowsPublicRedirect = allowsPublicRedirect
    }

    func urlSession(_ session: URLSession, task: URLSessionTask, didReceive challenge: URLAuthenticationChallenge,
                    completionHandler: @escaping (URLSession.AuthChallengeDisposition, URLCredential?) -> Void) {
        let space = challenge.protectionSpace
        if allowSelfSigned, space.authenticationMethod == NSURLAuthenticationMethodServerTrust,
           origin.scheme?.lowercased() == "https", space.host.lowercased() == origin.host?.lowercased(),
           space.port == (origin.port ?? 443), let trust = space.serverTrust {
            completionHandler(.useCredential, URLCredential(trust: trust))
        } else {
            completionHandler(.performDefaultHandling, nil)
        }
    }

    func redirected(_ request: URLRequest, from source: URL?) -> URLRequest? {
        guard let url = request.url, let source, let targetHost = url.host, !targetHost.isEmpty,
              url.user == nil, url.password == nil,
              !(source.scheme?.lowercased() == "https" && url.scheme?.lowercased() == "http") else { return nil }
        if SystemProxyDetector.isLocalOrPrivateHost(targetHost),
           (!SystemProxyDetector.isLocalOrPrivateHost(origin.host ?? "")
            || !SystemProxyDetector.isLocalOrPrivateHost(source.host ?? "")) { return nil }
        let sameOriginAsSource = EmbyClient.isSameOrigin(url, source)
        let sameOriginAsRoot = EmbyClient.isSameOrigin(url, origin)
        let upgradedFromRoot = EmbyClient.isSameHostHTTPSUpgrade(from: origin, to: url)

        // Preserve headers only when staying on the trusted origin or upgrading the same origin host http:80 -> https:443
        if sameOriginAsSource && (sameOriginAsRoot || upgradedFromRoot) {
            return request
        }
        if EmbyClient.isSameHostHTTPSUpgrade(from: source, to: url),
           upgradedFromRoot {
            return request
        }

        guard allowsPublicRedirect, request.httpMethod == "GET" || request.httpMethod == "HEAD" else { return nil }
        if url.scheme?.lowercased() != "https" {
            // Only allow a port change on the very same LAN host. Never downgrade
            // an HTTPS hop or forward the original account's query credentials.
            guard origin.scheme?.lowercased() == "http", source.scheme?.lowercased() == "http", url.scheme?.lowercased() == "http",
                  let host = origin.host?.lowercased(),
                  SystemProxyDetector.isLocalOrPrivateHost(host, unicastOnly: true),
                  source.host?.lowercased() == host, url.host?.lowercased() == host else { return nil }
        }
        let sensitive = ["api_key", "x-emby-token", "token", "access_token"]
        let secrets = URLComponents(url: origin, resolvingAgainstBaseURL: false)?.queryItems?
            .filter { sensitive.contains($0.name.lowercased()) }
            .compactMap(\.value)
            .filter { !$0.isEmpty } ?? []
        if let items = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems,
           items.contains(where: {
               secrets.contains($0.value ?? "") ||
                   (url.scheme?.lowercased() == "http" && sensitive.contains($0.name.lowercased()))
           }) { return nil }
        var clean = URLRequest(url: url)
        clean.httpMethod = request.httpMethod
        return clean
    }

    func urlSession(_ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse,
                    newRequest request: URLRequest, completionHandler: @escaping (URLRequest?) -> Void) {
        completionHandler(redirected(request, from: response.url))
    }
}

// The session serializes callbacks for this one task. Reject oversized bodies
// even when Content-Length is absent or the server expands compressed data.
final class LimitedTransfer: NSObject, URLSessionDataDelegate, @unchecked Sendable {
    static let maximumBytes = 16 * 1024 * 1024
    private let policy: OriginPolicy
    private let limit: Int
    private var response: URLResponse?
    private var tooLarge = false
    private var data = Data()
    private var accepted = false
    private var completion: CheckedContinuation<(Data, URLResponse), Error>?
    private let startLock = NSLock()
    private var started = false

    init(_ policy: OriginPolicy, limit: Int = LimitedTransfer.maximumBytes) {
        self.policy = policy
        self.limit = limit
    }

    func fetch(_ request: URLRequest, via route: EmbyTransport.Route) async throws -> (Data, URLResponse) {
        defer { withExtendedLifetime(route) {} }
        return try await fetch(request, in: route.session)
    }

    func fetch(_ request: URLRequest, in session: URLSession) async throws -> (Data, URLResponse) {
        let task = session.dataTask(with: request)
        task.delegate = self
        return try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { continuation in
                startLock.withLock {
                    completion = continuation
                    started = true
                    if Task.isCancelled { task.cancel() } else { task.resume() }
                }
            }
        } onCancel: {
            if self.startLock.withLock({ self.started }) { task.cancel() }
        }
    }

    func urlSession(_ session: URLSession, task: URLSessionTask, didReceive challenge: URLAuthenticationChallenge,
                    completionHandler: @escaping (URLSession.AuthChallengeDisposition, URLCredential?) -> Void) {
        policy.urlSession(session, task: task, didReceive: challenge, completionHandler: completionHandler)
    }

    func urlSession(_ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse,
                    newRequest request: URLRequest, completionHandler: @escaping (URLRequest?) -> Void) {
        completionHandler(policy.redirected(request, from: response.url))
    }

    func urlSession(_ session: URLSession, dataTask: URLSessionDataTask, didReceive response: URLResponse,
                    completionHandler: @escaping (URLSession.ResponseDisposition) -> Void) {
        self.response = response
        tooLarge = response.expectedContentLength > Int64(limit)
        accepted = !tooLarge
        completionHandler(accepted ? .allow : .cancel)
    }

    func urlSession(_ session: URLSession, dataTask: URLSessionDataTask, didReceive chunk: Data) {
        guard accepted, chunk.count <= limit - data.count else {
            tooLarge = true
            accepted = false
            dataTask.cancel()
            return
        }
        data.append(chunk)
    }

    func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: Error?) {
        if tooLarge {
            completion?.resume(throwing: URLError(.dataLengthExceedsMaximum))
        } else if let error {
            completion?.resume(throwing: error)
        } else if let response, accepted {
            completion?.resume(returning: (data, response))
        } else {
            completion?.resume(throwing: URLError(.badServerResponse))
        }
        completion = nil
    }
}

private actor ImageSlots {
    private var free = 4
    private var pending: [CheckedContinuation<Void, Never>] = []

    func enter() async {
        if free > 0 { free -= 1; return }
        await withCheckedContinuation { pending.append($0) }
    }

    func leave() {
        if pending.isEmpty { free += 1 } else { pending.removeFirst().resume() }
    }
}

final class LuminoImageCache: @unchecked Sendable {
    static let shared = LuminoImageCache()

    private let memoryCache = NSCache<NSString, NSImage>()
    private let diskDirectory: URL
    private let standardSession: URLSession
    private let directSession: URLSession
    private let lock = NSLock()
    private let ioQueue = DispatchQueue(label: "com.lumino.imagecache.io", qos: .utility)
    private let decodeQueue = DispatchQueue(label: "com.lumino.imagecache.decode", qos: .userInitiated, attributes: .concurrent)

    private let slots = ImageSlots()
    private struct Flight {
        var users = 1
        let id: UUID
        let task: Task<NSImage?, Never>
    }
    private var inFlight: [String: Flight] = [:]
    private var cacheGeneration: UInt64 = 0
    private var diskBytes: Int64 = 0
    private var recentlyUsed = Set<URL>()
    private let maxDiskBytes: Int64 = 512 * 1024 * 1024 // 512 MiB LRU disk cap (P1-15)

    init(directory: URL? = nil, session: URLSession? = nil) {
        memoryCache.countLimit = 800
        // Accurate decoded bitmap cost budget (bytesPerRow * height)
        memoryCache.totalCostLimit = 160 * 1024 * 1024

        let caches = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask).first
            ?? URL(fileURLWithPath: NSTemporaryDirectory())
        diskDirectory = directory ?? caches.appendingPathComponent("Lumino/ImageCache", isDirectory: true)
        try? FileManager.default.createDirectory(at: diskDirectory, withIntermediateDirectories: true)

        let cfg = URLSessionConfiguration.ephemeral
        cfg.httpCookieStorage = nil
        cfg.urlCredentialStorage = nil
        cfg.timeoutIntervalForRequest = 15
        cfg.urlCache = nil
        standardSession = session ?? URLSession(configuration: cfg)
        directSession = session ?? EmbyTransport.directSession(standardSession)

        // Lazy startup disk trim in background
        ioQueue.async { [weak self] in
            self?.trimDiskCacheIfNeededOnIOQueue()
        }
    }

    func cachedImage(for key: String) -> NSImage? {
        memoryCache.object(forKey: key as NSString)
    }

    func loadImage(
        url: URL,
        headers: [String: String] = [:],
        allowInsecureTLS: Bool = false,
        maxPixelSize: Int = 960
    ) async -> NSImage? {
        let fileName = Self.resourceKey(url, headers: headers, insecure: allowInsecureTLS)
        let memKey = "\(fileName)|\(maxPixelSize)"
        let (startGeneration, memoryHit) = lock.withLock {
            (cacheGeneration, memoryCache.object(forKey: memKey as NSString))
        }
        if let memoryHit { return memoryHit }
        let diskURL = diskDirectory.appendingPathComponent(fileName)

        let flight: Flight? = lock.withLock {
            guard cacheGeneration == startGeneration, !Task.isCancelled else { return nil }
            if inFlight[memKey] != nil {
                inFlight[memKey]?.users += 1
                return inFlight[memKey]
            }
            let gen = startGeneration
            let flightID = UUID()
            let task = Task<NSImage?, Never> { [weak self] in
                defer {
                    self?.removeInFlight(key: memKey, id: flightID)
                }
                guard let self, !Task.isCancelled else { return nil }
                let slots = self.slots
                await slots.enter()
                defer { Task { await slots.leave() } }
                guard !Task.isCancelled else { return nil }
                if let image = await self.readCached(diskURL, key: memKey, pixels: maxPixelSize, generation: gen) {
                    return image
                }
                guard !Task.isCancelled else { return nil }
                var req = URLRequest(url: url)
                req.setValue("Lumino/1.0", forHTTPHeaderField: "User-Agent")
                for (k, v) in headers {
                    req.setValue(v, forHTTPHeaderField: k)
                }
                let route = EmbyTransport.shared.route(for: url, system: self.standardSession, direct: self.directSession)
                let transfer = LimitedTransfer(OriginPolicy(url, allowSelfSigned: allowInsecureTLS, allowsPublicRedirect: true))
                guard let (data, response) = try? await transfer.fetch(req, via: route),
                      (200..<300).contains((response as? HTTPURLResponse)?.statusCode ?? 0),
                      !Task.isCancelled else { return nil }
                let decodeQ = self.decodeQueue
                let decoded: (image: NSImage, cost: Int)? = await withCheckedContinuation { cont in
                    decodeQ.async {
                        cont.resume(returning: Self.decodeDownsampled(data: data, maxPixelSize: maxPixelSize))
                    }
                }
                guard let decoded, !Task.isCancelled else {
                    return nil
                }

                // Prevent post-clear in-flight tasks from refilling cleared memory or disk cache (P1-15)
                let committed = self.lock.withLock {
                    guard self.cacheGeneration == gen, self.inFlight[memKey]?.id == flightID else { return false }
                    self.memoryCache.setObject(decoded.image, forKey: memKey as NSString, cost: decoded.cost)
                    return true
                }
                guard committed else { return nil }
                self.ioQueue.async { [weak self] in
                    guard let self else { return }
                    let validBeforeWrite = self.lock.withLock { self.cacheGeneration == gen }
                    guard validBeforeWrite else { return }
                    let oldSize = (try? diskURL.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0
                    guard (try? data.write(to: diskURL, options: .atomic)) != nil else { return }
                    self.diskBytes += Int64(data.count - oldSize)
                    if self.diskBytes > self.maxDiskBytes { self.trimDiskCacheIfNeededOnIOQueue() }
                }
                return decoded.image
            }
            inFlight[memKey] = Flight(id: flightID, task: task)
            return inFlight[memKey]
        }
        guard let flight else { return nil }
        return await withTaskCancellationHandler {
            let image = await flight.task.value
            return Task.isCancelled ? nil : image
        } onCancel: {
            let last = self.lock.withLock {
                guard self.inFlight[memKey]?.id == flight.id else { return false }
                self.inFlight[memKey]?.users -= 1
                guard self.inFlight[memKey]?.users == 0 else { return false }
                self.inFlight.removeValue(forKey: memKey)
                return true
            }
            if last { flight.task.cancel() }
        }
    }

    // Disk lookup and decode share the same flight as the network miss.
    private func readCached(_ url: URL, key: String, pixels: Int, generation: UInt64) async -> NSImage? {
        let decoded: (image: NSImage, cost: Int)? = await withCheckedContinuation { continuation in
            ioQueue.async {
                guard self.lock.withLock({ self.cacheGeneration == generation }),
                      let size = try? url.resourceValues(forKeys: [.fileSizeKey]).fileSize,
                      size <= LimitedTransfer.maximumBytes,
                      let data = try? Data(contentsOf: url) else {
                    continuation.resume(returning: nil)
                    return
                }
                self.recentlyUsed.insert(url)
                if self.recentlyUsed.count >= 32 { self.flushAccessTimes() }
                self.decodeQueue.async {
                    continuation.resume(returning: Self.decodeDownsampled(data: data, maxPixelSize: pixels))
                }
            }
        }
        guard let decoded, !Task.isCancelled else { return nil }
        return lock.withLock {
            guard cacheGeneration == generation else { return nil }
            memoryCache.setObject(decoded.image, forKey: key as NSString, cost: decoded.cost)
            return decoded.image
        }
    }

    private func flushAccessTimes() {
        let now = Date()
        for url in recentlyUsed {
            try? FileManager.default.setAttributes([.modificationDate: now], ofItemAtPath: url.path)
        }
        recentlyUsed.removeAll(keepingCapacity: true)
    }

    private func removeInFlight(key: String, id: UUID) {
        lock.withLock {
            guard inFlight[key]?.id == id else { return }
            inFlight.removeValue(forKey: key)
        }
    }

    func clearDiskCacheAsync() async {
        await withCheckedContinuation { (cont: CheckedContinuation<Void, Never>) in
            let active = lock.withLock {
                cacheGeneration &+= 1
                let tasks = inFlight.values.map(\.task)
                inFlight.removeAll()
                memoryCache.removeAllObjects()
                // Enqueue deletion before a request in the new generation can enqueue its read.
                ioQueue.async {
                    try? FileManager.default.removeItem(at: self.diskDirectory)
                    try? FileManager.default.createDirectory(at: self.diskDirectory, withIntermediateDirectories: true)
                    self.diskBytes = 0
                    self.recentlyUsed.removeAll()
                    cont.resume()
                }
                return tasks
            }
            active.forEach { $0.cancel() }
        }
    }

    func diskCacheSizeStringAsync() async -> String {
        await withCheckedContinuation { cont in
            ioQueue.async { [weak self] in
                guard let self else {
                    cont.resume(returning: "0 KB")
                    return
                }
                cont.resume(returning: self.computeDiskCacheSizeStringOnIOQueue())
            }
        }
    }

    private func computeDiskCacheSizeStringOnIOQueue() -> String {
        let fm = FileManager.default
        guard let files = try? fm.contentsOfDirectory(at: diskDirectory, includingPropertiesForKeys: [.fileSizeKey]) else {
            return "0 KB"
        }
        var total: Int64 = 0
        for file in files {
            if let size = try? file.resourceValues(forKeys: [.fileSizeKey]).fileSize {
                total += Int64(size)
            }
        }
        return ByteCountFormatter.string(fromByteCount: total, countStyle: .file)
    }

    private func trimDiskCacheIfNeededOnIOQueue() {
        flushAccessTimes()
        let fm = FileManager.default
        let keys: [URLResourceKey] = [.fileSizeKey, .contentModificationDateKey, .contentAccessDateKey]
        guard let urls = try? fm.contentsOfDirectory(at: diskDirectory, includingPropertiesForKeys: keys) else { return }

        var entries: [(url: URL, size: Int64, lastUsed: Date)] = []
        var totalBytes: Int64 = 0
        for u in urls {
            guard let vals = try? u.resourceValues(forKeys: Set(keys)),
                  let size = vals.fileSize else { continue }
            let sz = Int64(size)
            let lastUsed = vals.contentModificationDate ?? vals.contentAccessDate ?? .distantPast
            entries.append((u, sz, lastUsed))
            totalBytes += sz
        }

        defer { diskBytes = totalBytes }
        guard totalBytes > maxDiskBytes else { return }
        // Evict oldest files down to 80% of cap
        let targetBytes = Int64(Double(maxDiskBytes) * 0.8)
        entries.sort { $0.lastUsed < $1.lastUsed }
        for item in entries {
            if totalBytes <= targetBytes { break }
            if (try? fm.removeItem(at: item.url)) != nil {
                totalBytes -= item.size
            }
        }
    }

    /// Downsamples via ImageIO to target pixel cap and reports accurate decoded bitmap memory cost (bytesPerRow * height).
    private static func decodeDownsampled(data: Data, maxPixelSize: Int) -> (image: NSImage, cost: Int)? {
        let sourceOpts: [CFString: Any] = [kCGImageSourceShouldCache: false]
        guard let src = CGImageSourceCreateWithData(data as CFData, sourceOpts as CFDictionary) else {
            if let fallback = NSImage(data: data) {
                let approxCost = max(data.count * 4, 65536)
                return (fallback, approxCost)
            }
            return nil
        }

        let thumbOpts: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceShouldCacheImmediately: true,
            kCGImageSourceThumbnailMaxPixelSize: max(64, maxPixelSize)
        ]

        guard let cgImage = CGImageSourceCreateThumbnailAtIndex(src, 0, thumbOpts as CFDictionary)
            ?? CGImageSourceCreateImageAtIndex(src, 0, nil) else {
            return nil
        }

        let cost = max(1, cgImage.bytesPerRow * cgImage.height)
        let nsImage = NSImage(cgImage: cgImage, size: NSSize(width: cgImage.width, height: cgImage.height))
        return (nsImage, cost)
    }

    // Use the same identity in the view, memory, coalescing and disk layers.
    // Never persist raw authorization headers or reuse the old URL-only namespace.
    static func resourceKey(_ url: URL, headers: [String: String], insecure: Bool) -> String {
        var input = Data([insecure ? 1 : 0])
        func append(_ value: String) {
            input.append(contentsOf: "\(value.utf8.count):".utf8)
            input.append(contentsOf: value.utf8)
        }
        append(url.absoluteString)
        for name in headers.keys.sorted() {
            append(name.lowercased())
            append(headers[name] ?? "")
        }
        return Data(SHA256.hash(data: input)).base64EncodedString()
            .replacingOccurrences(of: "/", with: "_")
    }
}

struct CachedRemoteImage<Placeholder: View>: View {
    let url: URL?
    var headers: [String: String] = [:]
    var allowInsecureTLS: Bool = false
    var contentMode: ContentMode = .fill
    var maxPixelSize: Int = 960
    @ViewBuilder var placeholder: () -> Placeholder

    @State private var image: NSImage?
    @State private var loadedKey: String?

    var body: some View {
        let cacheKey = url.map {
            LuminoImageCache.resourceKey($0, headers: headers, insecure: allowInsecureTLS) + "|\(maxPixelSize)"
        } ?? ""
        // Synchronous RAM-cache lookup avoids placeholder flash and .task churn when scrolling back
        let displayImage: NSImage? = {
            if let image, loadedKey == cacheKey {
                return image
            }
            guard !cacheKey.isEmpty else { return nil }
            return LuminoImageCache.shared.cachedImage(for: cacheKey)
        }()

        ZStack {
            if let displayImage {
                Image(nsImage: displayImage)
                    .resizable()
                    .aspectRatio(contentMode: contentMode)
            } else {
                placeholder()
            }
        }
        .task(id: cacheKey) {
            guard let url, !cacheKey.isEmpty else {
                if image != nil { image = nil }
                loadedKey = nil
                return
            }
            let key = cacheKey
            if let cached = LuminoImageCache.shared.cachedImage(for: key) {
                if loadedKey != key || image !== cached {
                    image = cached
                    loadedKey = key
                }
                return
            }
            if loadedKey != key {
                image = nil
            }
            let fetched = await LuminoImageCache.shared.loadImage(
                url: url,
                headers: headers,
                allowInsecureTLS: allowInsecureTLS,
                maxPixelSize: maxPixelSize
            )
            if !Task.isCancelled {
                image = fetched
                loadedKey = key
            }
        }
    }
}
