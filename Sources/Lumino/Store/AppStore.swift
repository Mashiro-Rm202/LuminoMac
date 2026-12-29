import Foundation
import SwiftUI

private enum StoreReadError: LocalizedError {
    case unsupported, newerBackup, invalid, partialBackup, incomplete
    var errorDescription: String? {
        switch self {
        case .unsupported: return "配置版本不受支持，请使用对应版本的 Lumino 打开"
        case .newerBackup: return "备份使用了更高版本的配置格式，请检查主文件与备份，避免覆盖受保护的凭证。"
        case .invalid: return "配置中没有可识别的数据"
        case .incomplete: return "配置缺少完整数据区，未找到可安全补齐的备份。请先保留并检查原文件。"
        case .partialBackup: return "备份中有损坏条目"
        }
    }
}

struct PersistedStore: Codable {
    var schemaVersion: Int = 2
    var credentialID: UUID?
    var servers: [EmbyServer] = []
    var activeServerId: UUID?
    var preferences: AppPreferences = AppPreferences()
    var history: [WatchHistoryEntry] = []
    var localFavorites: [WatchHistoryEntry] = []
    var recentSearches: [String] = []

    // Non-encoded diagnostic counter for partial array recovery
    var droppedCorruptItemCount: Int = 0
    var missingSections = Set<CodingKeys>()

    // An explicit empty array is a user choice. Only recover absent sections.
    mutating func restoreMissingSections(from backup: PersistedStore) {
        if missingSections.contains(.servers) {
            servers = backup.servers
            activeServerId = backup.activeServerId
        }
        if missingSections.contains(.history) { history = backup.history }
        if missingSections.contains(.localFavorites) { localFavorites = backup.localFavorites }
        if missingSections.contains(.recentSearches) { recentSearches = backup.recentSearches }
        if missingSections.contains(.preferences) { preferences = backup.preferences }
        missingSections.removeAll()
    }

    enum CodingKeys: String, CodingKey {
        case schemaVersion, credentialID, servers, activeServerId, preferences, history, localFavorites, recentSearches
    }

    init(
        schemaVersion: Int = 2,
        servers: [EmbyServer] = [],
        activeServerId: UUID? = nil,
        preferences: AppPreferences = AppPreferences(),
        history: [WatchHistoryEntry] = [],
        localFavorites: [WatchHistoryEntry] = [],
        recentSearches: [String] = []
    ) {
        self.schemaVersion = schemaVersion
        self.servers = servers
        self.activeServerId = activeServerId
        self.preferences = preferences
        self.history = history
        self.localFavorites = localFavorites
        self.recentSearches = recentSearches
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        schemaVersion = c.contains(.schemaVersion) ? try c.decode(Int.self, forKey: .schemaVersion) : 1
        guard (1...3).contains(schemaVersion) else { throw StoreReadError.unsupported }
        guard c.allKeys.contains(where: { $0 != .schemaVersion && $0 != .activeServerId }) else {
            throw StoreReadError.invalid
        }

        if schemaVersion == 3 {
            credentialID = try c.decode(UUID.self, forKey: .credentialID)
        } else if c.contains(.credentialID) {
            throw CredentialError.mismatch
        }
        if schemaVersion >= 2 {
            let required: Set<CodingKeys> = [.servers, .preferences, .history, .localFavorites, .recentSearches]
            missingSections = required.subtracting(c.allKeys)
        }
        let decodedServers = c.contains(.servers) ? try c.decode(LossyArray<EmbyServer>.self, forKey: .servers) : LossyArray()
        servers = decodedServers.elements

        activeServerId = c.decodeLossy(UUID?.self, forKey: .activeServerId, default: nil)
        preferences = c.contains(.preferences) ? try c.decode(AppPreferences.self, forKey: .preferences) : AppPreferences()

        let decodedHistory = c.contains(.history) ? try c.decode(LossyArray<WatchHistoryEntry>.self, forKey: .history) : LossyArray()
        history = decodedHistory.elements

        let decodedLocalFavs = c.contains(.localFavorites) ? try c.decode(LossyArray<WatchHistoryEntry>.self, forKey: .localFavorites) : LossyArray()
        localFavorites = decodedLocalFavs.elements

        recentSearches = c.contains(.recentSearches) ? try c.decode([String].self, forKey: .recentSearches) : []
        droppedCorruptItemCount = decodedServers.droppedCount + decodedHistory.droppedCount + decodedLocalFavs.droppedCount
    }

    func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(schemaVersion, forKey: .schemaVersion)
        try c.encodeIfPresent(credentialID, forKey: .credentialID)
        try c.encode(servers, forKey: .servers)
        try c.encodeIfPresent(activeServerId, forKey: .activeServerId)
        try c.encode(preferences, forKey: .preferences)
        try c.encode(history, forKey: .history)
        try c.encode(localFavorites, forKey: .localFavorites)
        try c.encode(recentSearches, forKey: .recentSearches)
    }
}

private final class StoreDiskWriter: @unchecked Sendable {
    let storeURL: URL
    let backupStoreURL: URL
    private let saveQueue = DispatchQueue(label: "com.lumino.store.save", qos: .utility)
    private let lock = NSLock()
    private var pendingSnapshot: PersistedStore?
    private var isSaveScheduled = false

