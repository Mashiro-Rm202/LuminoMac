import Foundation
import AppKit

/// Lightweight, credential-sanitizing diagnostic logger writing playback events and libmpv/FFmpeg errors
/// to `~/Library/Logs/Lumino/playback.log` (with automatic 1 MiB rotation).
final class PlaybackLogger: @unchecked Sendable {
    static let shared = PlaybackLogger()

    private let ioQueue = DispatchQueue(label: "com.lumino.playback.logger", qos: .utility)
    private let maxLogBytes: UInt64 = 1_048_576 // 1 MiB cap

    let logDirectoryURL: URL
    let logFileURL: URL
    private let rotatedLogFileURL: URL

    // Never retain URL userinfo, signed paths, queries, or fragments in raw mpv diagnostics.
    private static let urlRegex = try? NSRegularExpression(pattern: #"(?i)\b(?:https?|rtmps?|rtsps?|socks5h?|luminorange)://[^\s]+"#)
    private static let sensitiveQueryRegex = try? NSRegularExpression(
        pattern: #"(?i)(\b(?:api_key|x-emby-token|token|access_token|sig|lsig|signature|auth|password|pw|x-amz-signature|x-goog-signature)=)[^&\s]+"#
    )
    private static let sensitiveHeaderRegex = try? NSRegularExpression(
        pattern: #"(?i)\b((?:authorization|x-emby-token|x-emby-authorization|cookie)\s*[:=]\s*)[^\r\n]+"#
    )
    private static let statusRegex = try? NSRegularExpression(
        pattern: #"(?i)\bhttp(?:/\d+(?:\.\d+)?)?\s+(?:error\s+|status[: ]+)?([45]\d{2})\b"#
    )

    private static func status(_ text: String) -> Int? {
        guard let match = statusRegex?.firstMatch(in: text, range: NSRange(text.startIndex..., in: text)),
              let range = Range(match.range(at: 1), in: text) else { return nil }
        return Int(text[range])
    }

    init(directory: URL? = nil) {
        let baseDir: URL
        if let directory {
            baseDir = directory
        } else {
            let logsDir = FileManager.default.urls(for: .libraryDirectory, in: .userDomainMask).first
                ?? URL(fileURLWithPath: NSTemporaryDirectory())
            baseDir = logsDir.appendingPathComponent("Logs/Lumino", isDirectory: true)
        }
        self.logDirectoryURL = baseDir
        self.logFileURL = baseDir.appendingPathComponent("playback.log")
        self.rotatedLogFileURL = baseDir.appendingPathComponent("playback.prev.log")
    }

    nonisolated static func sanitize(_ raw: String) -> String {
        var text = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else { return "" }
        if let regex = urlRegex {
            text = regex.stringByReplacingMatches(in: text, range: NSRange(text.startIndex..., in: text), withTemplate: "[URL]")
        }
        if let regex = sensitiveQueryRegex {
            let range = NSRange(text.startIndex..., in: text)
            text = regex.stringByReplacingMatches(in: text, range: range, withTemplate: "$1[REDACTED]")
        }
        if let regex = sensitiveHeaderRegex {
            let range = NSRange(text.startIndex..., in: text)
            text = regex.stringByReplacingMatches(in: text, range: range, withTemplate: "$1[REDACTED]")
        }
        if text.count > 420 {
            text = String(text.prefix(420)) + "…"
        }
        return text
    }

    nonisolated static func sanitizedURLSummary(_ url: URL) -> String {
        if url.isFileURL { return "local" }
        return url.scheme?.lowercased() ?? "remote"
    }

    nonisolated static func friendlyHint(for detail: String?) -> String? {
        guard let detail = detail?.trimmingCharacters(in: .whitespacesAndNewlines), !detail.isEmpty else {
            return nil
        }
        let lower = detail.lowercased()
        if status(lower) == 400 || lower.contains("bad request") {
            return "请求被服务器或 302 跳转节点拒绝（HTTP 400），可能是直链签名或参数异常"
        }
        if status(lower) == 403 || lower.contains("forbidden") {
            return "服务器拒绝访问（HTTP 403），可能是防盗链、节点限制或需要代理"
        }
        if status(lower) == 401 || lower.contains("unauthorized") {
            return "认证失败（HTTP 401），请检查媒体源登录状态"
        }
        if status(lower) == 404 || lower.contains("not found") {
            return "视频流地址不存在（HTTP 404），请重试或切换版本"
        }
        if (500...599).contains(status(lower) ?? 0) {
            return "上游服务器或反代节点暂时异常（HTTP 5xx）"
        }
        if lower.contains("timed out") || lower.contains("timeout") {
            return "连接超时，可能是直连不通或目标服务器响应过慢"
        }
        if lower.contains("failed to resolve") || lower.contains("nodename nor servname") || lower.contains("could not resolve") {
            return "域名解析失败，请检查网络连接或代理配置"
        }
        if lower.contains("connection refused") || lower.contains("connection reset") || lower.contains("broken pipe") {
            return "网络连接被拒绝或意外中断"
        }
        if lower.contains("tls") || lower.contains("ssl") || lower.contains("certificate") {
            return "HTTPS/TLS 握手失败，请检查证书信任或代理设置"
        }
        return nil
    }

    nonisolated static func isSpecificNetworkDiagnostic(_ text: String) -> Bool {
        let lower = text.lowercased()
        if status(lower) != nil { return true }
        let markers = [
            "http error", "seek failed", "couldn't seek back",
            "timed out", "timeout", "connection refused", "connection reset",
            "failed to resolve", "nodename nor servname", "tls", "ssl", "certificate",
            "end of file", "invalid data", "no such file", "permission denied", "i/o error"
        ]
        return markers.contains { lower.contains($0) }
    }

    func record(level: String, category: String, message: String) {
        #if LUMINO_CHECKS || LUMINO_RENDER_CHECKS
        return
        #else
        let date = Date()
        ioQueue.async { [weak self] in
            let clean = Self.sanitize(message)
            guard !clean.isEmpty else { return }
            let stamp = Self.isoTimestamp(date)
            let line = "[\(stamp)] [\(level.uppercased())] [\(category)] \(clean)\n"

            self?.appendLineOnQueue(line)
        }
        #endif
    }

    @MainActor
    func openInFinder() {
        let fileURL = logFileURL
        let dirURL = logDirectoryURL
        ioQueue.sync {
            let fm = FileManager.default
            if !fm.fileExists(atPath: dirURL.path) {
                try? fm.createDirectory(at: dirURL, withIntermediateDirectories: true)
            }
            if !fm.fileExists(atPath: fileURL.path) {
                let header = "[\(Self.isoTimestamp())] [INFO] [logger] Lumino 播放诊断日志已初始化\n"
                try? Data(header.utf8).write(to: fileURL, options: .atomic)
            }
        }
        NSWorkspace.shared.activateFileViewerSelecting([fileURL])
    }

    private func appendLineOnQueue(_ line: String) {
        let fm = FileManager.default
        if !fm.fileExists(atPath: logDirectoryURL.path) {
            try? fm.createDirectory(at: logDirectoryURL, withIntermediateDirectories: true)
        }
        if let attrs = try? fm.attributesOfItem(atPath: logFileURL.path),
           let size = attrs[.size] as? UInt64,
           size >= maxLogBytes {
            try? fm.removeItem(at: rotatedLogFileURL)
            try? fm.moveItem(at: logFileURL, to: rotatedLogFileURL)
        }
        guard let data = line.data(using: .utf8) else { return }
        if !fm.fileExists(atPath: logFileURL.path) {
            try? data.write(to: logFileURL, options: .atomic)
            return
        }
        if let handle = try? FileHandle(forWritingTo: logFileURL) {
            defer { try? handle.close() }
            _ = try? handle.seekToEnd()
            try? handle.write(contentsOf: data)
        }
    }

    nonisolated private static func isoTimestamp(_ date: Date = Date()) -> String {
        let f = ISO8601DateFormatter()
        f.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        return f.string(from: date)
    }
}
