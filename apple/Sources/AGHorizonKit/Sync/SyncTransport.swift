import Foundation

/// One device's encrypted blob, as the place it is kept gives it back
public struct SyncRow: Sendable {
    public var device: String
    public var updated: String      // ISO time
    public var blob: Data
}

/// Where sync keeps each device's blob: AG Horizon cloud or a synced folder (sync.js syncTransport)
public protocol SyncTransport: Sendable {
    func list(since: String?) async throws -> [SyncRow]
    /// returns when it was stored, when the place says
    func put(device: String, blob: Data) async throws -> String?
    /// one device's blob, or (nil) the whole vault
    func remove(device: String?) async throws
}

public struct SyncError: LocalizedError, Sendable {
    public var message: String
    public var denied = false
    public var errorDescription: String? { message }

    public init(message: String, denied: Bool = false) {
        self.message = message
        self.denied = denied
    }
}

/// AG Horizon cloud: three database functions of a Supabase project (supabase/sync.sql), which keep the blobs by
/// vault id and check the access token. The project's key is public; what it stores is encrypted.
public struct CloudSync: SyncTransport {
    public static let defaultURL = "https://trdvddncpfgyghekygoe.supabase.co"
    public static let defaultKey = "sb_publishable_cGCfXQJ0zH2DqlzXCdXDNQ_GUxNfw2Q"

    let url: String, key: String, vault: String, token: String

    public init(keys: SyncKeys, url: String = CloudSync.defaultURL, key: String = CloudSync.defaultKey) {
        self.url = url
        self.key = key
        vault = keys.vaultId
        token = keys.token
    }

    private func rpc(_ fn: String, _ args: [String: JSON]) async throws -> JSON {
        let base = url.replacingOccurrences(of: "/+$", with: "", options: .regularExpression)
        guard let u = URL(string: "\(base)/rest/v1/rpc/\(fn)") else { throw SyncError(message: "Bad sync address") }
        var r = URLRequest(url: u, timeoutInterval: 20)
        r.httpMethod = "POST"
        r.setValue("application/json", forHTTPHeaderField: "Content-Type")
        r.setValue(key, forHTTPHeaderField: "apikey")
        if key.hasPrefix("eyJ") { r.setValue("Bearer \(key)", forHTTPHeaderField: "Authorization") }
        var body: [String: JSON] = ["p_vault": .string(vault), "p_token": .string(token)]
        body.merge(args) { $1 }
        r.httpBody = try JSON.object(body).data()
        let (data, resp): (Data, URLResponse)
        do { (data, resp) = try await URLSession.shared.data(for: r) } catch {
            throw SyncError(message: "Can’t reach the sync service. Are you online?")
        }
        let j = try? JSON.parse(data)
        if let h = resp as? HTTPURLResponse, !(200..<300).contains(h.statusCode) {
            let m = j?["message"]?.string ?? ""
            let known = [
                "denied": "Nothing has been synced with this code yet.",
                "too many devices": "This sync code is already used on 10 devices. Remove one in Sync on another device.",
                "too large": "There is too much to sync.",
                "busy": "The sync service is busy. Try again in an hour.",
                "too many new codes": "Too many new sync codes from this network today. Try again tomorrow.",
            ]
            throw SyncError(message: known[m] ?? "The sync service answered: \(m.isEmpty ? "HTTP \(h.statusCode)" : m)", denied: m == "denied")
        }
        return j ?? .null
    }

    public func list(since: String?) async throws -> [SyncRow] {
        Self.rows(try await rpc("sync_get", since.map { ["p_since": .string($0)] } ?? [:]))
    }

    /// sync_get's answer. PostgreSQL's encode(…, 'base64') breaks the text into lines of 76 characters, which the
    /// browser's atob skips over: so must we, or every row is dropped.
    static func rows(_ j: JSON) -> [SyncRow] {
        (j.array ?? []).compactMap { x in
            guard let d = x["device_id"]?.string,
                  let b = Data(base64Encoded: x["blob"]?.string ?? "", options: .ignoreUnknownCharacters) else { return nil }
            return SyncRow(device: d, updated: x["updated_at"]?.string ?? "", blob: b)
        }
    }