    private let vault: CredentialVault

    func hydrate(_ snapshot: inout PersistedStore) throws {
        try saveQueue.sync { try vault.hydrate(&snapshot) }
    }

    func verify(_ snapshot: PersistedStore) throws {
        try saveQueue.sync { try vault.verify(snapshot) }
    }

    init(storeURL: URL, backupStoreURL: URL, credentials: CredentialStorage) {
        vault = CredentialVault(credentials)
        self.storeURL = storeURL
        self.backupStoreURL = backupStoreURL
    }

    func enqueue(_ snapshot: PersistedStore, immediate: Bool, onError: @escaping @Sendable (String) -> Void) {
        let shouldSchedule: Bool = lock.withLock {
            pendingSnapshot = snapshot
            if isSaveScheduled && !immediate {
                return false
            }
            isSaveScheduled = true
            return true
        }
        guard shouldSchedule else { return }
        saveQueue.async {
            self.drain(onError: onError)
        }
    }

    // Invoked only by AppStore on the main actor. No pending callback can consume
    // the final snapshot and hide its error from applicationShouldTerminate.
    func flushSync(_ snapshot: PersistedStore) throws {
        lock.withLock { pendingSnapshot = nil }
        try saveQueue.sync { try persist(snapshot) }
    }

    private func persist(_ snapshot: PersistedStore) throws {
        let disk = try vault.prepare(snapshot)
        let data = try JSONEncoder().encode(disk)
        try Self.writeRestrictedData(data, to: storeURL)
        do {
            try Self.writeRestrictedData(data, to: backupStoreURL)
            vault.didSaveBoth(disk, directory: storeURL.deletingLastPathComponent())
        } catch {
            throw NSError(domain: "Lumino.Store", code: 2, userInfo: [
                NSLocalizedDescriptionKey: "主配置已写入，更新备份失败：\(error.localizedDescription)"
            ])
        }
    }

    private func drain(onError: (@Sendable (String) -> Void)?) {
        while true {
            let next: PersistedStore? = lock.withLock {
                if let snap = pendingSnapshot {
                    pendingSnapshot = nil
                    return snap
                } else {
                    isSaveScheduled = false
                    return nil
                }
            }
            guard let snapshot = next else { break }
            do { try persist(snapshot) }
            catch { onError?(error.localizedDescription) }
        }
    }

    static func writeRestrictedData(_ data: Data, to url: URL) throws {
        // Restrict the temporary inode before publishing it, including recovery copies.
        let tmp = url.deletingLastPathComponent().appendingPathComponent(".\(UUID().uuidString).tmp")
        try data.write(to: tmp, options: .withoutOverwriting)
        defer { try? FileManager.default.removeItem(at: tmp) }
        try applyOwnerOnlyPermissions(to: tmp)
        guard rename(tmp.path, url.path) == 0 else { throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO) }
    }

    static func applyOwnerOnlyPermissions(to url: URL) throws {
        try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: url.path)
    }
}

@MainActor
final class AppStore: ObservableObject {
    @Published var selectedTab: SidebarTab = .home
    @Published var servers: [EmbyServer] = []
    @Published var activeServerId: UUID?
    @Published var preferences: AppPreferences = AppPreferences() {
        didSet {
            if oldValue.embyUseSystemProxy != preferences.embyUseSystemProxy {
                EmbyTransport.shared.configure(proxy: preferences.embyUseSystemProxy)
            }
        }
    }
    @Published var history: [WatchHistoryEntry] = []
    @Published var localFavorites: [WatchHistoryEntry] = []
    @Published var recentSearches: [String] = []

    // Store persistence health & recovery guard (P0-02 / P0-03)
    @Published private(set) var protectsCredentials = false
    @Published var isStoreWriteBlocked: Bool = false
    @Published var storeRecoveryMessage: String?

    // Navigation & active playback
    @Published var selectedDetailItem: EmbyMediaItem?
    @Published var detailStack: [EmbyMediaItem] = []
    @Published var activePlayback: PlaybackRequest?
    @Published var isPreparingPlayback: Bool = false
    @Published var isOpenStreamSheetPresented: Bool = false
    @Published var toastMessage: String?

    // Persistent in-memory search session (survives DetailView navigation)
    let searchSession = SearchSession()

    // Cached server content
    @Published var libraries: [EmbyLibraryViewItem] = []
    @Published var resumeItems: [EmbyMediaItem] = []
    @Published var latestByLibrary: [(library: EmbyLibraryViewItem, items: [EmbyMediaItem])] = []
    @Published var heroItems: [EmbyMediaItem] = []
    @Published var favoriteItems: [EmbyMediaItem] = []
    @Published var selectedLibraryId: String?
    @Published private(set) var hasMoreFavorites = false
    @Published private(set) var loadingFavorites = false
    @Published private(set) var favoritesError: String?
    private var favoriteOffset = 0
    @Published var isLoadingHome: Bool = false
    @Published var homeError: String?

    private let client: EmbyClient
    private let storeFolderURL: URL
    private let storeURL: URL
    private let backupStoreURL: URL
    private let diskWriter: StoreDiskWriter

