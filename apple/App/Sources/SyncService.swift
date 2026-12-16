import AGHorizonKit
import SwiftUI
import UIKit

/// Sync with the other devices (sync.js): each device keeps one encrypted blob – everything it knows – in the vault
/// the sync code points to, and reads the others'. Recently viewed, where you stopped, favorites, teams and the list of
/// profiles; never playlists or logins. The code stays in the keychain.
@MainActor
final class SyncService: ObservableObject {
    struct Device: Codable, Hashable {
        var name: String
        var at: String
        var bad: Int?
    }

    struct Last: Codable, Hashable {
        var at: Double
        var ok: Bool
        var error: String?
    }

    /// tuner.sync, in the web app's shape
    struct Config: Codable {
        var on = false
        var mode = "cloud"
        var device = ""
        var known: [String] = []
        var knownBy: [String: [String]] = [:]
        var since: String?
        var fullAt: Double = 0
        var devices: [String: Device] = [:]
        var last: Last?
        var pushed = ""
        var pushedAt: Double = 0

        init() {}

        init(from decoder: Decoder) throws {
            let c = try decoder.container(keyedBy: CodingKeys.self)
            on = (try? c.decode(Bool.self, forKey: .on)) ?? false
            mode = (try? c.decode(String.self, forKey: .mode)) ?? "cloud"
            device = (try? c.decode(String.self, forKey: .device)) ?? ""
            known = (try? c.decode([String].self, forKey: .known)) ?? []
            knownBy = (try? c.decode([String: [String]].self, forKey: .knownBy)) ?? [:]
            since = try? c.decode(String.self, forKey: .since)
            fullAt = (try? c.decode(Double.self, forKey: .fullAt)) ?? 0
            devices = (try? c.decode([String: Device].self, forKey: .devices)) ?? [:]
            last = try? c.decode(Last.self, forKey: .last)
            pushed = (try? c.decode(String.self, forKey: .pushed)) ?? ""
            pushedAt = (try? c.decode(Double.self, forKey: .pushedAt)) ?? 0
        }
    }

    @Published private(set) var cfg: Config
    @Published private(set) var code = ""
    @Published private(set) var busy = false
    @Published var message = ""
    @Published private(set) var folderName = ""

    private weak var model: AppModel?
    private var keys: SyncKeys?
    private var timer: Timer?
    private var due = Date.distantFuture
    private var lastRun = Date.distantPast
    private var again = false
    private var ticker: Timer?

    private static let folderKey = "agh.syncFolder"

    init(model: AppModel) {
        self.model = model
        cfg = model.store.decode("tuner.sync", as: Config.self) ?? Config()
        folderName = folderURL()?.lastPathComponent ?? ""
        model.changed = { [weak self] k in self?.localChange(k) }
        if cfg.on {
            if let secret = SyncCode.secret(from: model.store.secret("sync-code") ?? "") {
                code = SyncCode.code(from: secret)
                keys = SyncKeys(secret: secret)
                soon(3)
            } else {
                cfg.on = false   // the keychain lost the code: sync can't go on without it
                save()
            }
        }
        ticker = Timer.scheduledTimer(withTimeInterval: 300, repeats: true) { [weak self] _ in
            Task { @MainActor in self?.soon(0) }
        }
        NotificationCenter.default.addObserver(forName: UIApplication.didBecomeActiveNotification, object: nil, queue: .main) { [weak self] _ in
            Task { @MainActor in
                guard let self, Date().timeIntervalSince(self.lastRun) > 60 else { return }
                self.soon(0)
            }
        }
    }

    private func save() { model?.store.encode("tuner.sync", cfg) }

    private func loadDB() -> SyncDB { model?.store.decode("tuner.syncdb", as: SyncDB.self) ?? SyncDB() }
    private func saveDB(_ db: SyncDB) { model?.store.encode("tuner.syncdb", db) }

