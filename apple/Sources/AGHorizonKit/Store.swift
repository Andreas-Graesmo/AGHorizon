import Foundation
#if canImport(Security)
import Security
#endif

/// Where passwords are kept: the iOS keychain in the app, memory in tests
public protocol SecretStore: Sendable {
    func get(_ name: String) -> String?
    func set(_ name: String, _ value: String?)
}

#if canImport(Security)
/// The keychain, on this device only (never in iCloud Keychain, never in backups to another device): logins are never synced
public struct KeychainSecrets: SecretStore {
    private let service: String
    public init(service: String = "AG Horizon") { self.service = service }

    private func query(_ name: String) -> [String: Any] {
        [kSecClass as String: kSecClassGenericPassword, kSecAttrService as String: service, kSecAttrAccount as String: name]
    }

    public func get(_ name: String) -> String? {
        var q = query(name)
        q[kSecReturnData as String] = true
        q[kSecMatchLimit as String] = kSecMatchLimitOne
        var out: AnyObject?
        guard SecItemCopyMatching(q as CFDictionary, &out) == errSecSuccess, let d = out as? Data else { return nil }
        return String(data: d, encoding: .utf8)
    }

    public func set(_ name: String, _ value: String?) {
        SecItemDelete(query(name) as CFDictionary)
        guard let value else { return }
        var q = query(name)
        q[kSecValueData as String] = Data(value.utf8)
        q[kSecAttrAccessible as String] = kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly
        SecItemAdd(q as CFDictionary, nil)
    }
}
#endif

public final class MemorySecrets: SecretStore, @unchecked Sendable {
    private var values: [String: String] = [:]
    private let lock = NSLock()
    public init() {}
    public func get(_ name: String) -> String? { lock.lock(); defer { lock.unlock() }; return values[name] }
    public func set(_ name: String, _ value: String?) { lock.lock(); values[name] = value; lock.unlock() }
}

/// What the app keeps, under the web app's names (tuner.*), so the same things mean the same everywhere.
/// One person's history, favorites, progress, reminders, teams and languages are kept apart from the others'
/// (core.js PROFILE_KEYS): the first profile ("main") uses the plain names, another one's end in "@<its id>".
/// Everything is one JSON file, written a moment after a change.
public final class Store: @unchecked Sendable {
    public static let profileKeys: Set<String> = [
        "tuner.recent", "tuner.favs", "tuner.favdata", "tuner.progress", "tuner.recentGone", "tuner.reminders",
        "tuner.newEps", "tuner.neFollow", "tuner.fbTeams", "tuner.fbTeamsAt", "tuner.fbMain", "tuner.fbTeam", "tuner.fbTeamLast", "tuner.fbDash",
        "tuner.dashRows", "tuner.dashAuto", "tuner.hiddenCats", "tuner.audioLang", "tuner.subLang",
    ]

    private let file: URL?
    private let secrets: SecretStore
    private var values: [String: JSON] = [:]
    private let lock = NSLock()
    private var saveScheduled = false

    /// the profile in use: "main", or another one's id
    public private(set) var profile: String

    /// file: where it is kept (nil: memory only, for tests)
    public init(file: URL?, secrets: SecretStore) {
        self.file = file
        self.secrets = secrets
        if let file, let d = try? Data(contentsOf: file), let j = try? JSON.parse(d), let o = j.object { values = o }
        let p = values["tuner.profile"]?.string ?? "main"
        profile = p.range(of: "^[a-z0-9]{1,16}$", options: .regularExpression) != nil ? p : "main"
    }

    /// the app's own file, in Application Support
    public static func standard(secrets: SecretStore) -> Store {
        let dir = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return Store(file: dir.appendingPathComponent("store.json"), secrets: secrets)
    }

    private func key(_ k: String) -> String {
        profile != "main" && Self.profileKeys.contains(k) ? "\(k)@\(profile)" : k
    }

    public func get(_ k: String) -> JSON? {
        lock.lock(); defer { lock.unlock() }
        return values[key(k)]
    }

    public func set(_ k: String, _ v: JSON?) {
        lock.lock()
        values[key(k)] = v
        lock.unlock()
        scheduleSave()
    }

    /// another profile's value, by its id (sync reads every profile's)
    public func get(_ k: String, profile p: String) -> JSON? {
        lock.lock(); defer { lock.unlock() }
        return values[p != "main" && Self.profileKeys.contains(k) ? "\(k)@\(p)" : k]
    }

    public func set(_ k: String, _ v: JSON?, profile p: String) {
        lock.lock()
        values[p != "main" && Self.profileKeys.contains(k) ? "\(k)@\(p)" : k] = v
        lock.unlock()
        scheduleSave()
    }

    /// a secret in the keychain (the sync code)
    public func secret(_ name: String) -> String? { secrets.get(name) }
    public func setSecret(_ name: String, _ value: String?) { secrets.set(name, value) }

    /// a removed profile's things go (profiles.js profileForget)
    public func forgetProfile(_ id: String) {
        guard id != "main" else { return }
        lock.lock()
        for k in Self.profileKeys { values["\(k)@\(id)"] = nil }
        lock.unlock()
        scheduleSave()
    }

    public func switchProfile(_ id: String) {
        profile = id
        set("tuner.profile", .string(id))
    }

    // MARK: typed

    public func decode<T: Decodable>(_ k: String, as: T.Type) -> T? {
        guard let v = get(k), let d = try? v.data() else { return nil }
        return try? JSONDecoder().decode(T.self, from: d)
    }

    public func encode<T: Encodable>(_ k: String, _ value: T) {
        guard let d = try? JSONEncoder().encode(value), let j = try? JSON.parse(d) else { return }
        set(k, j)
    }

    /// the playlists, with their passwords from the keychain
    public var playlists: [Playlist] {
        get {
            (decode("tuner.playlists", as: [Playlist].self) ?? []).map { p in
                var x = p
                if x.type == .xtream { x.password = secrets.get("playlist:\(p.id)") ?? p.password }
                return x
            }
        }
        set {
            for p in newValue where p.type == .xtream { secrets.set("playlist:\(p.id)", p.password) }
            let gone = Set(playlists.map(\.id)).subtracting(newValue.map(\.id))
            for id in gone { secrets.set("playlist:\(id)", nil) }
            encode("tuner.playlists", newValue.map { p -> Playlist in
                var x = p
                x.password = ""   // in the keychain only
                return x
            })
        }
    }

    // MARK: saving

    private func scheduleSave() {
        guard file != nil else { return }
        lock.lock()
        let already = saveScheduled
        saveScheduled = true
        lock.unlock()
        guard !already else { return }
        DispatchQueue.global(qos: .utility).asyncAfter(deadline: .now() + 0.5) { [weak self] in self?.saveNow() }
    }

    /// written now (the app going to the background)
    public func saveNow() {
        guard let file else { return }
        lock.lock()
        saveScheduled = false
        let snapshot = JSON.object(values)
        lock.unlock()
        guard let d = try? snapshot.data() else { return }
        try? d.write(to: file, options: [.atomic, .completeFileProtectionUntilFirstUserAuthentication])
    }
}