    public func put(device: String, blob: Data) async throws -> String? {
        try await rpc("sync_put", ["p_device": .string(device), "p_blob": .string(blob.base64EncodedString())]).string
    }

    public func remove(device: String?) async throws {
        _ = try await rpc("sync_delete", ["p_device": device.map(JSON.string) ?? .null])
    }
}

/// A folder a sync program keeps the same everywhere (iCloud Drive, Dropbox…): "<folder>/AG Horizon Sync/<first 16 of
/// the vault id>/<device>.agh", as the desktop app writes it (server-rs/src/sync_folder.rs)
public struct FolderSync: SyncTransport {
    let dir: URL

    public init(folder: URL, keys: SyncKeys) {
        dir = folder.appendingPathComponent("AG Horizon Sync", isDirectory: true)
            .appendingPathComponent(String(keys.vaultId.prefix(16)), isDirectory: true)
    }

    private func coordinated<T>(_ url: URL, writing: Bool = false, _ body: (URL) throws -> T) throws -> T {
        var err: NSError?
        var out: Result<T, Error> = .failure(SyncError(message: "The sync folder can’t be read"))
        let c = NSFileCoordinator()
        if writing {
            c.coordinate(writingItemAt: url, options: .forReplacing, error: &err) { u in out = Result { try body(u) } }
        } else {
            c.coordinate(readingItemAt: url, options: [], error: &err) { u in out = Result { try body(u) } }
        }
        if let err { throw err }
        return try out.get()
    }

    public func list(since: String?) async throws -> [SyncRow] {
        let fm = FileManager.default
        // files iCloud hasn't brought down yet
        if let all = try? fm.contentsOfDirectory(at: dir, includingPropertiesForKeys: nil, options: []) {
            for f in all where f.lastPathComponent.hasPrefix(".") && f.pathExtension == "icloud" {
                try? fm.startDownloadingUbiquitousItem(at: f)
            }
        }
        guard let files = try? fm.contentsOfDirectory(at: dir, includingPropertiesForKeys: [.contentModificationDateKey], options: [.skipsHiddenFiles]) else {
            return []
        }
        var out: [SyncRow] = []
        for f in files where f.pathExtension == "agh" {
            let name = f.deletingPathExtension().lastPathComponent
            guard name.range(of: "^[0-9a-f]{16,32}$", options: .regularExpression) != nil,
                  let blob = try? coordinated(f, { try Data(contentsOf: $0) }) else { continue }
            let at = (try? f.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate) ?? Date()
            out.append(SyncRow(device: name, updated: SyncTime.iso(at), blob: blob))
        }
        return out
    }

    public func put(device: String, blob: Data) async throws -> String? {
        guard device.range(of: "^[0-9a-f]{16,32}$", options: .regularExpression) != nil else { throw SyncError(message: "Bad device") }
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let f = dir.appendingPathComponent("\(device).agh")
        try coordinated(f, writing: true) { try blob.write(to: $0, options: .atomic) }   // whole files only
        return SyncTime.iso(Date())
    }

    public func remove(device: String?) async throws {
        let target = device.map { dir.appendingPathComponent("\($0).agh") } ?? dir
        _ = try? coordinated(target, writing: true) { try FileManager.default.removeItem(at: $0) }
    }
}

public enum SyncTime {
    public static func iso(_ d: Date) -> String {
        let f = ISO8601DateFormatter()
        f.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        return f.string(from: d)
    }

    /// ms since 1970 from an ISO time, as Date.parse (any number of fraction digits)
    public static func ms(_ s: String) -> Double? {
        var t = s.trimmingCharacters(in: .whitespaces)
        if t.isEmpty { return nil }
        t = t.replacingOccurrences(of: " ", with: "T")
        var frac = 0.0
        if let r = t.range(of: #"\.\d+"#, options: .regularExpression) {
            frac = Double("0" + t[r]) ?? 0
            t.removeSubrange(r)
        }
        let f = ISO8601DateFormatter()
        f.formatOptions = [.withInternetDateTime]
        guard let d = f.date(from: t) ?? f.date(from: t + "Z") else { return nil }
        return (d.timeIntervalSince1970 + frac) * 1000
    }
}
