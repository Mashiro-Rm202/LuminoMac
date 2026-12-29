import Foundation
import Security

protocol CredentialStorage: Sendable {
    func read(_ id: UUID) throws -> Data
    func add(_ data: Data, id: UUID) throws
    func remove(_ id: UUID)
}

enum CredentialError: LocalizedError {
    case unavailable, mismatch
    var errorDescription: String? {
        switch self {
        case .unavailable: return "无法访问登录钥匙串。请解锁钥匙串并允许 Lumino 访问，然后重试。"
        case .mismatch: return "凭证与媒体源不匹配，请恢复配套的配置和钥匙串。"
        }
    }
}

struct LoginKeychain: CredentialStorage {
    private func query(_ id: UUID) -> [String: Any] {
        [kSecClass as String: kSecClassGenericPassword,
         kSecAttrService as String: "com.lumino.mac.credentials",
         kSecAttrAccount as String: id.uuidString]
    }

    func read(_ id: UUID) throws -> Data {
        var attributes = query(id)
        attributes[kSecReturnData as String] = true
        var result: CFTypeRef?
        guard SecItemCopyMatching(attributes as CFDictionary, &result) == errSecSuccess,
              let data = result as? Data else { throw CredentialError.unavailable }
        return data
    }

    func add(_ data: Data, id: UUID) throws {
        var attributes = query(id)
        attributes[kSecValueData as String] = data
        attributes[kSecAttrLabel as String] = "Lumino 媒体服务器与弹幕凭证"
        guard SecItemAdd(attributes as CFDictionary, nil) == errSecSuccess else {
            throw CredentialError.unavailable
        }
    }

    func remove(_ id: UUID) {
        SecItemDelete(query(id) as CFDictionary)
    }
}

// Accessed only on the store's serial writer. Use a new reference for each
// changed credential set. Never invalidate a reference during a two-file save.
final class CredentialVault {
    private struct Login: Codable, Equatable {
        let id: UUID
        let user: String
        let routes: [String]
        let allowInsecureTLS: Bool
        var token: String
        init(_ server: EmbyServer) {
            id = server.id
            user = server.userId
            routes = server.allURLs
            allowInsecureTLS = server.allowInsecureTLS
            token = server.accessToken
        }
    }
    private struct Secrets: Codable, Equatable {
        let accounts: [Login]
        let endpoint: String
        let appSecret: String

        init(_ snapshot: PersistedStore) {
            accounts = snapshot.servers.map(Login.init)
            endpoint = snapshot.preferences.danmaku.customApiURL
            appSecret = snapshot.preferences.danmaku.appSecret
        }
    }

    private let storage: CredentialStorage
    private var known: [UUID: Secrets] = [:]
    init(_ storage: CredentialStorage) { self.storage = storage }

    private struct CredentialRefOnly: Decodable {
        let credentialID: UUID?
    }

    func verify(_ snapshot: PersistedStore) throws {
        var copy = snapshot
        try hydrate(&copy, remember: false)
    }

    func hydrate(_ snapshot: inout PersistedStore) throws {
        try hydrate(&snapshot, remember: true)
    }

    private func hydrate(_ snapshot: inout PersistedStore, remember: Bool) throws {
        guard snapshot.schemaVersion == 3 else { return }
        guard let id = snapshot.credentialID else { throw CredentialError.mismatch }
        let secrets: Secrets
        if let cached = known[id] {
            secrets = cached
        } else {
            let data = try storage.read(id)
            guard let decoded = try? JSONDecoder().decode(Secrets.self, from: data) else {
                throw CredentialError.mismatch
            }
            secrets = decoded
        }
        guard snapshot.missingSections.isEmpty, secrets.accounts.count == snapshot.servers.count,
              secrets.endpoint == snapshot.preferences.danmaku.customApiURL else { throw CredentialError.mismatch }
        for index in snapshot.servers.indices {
            let expected = secrets.accounts[index]
            snapshot.servers[index].accessToken = expected.token
            guard Login(snapshot.servers[index]) == expected else { throw CredentialError.mismatch }
        }
        snapshot.preferences.danmaku.appSecret = secrets.appSecret
        if remember {
            known[id] = secrets
        }
    }

    func prepare(_ snapshot: PersistedStore) throws -> PersistedStore {
        guard snapshot.schemaVersion == 3 else { return snapshot }
        let secrets = Secrets(snapshot)
        var output = snapshot
        if let saved = known.first(where: { $0.value == secrets }) {
            output.credentialID = saved.key
        } else {
            let id = UUID()
            let data = try JSONEncoder().encode(secrets)
            try storage.add(data, id: id)
            do {
                guard try storage.read(id) == data else { throw CredentialError.mismatch }
            } catch {
                storage.remove(id)
                throw error
            }
            known[id] = secrets
            output.credentialID = id
        }
        for index in output.servers.indices { output.servers[index].accessToken = "" }
        output.preferences.danmaku.appSecret = ""
        return output
    }

    func didSaveBoth(_ snapshot: PersistedStore, directory: URL) {
        let stale = known.keys.filter { $0 != snapshot.credentialID }
        guard !stale.isEmpty else { return }
        defer { for id in stale { known.removeValue(forKey: id) } }
        guard let files = try? FileManager.default.contentsOfDirectory(atPath: directory.path) else { return }
        var preservedIDs = Set<UUID>()
        for name in files where name.hasPrefix("store.") && name.hasSuffix(".json")
            && name != "store.json" && name != "store.backup.json" {
            let fileURL = directory.appendingPathComponent(name)
            guard let data = try? Data(contentsOf: fileURL),
                  let parsed = try? JSONDecoder().decode(CredentialRefOnly.self, from: data) else {
                // Conservatively avoid pruning if any recovery copy cannot be inspected.
                return
            }
            if let refID = parsed.credentialID {
                preservedIDs.insert(refID)
            }
        }
        for id in stale where !preservedIDs.contains(id) {
            storage.remove(id)
        }
    }
}