    var on: Bool { cfg.on }
    /// how this device shows in the others' list: the name given to it in Settings › Sync (kept on this device only),
    /// else the device's own. iOS 16 and later tell an app only "iPhone" or "iPad" there.
    var deviceName: String {
        let own = (model?.store.get("tuner.syncName")?.string ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        return own.isEmpty ? UIDevice.current.name : own
    }

    /// a new name for this device: shown here at once, and to the others with the sync that starts now
    func rename(_ name: String) async {
        let n = String(name.trimmingCharacters(in: .whitespacesAndNewlines).prefix(40))
        model?.store.set("tuner.syncName", .string(n))
        if cfg.devices[cfg.device] != nil {
            cfg.devices[cfg.device]?.name = deviceName
            save()
        }
        await cycle(full: true)
    }

    // MARK: when

    private func localChange(_ k: String) {
        switch k {
        case "cleared": historyCleared()
        case "tuner.progress": soon(8)
        case "profile": soon(1)
        default: soon(k == "tuner.recent" || k == "tuner.favs" || k == "tuner.favdata" ? 8 : 3)
        }
    }

    /// soon after a change, at most every 30 seconds
    func soon(_ delay: TimeInterval) {
        guard keys != nil, cfg.on else { return }
        let at = max(Date().addingTimeInterval(delay), lastRun.addingTimeInterval(30))
        if timer != nil && due <= at { return }
        timer?.invalidate()
        due = at
        timer = Timer.scheduledTimer(withTimeInterval: max(0, at.timeIntervalSinceNow), repeats: false) { [weak self] _ in
            Task { @MainActor in
                self?.timer = nil
                await self?.cycle()
            }
        }
    }

    private func historyCleared() {
        guard cfg.on, let model else { return }
        var db = loadDB()
        let pt = SyncRecords.profileTag(model.profileId)
        if pt.isEmpty { db.cleared = AppModel.now } else { var by = db.clearedBy ?? [:]; by[pt] = AppModel.now; db.clearedBy = by }
        saveDB(db)
        soon(3)
    }

    // MARK: the playlists' keys

    private func playlistKeys() -> (pkOf: [String: String], pidOf: [String: String], pks: Set<String>) {
        var pkOf: [String: String] = [:], pidOf: [String: String] = [:]
        for p in model?.playlists ?? [] {
            let k = String(Data(p.syncIdentity.utf8).sha256Hex.prefix(20))
            pkOf[p.id] = k
            if pidOf[k] == nil { pidOf[k] = p.id }
        }
        return (pkOf, pidOf, Set(pkOf.values))
    }

    // MARK: where

    private func transport(_ mode: String, _ keys: SyncKeys) throws -> SyncTransport {
        if mode == "folder" {
            guard let f = folderURL() else { throw SyncError(message: "No sync folder chosen") }
            return FolderSync(folder: f, keys: keys)
        }
        return CloudSync(keys: keys)
    }

    func folderURL() -> URL? {
        guard let d = UserDefaults.standard.data(forKey: Self.folderKey) else { return nil }
        var stale = false
        guard let u = try? URL(resolvingBookmarkData: d, bookmarkDataIsStale: &stale) else { return nil }
        if stale, let fresh = try? u.bookmarkData() { UserDefaults.standard.set(fresh, forKey: Self.folderKey) }
        return u
    }

    func setFolder(_ url: URL) {
        let ok = url.startAccessingSecurityScopedResource()
        defer { if ok { url.stopAccessingSecurityScopedResource() } }
        if let d = try? url.bookmarkData() {
            UserDefaults.standard.set(d, forKey: Self.folderKey)
            folderName = url.lastPathComponent
        }
    }

    private func withFolder<T>(_ body: () async throws -> T) async rethrows -> T {
        let f = folderURL()
        let ok = f?.startAccessingSecurityScopedResource() ?? false
        defer { if ok { f?.stopAccessingSecurityScopedResource() } }
        return try await body()
    }

    // MARK: one round

    func cycle(full: Bool = false) async {
        guard cfg.on, let keys, let model else { return }
        if busy { again = true; return }
        busy = true
        lastRun = Date()
        var c = cfg
        do {
            try await withFolder {
                let t = try transport(c.mode, keys)
                let aad = { (dev: String) in "\(keys.vaultId)|\(dev)" }
                let now = AppModel.now
                let (pkOf, pidOf, pks) = playlistKeys()
                var db = loadDB()

                let all = full || c.since == nil || now - c.fullAt > 6 * 3_600_000
                var rows: [SyncRow] = []
                do { rows = try await t.list(since: all ? nil : c.since) } catch let e as SyncError where e.denied && c.pushedAt == 0 {}
                var devices = all ? [:] : c.devices
                for row in rows {
                    if c.since == nil || (SyncTime.ms(row.updated) ?? 0) > (SyncTime.ms(c.since!) ?? 0) { c.since = row.updated }
                    if row.device == c.device { devices[row.device] = Device(name: deviceName, at: row.updated); continue }
                    if let pl = try? keys.open(row.blob, aad: aad(row.device)) {
                        SyncRecords.mergePayload(&db, pl)
                        devices[row.device] = Device(name: String((pl["name"]?.string ?? "Device").prefix(60)), at: row.updated)
                    } else {
                        devices[row.device] = Device(name: "Can’t be read", at: row.updated, bad: 1)
                    }
                }
                if all { c.fullAt = now }
                // this device's state only now, after the last wait
                let pt = SyncRecords.profileTag(model.profileId)
                let local = SyncRecords.export(model.syncLocal(), pkOf: pkOf, profileTag: pt)
                let known = pt.isEmpty ? c.known : c.knownBy[pt] ?? []
                SyncRecords.markRemoved(&db, known: known, current: local, pks: pks, now: now, profileTag: pt)
                let gone = model.store.get("tuner.recentGone")?.array ?? []
                SyncRecords.markShowsRemoved(&db, gone: gone, pkOf: pkOf, now: now, profileTag: pt)
                SyncRecords.merge(&db, local)
                SyncRecords.merge(&db, model.profileRecords())
                SyncRecords.prune(&db, now: now)
                model.applySync(SyncRecords.apply(db, model.syncLocal(), pidOf: pidOf, pkOf: pkOf, profileTag: pt))
                model.applyProfiles(db)
                let nowKnown = Array(SyncRecords.export(model.syncLocal(), pkOf: pkOf, profileTag: pt).keys)
                if pt.isEmpty { c.known = nowKnown } else { c.knownBy[pt] = nowKnown }
                saveDB(db)

                var payload: [String: JSON] = ["v": 1, "name": .string(deviceName), "cleared": .number(db.cleared)]
                payload["recs"] = try JSON.parse(JSONEncoder().encode(db.recs))
                payload["clearedBy"] = .object((db.clearedBy ?? [:]).mapValues(JSON.number))
                let body = JSON.object(payload)
                let hash = try body.data().sha256Hex
                if hash != c.pushed || now - c.pushedAt > 7 * 86_400_000 || devices[c.device] == nil {
                    let at = try await t.put(device: c.device, blob: try keys.seal(body, aad: aad(c.device)))
                    c.pushed = hash
                    c.pushedAt = now
                    devices[c.device] = Device(name: deviceName, at: at ?? SyncTime.iso(Date()))
                }
                c.devices = devices
                // done: the shows removed meanwhile stay for the next round
                let left = (model.store.get("tuner.recentGone")?.array ?? []).filter { !gone.contains($0) }
                model.store.set("tuner.recentGone", .array(left))
                c.last = Last(at: AppModel.now, ok: true)
            }
        } catch {
            let denied = (error as? SyncError)?.denied ?? false
            c.last = Last(at: AppModel.now, ok: false,
                          error: denied ? "This code doesn’t work any more. If a new code was made on another device, turn sync off here and enter the new one."
                                        : error.localizedDescription)
        }
        // turned off or another code meanwhile: don't write this round over it
        if cfg.on && cfg.device == c.device && self.keys?.vaultId == keys.vaultId {
            cfg.known = c.known
            cfg.knownBy = c.knownBy
            cfg.since = c.since
            cfg.fullAt = c.fullAt
            cfg.devices = c.devices
            cfg.pushed = c.pushed
            cfg.pushedAt = c.pushedAt
            cfg.last = c.last
            save()
        }
        busy = false
        if again { again = false; soon(1) }
    }

    // MARK: on and off

    private static func newDeviceId() -> String {
        (0..<8).map { _ in String(format: "%02x", UInt8.random(in: 0...255)) }.joined()
    }

    private func start(_ secret: [UInt8], mode: String, keepDB: Bool = false) async {
        keys = SyncKeys(secret: secret)
        code = SyncCode.code(from: secret)
        model?.store.setSecret("sync-code", code)
        var c = Config()
        c.on = true
        c.mode = mode
        c.device = cfg.device.isEmpty ? Self.newDeviceId() : cfg.device
        cfg = c
        save()
        if !keepDB { saveDB(SyncDB()) }
        await cycle(full: true)
    }

    func create(mode: String) async {
        message = ""
        await start(SyncCode.newSecret(), mode: mode)
        if let l = cfg.last, !l.ok { message = l.error ?? "" }
    }

    func join(_ text: String, mode: String) async -> Bool {
        message = ""
        guard let secret = SyncCode.secret(from: text) else {
            message = "That code isn’t right. Check it and try again: it has 27 letters and digits."
            return false
        }
        let k = SyncKeys(secret: secret)
        var rows: [SyncRow] = []
        do {
            rows = try await withFolder { try await transport(mode, k).list(since: nil) }
        } catch let e as SyncError where e.denied {
        } catch {
            message = error.localizedDescription
            return false
        }
        if rows.isEmpty {
            message = mode == "folder"
                ? "Nothing has been synced with this code in this folder yet. Check the code and the folder, or turn sync on on the other device first."
                : "Nothing has been synced with this code yet. Check the code, or turn sync on on the other device first."
            return false
        }
        await start(secret, mode: mode)
        return true
    }

    /// a new code: every device that only knows the old one is shut out
    func changeCode() async {
        guard let old = keys else { return }
        let mode = cfg.mode
        await start(SyncCode.newSecret(), mode: mode, keepDB: true)
        try? await withFolder { try await transport(mode, old).remove(device: nil) }
    }

    func stop(everywhere: Bool) async {
        if let keys {
            do {
                try await withFolder { try await transport(cfg.mode, keys).remove(device: everywhere ? nil : cfg.device) }
            } catch {
                if everywhere { message = "Couldn’t delete the synced copy: \(error.localizedDescription)" }
            }
        }
        timer?.invalidate()
        timer = nil
        keys = nil
        code = ""
        model?.store.setSecret("sync-code", nil)
        var c = Config()
        c.mode = cfg.mode
        c.device = cfg.device
        cfg = c
        save()
        saveDB(SyncDB())
    }

    func removeDevice(_ id: String) async {
        guard let keys else { return }
        do {
            try await withFolder { try await transport(cfg.mode, keys).remove(device: id) }
            cfg.devices[id] = nil
            save()
        } catch {
            message = error.localizedDescription
        }
    }
}