    private var toastTask: Task<Void, Never>?
    private var homeRefreshTask: Task<Void, Never>?
    private var homeRefreshVersion: Int = 0
    private var favoritesRefreshVersion: Int = 0
    static let checkpointPlayback = Notification.Name("Lumino.checkpointPlayback")
    static let finishingPlayback = Notification.Name("Lumino.finishingPlayback")
    private(set) var pendingReport: Task<Void, Never>?
    private var reportVersion: UInt64 = 0

    private var latestProgress: [UUID: @MainActor () async -> Void] = [:]

    func enqueueProgress(id: UUID, _ work: @escaping @MainActor () async -> Void) {
        let queued = latestProgress.updateValue(work, forKey: id) != nil
        guard !queued else { return }
        enqueueReport { [weak self] in
            guard let latest = self?.latestProgress.removeValue(forKey: id) else { return }
            await latest()
        }
    }

    func discardProgress(id: UUID) { latestProgress.removeValue(forKey: id) }

    func enqueueReport(_ work: @escaping @MainActor () async -> Void) {
        reportVersion &+= 1
        let version = reportVersion
        let previous = pendingReport
        pendingReport = Task { [weak self] in
            await previous?.value
            await work()
            if self?.reportVersion == version { self?.pendingReport = nil }
        }
    }

    private var launchVersion: UInt64 = 0
    @Published private(set) var serverRevision: UInt64 = 0
    private var lastHistoryDiskSaveAt: Date = .distantPast

    var activeServer: EmbyServer? {
        if let id = activeServerId, let match = servers.first(where: { $0.id == id }) {
            return match
        }
        return servers.first
    }

    init(storageDirectory: URL? = nil, client: EmbyClient = .shared, credentials: CredentialStorage = LoginKeychain()) {
        self.client = client
        let appSupport = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
            ?? URL(fileURLWithPath: NSTemporaryDirectory())
        let folder = storageDirectory ?? appSupport.appendingPathComponent("Lumino", isDirectory: true)
        storeFolderURL = folder
        storeURL = folder.appendingPathComponent("store.json")
        backupStoreURL = folder.appendingPathComponent("store.backup.json")
        diskWriter = StoreDiskWriter(storeURL: storeURL, backupStoreURL: backupStoreURL, credentials: credentials)
        loadFromDisk()
    }

    func showToast(_ message: String) {
        toastTask?.cancel()
        toastMessage = message
        toastTask = Task { [weak self] in
            try? await Task.sleep(nanoseconds: 2_800_000_000)
            guard !Task.isCancelled else { return }
            self?.toastMessage = nil
        }
    }

    // MARK: - Persistence & Recovery (P0-02, P0-03, P0-05)

    private func readStore(_ url: URL) throws -> PersistedStore? {
        do {
            let data = try Data(contentsOf: url)
            let decoder = JSONDecoder()
            let diagnostics = StoreDecodingDiagnostics()
            if let key = StoreDecodingDiagnostics.key { decoder.userInfo[key] = diagnostics }
            var decoded = try decoder.decode(PersistedStore.self, from: data)
            decoded.droppedCorruptItemCount += diagnostics.recoveredFields
            return decoded
        } catch CocoaError.fileReadNoSuchFile {
            return nil
        }
    }

