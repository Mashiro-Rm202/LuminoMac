import Foundation
import AppKit
import ImageIO
import SwiftUI

// Each request owns its trust exception. Never forward server credentials on
// a cross-origin redirect. Only public image/subtitle GETs may follow one.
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
        guard let url = request.url, let source else { return nil }
        let sameOriginAsSource = EmbyClient.isSameOrigin(url, source)
        let sameOriginAsRoot = EmbyClient.isSameOrigin(url, origin)
        let upgradedFromRoot = EmbyClient.isSameHostHTTPSUpgrade(from: origin, to: url)

        // Preserve headers only when staying on the trusted origin or upgrading the same origin host http:80 -> https:443
        if sameOriginAsSource && (sameOriginAsRoot || upgradedFromRoot) {
            return request
        }
        if EmbyClient.isSameHostHTTPSUpgrade(from: source, to: url),
           upgradedFromRoot,
           url.user == nil, url.password == nil {
            return request
        }

        guard allowsPublicRedirect, url.scheme?.lowercased() == "https",
              url.user == nil, url.password == nil else { return nil }
        return URLRequest(url: url)
    }

    func urlSession(_ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse,
                    newRequest request: URLRequest, completionHandler: @escaping (URLRequest?) -> Void) {
        completionHandler(redirected(request, from: response.url))
    }
}

final class LuminoImageCache: @unchecked Sendable {
    static let shared = LuminoImageCache()

    private let memoryCache = NSCache<NSString, NSImage>()
    private let diskDirectory: URL
    private let standardSession: URLSession
    private let lock = NSLock()
    private let ioQueue = DispatchQueue(label: "com.lumino.imagecache.io", qos: .utility)
    private let decodeQueue = DispatchQueue(label: "com.lumino.imagecache.decode", qos: .userInitiated, attributes: .concurrent)

    private struct Flight {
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
        let memKey = "\(url.absoluteString)|\(maxPixelSize)"
        let (startGeneration, memoryHit) = lock.withLock {
            (cacheGeneration, memoryCache.object(forKey: memKey as NSString))
        }
        if let memoryHit { return memoryHit }
        let fileName = Self.hashKey(url.absoluteString)
        let diskURL = diskDirectory.appendingPathComponent(fileName)

        let existingTask: Task<NSImage?, Never>? = lock.withLock {
            guard cacheGeneration == startGeneration, !Task.isCancelled else { return nil }
            if let running = inFlight[memKey] { return running.task }
            let gen = startGeneration
            let flightID = UUID()
            let session = standardSession
            let task = Task<NSImage?, Never> { [weak self] in
                defer {
                    self?.removeInFlight(key: memKey, id: flightID)
                }
                guard let self, !Task.isCancelled else { return nil }
                if let image = await self.readCached(diskURL, key: memKey, pixels: maxPixelSize, generation: gen) {
                    return image
                }
                guard !Task.isCancelled else { return nil }
                var req = URLRequest(url: url)
                req.setValue("Lumino/1.0", forHTTPHeaderField: "User-Agent")
                for (k, v) in headers {
                    req.setValue(v, forHTTPHeaderField: k)
                }
                guard let (data, resp) = try? await session.data(for: req, delegate: OriginPolicy(url, allowSelfSigned: allowInsecureTLS, allowsPublicRedirect: true)),
                      let http = resp as? HTTPURLResponse,
                      (200..<300).contains(http.statusCode),
                      !Task.isCancelled else {
                    return nil
                }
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
            return task
        }

        return await existingTask?.value
    }

    // Disk lookup and decode share the same flight as the network miss.
    private func readCached(_ url: URL, key: String, pixels: Int, generation: UInt64) async -> NSImage? {
        let decoded: (image: NSImage, cost: Int)? = await withCheckedContinuation { continuation in
            ioQueue.async {
                guard self.lock.withLock({ self.cacheGeneration == generation }),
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

    private static func hashKey(_ s: String) -> String {
        var h: UInt64 = 14695981039346656037
        for b in s.utf8 {
            h ^= UInt64(b)
            h &*= 1099511628211
        }
        return String(format: "%016llx", h)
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

    private var cacheKey: String {
        guard let url else { return "" }
        return "\(url.absoluteString)|\(maxPixelSize)"
    }

    var body: some View {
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