    private func loadFromDisk() {
        isStoreWriteBlocked = true
        do {
            let fm = FileManager.default
            try fm.createDirectory(at: storeFolderURL, withIntermediateDirectories: true)
            try fm.setAttributes([.posixPermissions: 0o700], ofItemAtPath: storeFolderURL.path)
            for url in [storeURL, backupStoreURL] where fm.fileExists(atPath: url.path) {
                try StoreDiskWriter.applyOwnerOnlyPermissions(to: url)
            }
            let primary: PersistedStore?
            var damaged = false
            do {
                primary = try readStore(storeURL)
            } catch is DecodingError {
                damaged = true
                primary = nil
            } catch StoreReadError.invalid {
                damaged = true
                primary = nil
            }
            // Always check the schema. Only require backup credentials when
            // restoring data from that backup.
            let backup: PersistedStore?
            do {
                backup = try readStore(backupStoreURL)
            } catch StoreReadError.unsupported {
                throw StoreReadError.unsupported
            } catch {
                guard let primary, primary.missingSections.isEmpty else { throw error }
                try preserveCopy(backupStoreURL, prefix: "store.invalid-backup")
                backup = nil
            }
            if var primary {
                if let backup, backup.schemaVersion > primary.schemaVersion {
                    throw StoreReadError.newerBackup
                }
                if !primary.missingSections.isEmpty {
                    guard var backup, primary.schemaVersion == backup.schemaVersion,
                          primary.credentialID == backup.credentialID,
                          backup.missingSections.isEmpty, backup.droppedCorruptItemCount == 0 else {
                        throw StoreReadError.incomplete
                    }
                    try diskWriter.hydrate(&backup)
                    primary.restoreMissingSections(from: backup)
                    try diskWriter.hydrate(&primary)
                    let copy = try preserveCopy(storeURL, prefix: "store.partial")
                    try preserveCopy(backupStoreURL, prefix: "store.last-good")
                    storeRecoveryMessage = "已从备份补齐缺失的配置区，原件保存在 \(copy)"
                } else {
                    try diskWriter.hydrate(&primary)
                    if let backup, !backup.missingSections.isEmpty || backup.droppedCorruptItemCount > 0 {
                        try preserveCopy(backupStoreURL, prefix: "store.partial-backup")
                    }
                    if primary.droppedCorruptItemCount > 0 {
                        let copy = try preserveCopy(storeURL, prefix: "store.partial")
                        if let backup, backup.missingSections.isEmpty, backup.droppedCorruptItemCount == 0 {
                            let prefix: String
                            do {
                                try diskWriter.verify(backup)
                                prefix = "store.last-good"
                            } catch is CredentialError {
                                prefix = "store.unverified-backup"
                            }
                            try preserveCopy(backupStoreURL, prefix: prefix)
                        }
                        storeRecoveryMessage = "已修复或跳过 \(primary.droppedCorruptItemCount) 个异常字段或条目，原件保存在 \(copy)"
                    } else {
                        storeRecoveryMessage = nil
                    }
                }
                applyDecodedStore(primary)
            } else if var backup {
                if !backup.missingSections.isEmpty || backup.droppedCorruptItemCount > 0 {
                    try preserveCopy(backupStoreURL, prefix: "store.partial-backup")
                    throw StoreReadError.partialBackup
                }
                try diskWriter.hydrate(&backup)
                if damaged { try preserveCopy(storeURL, prefix: "store.corrupted") }
                applyDecodedStore(backup)
                storeRecoveryMessage = "已从有效备份恢复配置。下次保存时将重新写入主文件。"
            } else if damaged {
                throw StoreReadError.invalid
            } else {
                storeRecoveryMessage = nil
            }
            isStoreWriteBlocked = false
        } catch {
            storeRecoveryMessage = "已暂停写入以保护配置。\(error.localizedDescription)"
        }
    }

    private func applyDecodedStore(_ decoded: PersistedStore) {
        protectsCredentials = decoded.schemaVersion == 3
        self.servers = decoded.servers
        self.activeServerId = decoded.activeServerId ?? decoded.servers.first?.id
        self.preferences = decoded.preferences
        self.history = decoded.history.sorted { $0.lastWatchedAt > $1.lastWatchedAt }
        self.localFavorites = decoded.localFavorites
        self.recentSearches = decoded.recentSearches
    }

    func retryLoadStore() {
        guard isStoreWriteBlocked else { return }
        loadFromDisk()
        if !isStoreWriteBlocked {
            clearCachedServerContent()
            showToast("配置文件已重新加载")
            if activeServer != nil {
                scheduleRefreshHome()
            }
        }
    }

    func resetCorruptStoreKeepingBackup() {
        guard isStoreWriteBlocked else { return }
        do {
            for url in [storeURL, backupStoreURL] {
                do { try preserveCopy(url, prefix: url.lastPathComponent + ".manual-backup") }
                catch CocoaError.fileReadNoSuchFile { continue }
            }
            try diskWriter.flushSync(currentSnapshot)
            isStoreWriteBlocked = false
            storeRecoveryMessage = nil
            showToast("已保留原文件并启用当前配置")
        } catch {
            storeRecoveryMessage = "备份或重置失败，仍暂停写入。\(error.localizedDescription)"
        }
    }

    @discardableResult
    private func preserveCopy(_ source: URL, prefix: String) throws -> String {
        let dest = storeFolderURL.appendingPathComponent("\(prefix).\(UUID().uuidString).json")
        let data = try Data(contentsOf: source)
        try StoreDiskWriter.writeRestrictedData(data, to: dest)
        guard try Data(contentsOf: dest) == data else { throw CocoaError(.fileWriteUnknown) }
        return dest.lastPathComponent
    }

    private var currentSnapshot: PersistedStore {
        PersistedStore(schemaVersion: protectsCredentials ? 3 : 2, servers: servers, activeServerId: activeServerId, preferences: preferences,
                       history: history, localFavorites: localFavorites, recentSearches: recentSearches)
    }

    func setCredentialProtection(_ enabled: Bool) {
        guard !isStoreWriteBlocked, enabled != protectsCredentials else { return }
        protectsCredentials = enabled
        do {
            try diskWriter.flushSync(currentSnapshot)
            showToast(enabled ? "凭证已保存至登录钥匙串" : "已恢复兼容格式")
        } catch {
            // A failed backup write may follow a successful primary replacement.
            // Keep both files intact until the user resolves the error.
            protectsCredentials = !enabled
            isStoreWriteBlocked = true
            storeRecoveryMessage = "凭证保存未完成，已暂停写入。\(error.localizedDescription)"
        }
    }

    func saveToDisk(immediate: Bool = false) {
        guard !isStoreWriteBlocked else { return }

        diskWriter.enqueue(currentSnapshot, immediate: immediate) { [weak self] errMsg in
            Task { @MainActor [weak self] in
                self?.showToast("保存配置失败：\(errMsg)")
            }
        }
    }

    /// Synchronously flushes any queued store snapshot to disk (called on app termination).
    func flushSavesSync() throws {
        guard !isStoreWriteBlocked else { return }
        try diskWriter.flushSync(currentSnapshot)
    }

    // MARK: - Server management

    func addOrUpdateServer(_ server: EmbyServer, makeActive: Bool = true, replacing oldID: UUID? = nil) {
        if let idx = servers.firstIndex(where: { $0.id == (oldID ?? server.id) }) {
            servers[idx] = server
        } else {
            servers.append(server)
        }
        if makeActive || activeServerId == nil || activeServerId == (oldID ?? server.id) {
            activeServerId = server.id
            clearCachedServerContent()
        }
        saveToDisk(immediate: true)
        scheduleRefreshHome()
    }

    func selectServer(_ id: UUID) {
        guard activeServerId != id else { return }
        activeServerId = id
        clearCachedServerContent()
        saveToDisk(immediate: true)
        scheduleRefreshHome()
    }

    func switchServerLine(serverId: UUID, urlIndex: Int) {
        guard let idx = servers.firstIndex(where: { $0.id == serverId }) else { return }
        servers[idx].activeURLIndex = urlIndex
        saveToDisk(immediate: true)
        showToast("已切换线路：\(servers[idx].activeURL)")
        if activeServerId == serverId {
            clearCachedServerContent()
            scheduleRefreshHome()
        }
    }

    func removeServer(_ id: UUID) {
        servers.removeAll { $0.id == id }
        // Sanitize history image URLs for removed server so deleted origins are never queried again (P0-05)
        for i in history.indices where history[i].serverId == id {
            history[i].posterURL = nil
            history[i].backdropURL = nil
        }

        if activeServerId == id {
            activeServerId = servers.first?.id
            clearCachedServerContent()
        }
        saveToDisk(immediate: true)
        if activeServerId != nil {
            scheduleRefreshHome()
        }
    }

    private func clearCachedServerContent() {
        serverRevision &+= 1
        cancelPlaybackLaunch()
        selectedDetailItem = nil
        detailStack = []
        searchSession.resetForServerChange()
        homeRefreshVersion += 1
        favoritesRefreshVersion += 1
        homeRefreshTask?.cancel()
        homeRefreshTask = nil
        isLoadingHome = false
        libraries = []
        resumeItems = []
        latestByLibrary = []
        heroItems = []
        favoriteItems = []
        favoriteOffset = 0
        hasMoreFavorites = false
        loadingFavorites = false
        favoritesError = nil
        selectedLibraryId = nil
        homeError = nil
    }

    // MARK: - Navigation

    func openDetail(_ item: EmbyMediaItem) {
        // Guard against stale cards from another server (P1-08)
        if let itemServerId = item.serverId, let active = activeServer, itemServerId != active.id {
            showToast("该条目属于已切换的服务器，请刷新页面")
            return
        }
        if let current = selectedDetailItem {
            detailStack.append(current)
        }
        selectedDetailItem = item
    }

    func popDetail() {
        if let prev = detailStack.popLast() {
            selectedDetailItem = prev
        } else {
            selectedDetailItem = nil
        }
    }

    func clearDetail() {
        selectedDetailItem = nil
        detailStack = []
    }

    // MARK: - Home & Favorites refresh (Versioned, atomic commit — P1-08)

    func scheduleRefreshHome() {
        homeRefreshTask?.cancel()
        homeRefreshTask = Task { [weak self] in
            await self?.refreshHome()
        }
    }

    func refreshHome() async {
        homeRefreshVersion += 1
        let version = homeRefreshVersion

        guard let server = activeServer else {
            clearCachedServerContent()
            isLoadingHome = false
            return
        }

        let expectedServerId = server.id
        let expectedURL = server.activeURL
        let expectedUserId = server.userId

        func isStillCurrent() -> Bool {
            guard !Task.isCancelled,
                  version == homeRefreshVersion,
                  let cur = activeServer,
                  cur.id == expectedServerId,
                  cur.activeURL == expectedURL,
                  cur.userId == expectedUserId else {
                return false
            }
            return true
        }

        isLoadingHome = true
        defer { if version == homeRefreshVersion { isLoadingHome = false } }
        homeError = nil

        do {
            async let viewsTask = client.fetchLibraries(server: server)
            async let resumeTask = client.fetchResumeItems(server: server, limit: 16)
            let views = try await viewsTask
            guard isStillCurrent() else { return }

            libraries = views
            let resume = try? await resumeTask
            guard isStillCurrent() else { return }
            var failedSections: [String] = []
            if let resume { resumeItems = resume } else { failedSections.append("继续观看") }
            let sections = Array(views.prefix(6))
            let api = client
            var results = Array(repeating: [EmbyMediaItem](), count: sections.count)
            func collect(_ index: Int, _ items: [EmbyMediaItem]?) {
                guard let items else {
                    let section = sections[index]
                    failedSections.append(section.name)
                    results[index] = latestByLibrary.first { $0.0.id == section.id }?.1 ?? []
                    return
                }
                results[index] = items
                if latestByLibrary.isEmpty && !items.isEmpty {
                    latestByLibrary = [(sections[index], items)]
                }
            }
            await withTaskGroup(of: (Int, [EmbyMediaItem]?).self) { group in
                for (index, library) in sections.enumerated() {
                    if index >= 3, let (i, items) = await group.next() {
                        guard isStillCurrent() else { group.cancelAll(); return }
                        collect(i, items)
                    }
                    guard isStillCurrent() else { group.cancelAll(); return }
                    group.addTask {
                        let items = try? await api.fetchLatestItems(server: server, parentId: library.id, limit: 18)
                        return (index, items)
                    }
                }
                for await (i, items) in group {
                    guard isStillCurrent() else { group.cancelAll(); return }
                    collect(i, items)
                }
            }
            guard isStillCurrent() else { return }
            if !failedSections.isEmpty {
                homeError = "\(failedSections.joined(separator: "、")) 未能刷新"
            }
            latestByLibrary = sections.indices.compactMap { i in
                results[i].isEmpty ? nil : (sections[i], results[i])
            }
            var heroes: [EmbyMediaItem] = []
            for item in results.joined() where item.backdropImageTag != nil || item.primaryImageTag != nil {
                if !heroes.contains(where: { $0.id == item.id }) { heroes.append(item) }
                if heroes.count == 8 { break }
            }
            heroItems = heroes.isEmpty ? Array(resumeItems.prefix(5)) : heroes
        } catch {
            guard isStillCurrent(), !(error is CancellationError) else { return }
            homeError = error.localizedDescription
        }
    }

    func refreshFavorites(more: Bool = false) async {
        guard let server = activeServer, !more || (hasMoreFavorites && !loadingFavorites) else { return }
        favoritesRefreshVersion &+= 1
        let version = favoritesRefreshVersion
        let start = more ? favoriteOffset : 0
        favoritesError = nil
        loadingFavorites = true
        defer { if version == favoritesRefreshVersion { loadingFavorites = false } }
        do {
            let page = try await client.fetchFavorites(server: server, start: start)
            guard !Task.isCancelled, version == favoritesRefreshVersion, activeServer?.id == server.id,
                  activeServer?.activeURL == server.activeURL else { return }
            var seen = Set(more ? favoriteItems.map(\.id) : [])
            let fresh = page.items.filter { seen.insert($0.id).inserted }
            favoriteItems = more ? favoriteItems + fresh : fresh
            favoriteOffset = page.nextOffset
            hasMoreFavorites = page.hasMore && page.nextOffset > start && !fresh.isEmpty
        } catch {
            if version == favoritesRefreshVersion && !Task.isCancelled {
                favoritesError = "收藏加载失败，请重试"
            }
        }
    }

    // MARK: - Playback launch

    func embyInitialHTTPProxy(for streamURL: URL) -> String? {
        guard preferences.embyUseSystemProxy else { return nil }
        return compatibleSystemHTTPProxy(for: streamURL)
    }

    func embyFallbackHTTPProxy(for streamURL: URL) -> String? {
        guard !preferences.embyUseSystemProxy, preferences.embyAutoFallbackToSystemProxy else { return nil }
        return compatibleSystemHTTPProxy(for: streamURL)
    }

    private func compatibleSystemHTTPProxy(for url: URL) -> String? {
        let host = url.host ?? ""
        guard !host.isEmpty, !SystemProxyDetector.bypassesProxy(url) else { return nil }
        return SystemProxyDetector.mpvCompatibleHTTPProxy(SystemProxyDetector.currentProxyURL())
    }

    func cancelPlaybackLaunch() {
        launchVersion &+= 1
        isPreparingPlayback = false
    }

    func resumeRemote(_ entry: WatchHistoryEntry, server: EmbyServer, itemId: String) async {
        cancelPlaybackLaunch()
        let intent = launchVersion
        isPreparingPlayback = true
        defer { if intent == launchVersion { isPreparingPlayback = false } }
        do {
            let item = try await client.fetchItemDetail(server: server, itemId: itemId)
            guard intent == launchVersion, !Task.isCancelled else { return }
            let start = EmbyResumePolicy.effectiveStartPosition(item: item, localHistoryEntry: entry)
            await playEmbyItem(item, server: server, startAtOverride: start)
        } catch {
            guard intent == launchVersion, !Task.isCancelled else { return }
            showToast("无法续播：\(error.localizedDescription)")
        }
    }

    func playLocalFile(_ url: URL) { playLocalFiles([url]) }

    func playLocalFiles(_ urls: [URL]) {
        var seen = Set<URL>()
        let files = urls.filter { $0.isFileURL && seen.insert($0.standardizedFileURL).inserted }
        guard let request = localRequest(files, at: 0) else { return }
        cancelPlaybackLaunch()
        activePlayback = request
    }

    func localRequest(_ files: [URL], at index: Int) -> PlaybackRequest? {
        guard files.indices.contains(index) else { return nil }
        let url = files[index]
        let path = url.path
        guard url.isFileURL, FileManager.default.isReadableFile(atPath: path),
              (try? url.resourceValues(forKeys: [.isRegularFileKey]).isRegularFile) == true else {
            showToast("视频不存在或无法读取，请检查文件位置和权限")
            return nil
        }
        let title = url.deletingPathExtension().lastPathComponent
        let parsed = DanmakuService.extractSeasonAndEpisode(from: title)
        let historyId = "local:\(path)"
        let existing = history.first(where: { $0.id == historyId })
        let startPos: Double
        if let existing, !existing.isCompleted, existing.progress > 0.01 {
            startPos = existing.positionSeconds
        } else {
            startPos = 0
        }

        return PlaybackRequest(
            title: title,
            seriesTitle: nil,
            seasonNumber: parsed.season,
            episodeNumber: parsed.episode,
            streamURL: url,
            headers: [:],
            allowInsecureTLS: false,
            startPosition: startPos,
            durationHint: existing?.durationSeconds ?? 0,
            isLocal: true,
            localFilePath: path,
            localPlaylist: files,
            server: nil,
            embyItem: nil,
            mediaSourceId: nil,
            externalSubtitles: [],
            playlist: [],
            currentIndex: index
        )
    }

    func playRemoteStream(
        _ resolved: ResolvedRemoteStream,
        sourceURL: String,
        quality: StreamQualityPreference = .best,
        resolverMode: StreamResolverMode = .auto,
        customReferer: String? = nil,
        customUserAgent: String? = nil
    ) {
        cancelPlaybackLaunch()
        activePlayback = PlaybackRequest(
            title: resolved.title,
            seriesTitle: nil,
            seasonNumber: nil,
            episodeNumber: nil,
            streamURL: resolved.streamURL,
            externalAudioURL: resolved.externalAudioURL,
            headers: resolved.headers,
            httpProxy: resolved.httpProxy,
            allowInsecureTLS: false,
            startPosition: 0,
            durationHint: resolved.duration,
            isLocal: false,
            isLive: resolved.isLive,
            localFilePath: nil,
            sourceURLString: sourceURL,
            qualityPreference: quality,
            resolverMode: resolverMode,
            customReferer: customReferer,
            customUserAgent: customUserAgent,
            server: nil,
            embyItem: nil,
            mediaSourceId: nil,
            externalSubtitles: resolved.externalSubtitles,
            playlist: [],
            currentIndex: 0
        )
    }

    func playEmbyItem(
        _ item: EmbyMediaItem,
        server: EmbyServer? = nil,
        mediaSourceId: String? = nil,
        playlist: [EmbyMediaItem] = [],
        startAtOverride: Double? = nil
    ) async {
        guard !Task.isCancelled else { return }
        let requested = server ?? item.serverId.flatMap { id in servers.first { $0.id == id } } ?? activeServer
        guard let targetServer = requested, servers.contains(targetServer),
              item.serverId == nil || item.serverId == targetServer.id,
              playlist.allSatisfy({ $0.serverId == nil || $0.serverId == targetServer.id }) else {
            showToast("服务器或线路已变化，请刷新后重新播放")
            return
        }

        cancelPlaybackLaunch()
        let intent = launchVersion
        isPreparingPlayback = true
        defer { if intent == launchVersion { isPreparingPlayback = false } }
        func stillCurrent() -> Bool {
            !Task.isCancelled && intent == launchVersion && servers.contains(targetServer)
        }

        do {
            var playable = item
            var activePlaylist = playlist

            if item.type == "BoxSet" {
                let children = try await client.fetchBoxSetItems(server: targetServer, boxSetId: item.id)
                guard stillCurrent() else { return }
                if let firstChild = children.first {
                    playable = firstChild
                    if firstChild.type != "Series" && firstChild.type != "BoxSet" {
                        activePlaylist = children.filter { $0.type != "Series" && $0.type != "BoxSet" }
                    }
                } else {
                    showToast("该合集内暂无可播放影片")
                    return
                }
            }

            if playable.type == "Series" {
                let nextUp = (try? await client.fetchNextUp(server: targetServer, seriesId: playable.id)) ?? []
                guard stillCurrent() else { return }
                if let firstNext = nextUp.first {
                    playable = firstNext
                } else {
                    let seasons = try await client.fetchSeasons(server: targetServer, seriesId: playable.id)
                    guard stillCurrent() else { return }
                    var foundEpisode: EmbyMediaItem?
                    for season in seasons {
                        let eps = (try? await client.fetchEpisodes(server: targetServer, seriesId: playable.id, seasonId: season.id)) ?? []
                        guard stillCurrent() else { return }
                        if let firstEp = eps.first {
                            foundEpisode = firstEp
                            activePlaylist = eps
                            break
                        }
                    }
                    guard let resolvedEp = foundEpisode else {
                        showToast("该剧集暂无可播放分集")
                        return
                    }
                    playable = resolvedEp
                }
            }

            // Ensure playlist actually belongs to playable's season and contains playable (P1-09)
            if playable.type == "Episode" {
                let playlistMatchesPlayable = activePlaylist.contains(where: { $0.id == playable.id })
                    && (playable.seasonId == nil || activePlaylist.first?.seasonId == nil || activePlaylist.first?.seasonId == playable.seasonId)

                // The player fetches siblings independently, after the selected episode can open.
                if !playlistMatchesPlayable { activePlaylist = [playable] }
            }

            let playbackInfo = try await client.resolvePlayback(
                server: targetServer,
                item: playable,
                preferredMediaSourceId: mediaSourceId
            )

            guard stillCurrent() else { return }

            // Unified resume clamping: completed (>=96% or last 15s) starts from 0 (P2-04)
            let hid = "emby:\(targetServer.id.uuidString):\(playable.id)"
            let localHist = history.first(where: { $0.id == hid })
            let startPos = EmbyResumePolicy.effectiveStartPosition(
                explicitStart: startAtOverride,
                sessionConfirmedPosition: nil,
                item: playable,
                localHistoryEntry: localHist
            )

            let idx: Int
            if let foundIdx = activePlaylist.firstIndex(where: { $0.id == playable.id }) {
                idx = foundIdx
            } else {
                activePlaylist = [playable]
                idx = 0
            }

            activePlayback = PlaybackRequest(
                title: playable.displayTitle,
                seriesTitle: playable.seriesName ?? (playable.type == "Movie" ? playable.name : nil),
                seasonNumber: playable.parentIndexNumber,
                episodeNumber: playable.indexNumber,
                streamURL: playbackInfo.streamURL,
                headers: playbackInfo.headers,
                httpProxy: embyInitialHTTPProxy(for: playbackInfo.streamURL),
                hasFallenBackToProxy: false,
                expectedBitrateBps: EmbyClient.resolvedBitrate(resolution: playbackInfo, item: playable),
                allowInsecureTLS: playbackInfo.allowInsecureTLS,
                startPosition: startPos,
                durationHint: playable.durationSeconds,
                isLocal: false,
                localFilePath: nil,
                server: targetServer,
                embyItem: playable,
                mediaSourceId: playbackInfo.mediaSourceId,
                isTranscoding: playbackInfo.isTranscoding,
                playbackSession: playbackInfo.playbackSession,
                externalSubtitles: playbackInfo.externalSubtitles,
                playlist: activePlaylist,
                currentIndex: idx
            )
        } catch is CancellationError {
            return
        } catch {
            guard stillCurrent() else { return }
            showToast("播放失败：\(error.localizedDescription)")
        }
    }

    func recordProgress(request: PlaybackRequest, position: Double, duration: Double, flushToDisk: Bool = false) {
        guard position >= 0, duration > 0 else { return }
        let entryId: String
        if request.isLocal, let path = request.localFilePath {
            entryId = "local:\(path)"
        } else if let server = request.server, let item = request.embyItem {
            entryId = "emby:\(server.id.uuidString):\(item.id)"
        } else {
            return
        }

        // Never persist api_key tokens in store.json history URLs; HistoryView resolves images live from active server (P0-05)
        let entry = WatchHistoryEntry(
            id: entryId,
            title: request.title,
            subtitle: request.isLocal ? "本地视频" : (request.server?.name ?? "Emby"),
            itemType: request.isLocal ? "Local" : (request.embyItem?.type ?? "Video"),
            serverId: request.server?.id,
            embyItemId: request.embyItem?.id,
            seriesId: request.embyItem?.seriesId,
            seasonNumber: request.seasonNumber,
            episodeNumber: request.episodeNumber,
            localFilePath: request.localFilePath,
            posterURL: nil,
            backdropURL: nil,
            positionSeconds: min(position, duration),
            durationSeconds: duration,
            lastWatchedAt: Date()
        )

        let isNew = !history.contains { $0.id == entryId }
        history.removeAll { $0.id == entryId }
        history.insert(entry, at: 0)
        // The rolling limit belongs to this account only. Never evict an
        // archived account or local playback when another account is active.
        if isNew && history.count > 120 {
            var count = 0
            let owner = entry.serverId
            history.removeAll { record in
                guard record.serverId == owner, owner != nil || record.itemType == "Local" else { return false }
                count += 1
                return count > 120
            }
        }

        let now = Date()
        if flushToDisk || now.timeIntervalSince(lastHistoryDiskSaveAt) >= 15.0 {
            lastHistoryDiskSaveAt = now
            saveToDisk(immediate: flushToDisk)
        }
    }

    func removeHistory(_ id: String) {
        history.removeAll { $0.id == id }
        saveToDisk(immediate: true)
    }

    func historyEntries(archived: Bool) -> [WatchHistoryEntry] {
        let current = activeServer?.id
        let connected = Set(servers.map(\.id))
        return history.filter { entry in
            if entry.itemType == "Local" { return !archived }
            guard let owner = entry.serverId else { return archived }
            return archived ? !connected.contains(owner) : owner == current
        }
    }

    func clearHistory(ids: Set<String>) {
        history.removeAll { ids.contains($0.id) }
        saveToDisk(immediate: true)
    }

    // MARK: - Recent Searches

    func recordSearch(_ rawTerm: String) {
        let term = rawTerm.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !term.isEmpty else { return }
        recentSearches.removeAll { $0.caseInsensitiveCompare(term) == .orderedSame }
        recentSearches.insert(term, at: 0)
        if recentSearches.count > 12 {
            recentSearches = Array(recentSearches.prefix(12))
        }
        saveToDisk()
    }

    func removeRecentSearch(_ term: String) {
        recentSearches.removeAll { $0 == term }
        saveToDisk()
    }

    func clearRecentSearches() {
        recentSearches = []
        saveToDisk(immediate: true)
    }
}
