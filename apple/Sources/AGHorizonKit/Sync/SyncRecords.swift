import Foundation

/// Sync's records (sync-core.js): Recently viewed, where you stopped, favorites and football teams as records that
/// mean the same on every device. Inside the app an item is "<playlist id>:<rest>", and the playlist id is random per
/// device; a record key puts the playlist's sync key in its place: "p|<playlist key>|m4711".
/// A record is { v: value, ts } or, for something removed, { del: 1, ts }. The type letter is p (progress),
/// r (recently viewed), f (favorite) or t (team), with "~<profile>" after it for a profile other than the first.
public struct SyncRecord: Codable, Hashable, Sendable {
    public var v: JSON?
    public var ts: Double
    public var del: Int?

    public init(v: JSON?, ts: Double) { self.v = v; self.ts = ts }
    public init(deletedAt ts: Double) { self.ts = ts; self.del = 1 }
    public var deleted: Bool { (del ?? 0) != 0 }

    public func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        if deleted { try c.encode(1, forKey: .del) } else { try c.encodeIfPresent(v, forKey: .v) }
        try c.encode(ts, forKey: .ts)
    }
}

/// Everything synced: also the records for playlists that aren't on this device, passed on until they are
public struct SyncDB: Codable, Sendable {
    public var recs: [String: SyncRecord] = [:]
    public var cleared: Double = 0                   // Recently viewed cleared (the first profile)
    public var clearedBy: [String: Double]? = nil    // … another profile's, by "~<id>"

    public init() {}

    /// tolerant: an older or partly written blob still opens, and a record that isn't one is skipped
    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        let raw = (try? c.decode([String: JSON].self, forKey: .recs)) ?? [:]
        for (k, r) in raw {
            guard case .number(let ts)? = r["ts"] else { continue }
            recs[k] = (r["del"]?.number ?? 0) != 0 ? SyncRecord(deletedAt: ts) : SyncRecord(v: r["v"], ts: ts)
        }
        cleared = (try? c.decode(Double.self, forKey: .cleared)) ?? 0
        clearedBy = try? c.decode([String: Double].self, forKey: .clearedBy)
    }
}

/// one profile's things, as the app keeps them (tuner.progress, tuner.recent, tuner.favs, tuner.favdata, tuner.fbTeams)
public struct SyncLocal: Sendable {
    public var progress: [String: JSON] = [:]   // uid -> { t, d, w, ts }
    public var recent: [JSON] = []              // snapshots with ts, newest first
    public var favs: [String] = []
    public var favdata: [String: JSON] = [:]    // uid -> snapshot with ts
    public var fbTeams: [JSON] = []             // { id, ts }

    public init() {}

    /// from and to the stored shape: { progress, recent, favs, favdata, fbTeams }
    public init(json: JSON) {
        progress = json["progress"]?.object ?? [:]
        recent = json["recent"]?.array ?? []
        favs = (json["favs"]?.array ?? []).compactMap(\.string)
        favdata = json["favdata"]?.object ?? [:]
        fbTeams = json["fbTeams"]?.array ?? []
    }

    public var json: JSON {
        ["progress": .object(progress), "recent": .array(recent), "favs": .array(favs.map(JSON.string)),
         "favdata": .object(favdata), "fbTeams": .array(fbTeams)]
    }
}

extension Array {
    /// sorted, keeping equal elements in the order they were in (as JavaScript's sort does)
    func stableSorted(by less: (Element, Element) -> Bool) -> [Element] {
        enumerated().sorted { less($0.element, $1.element) || (!less($1.element, $0.element) && $0.offset < $1.offset) }.map(\.element)
    }
}

public enum SyncRecords {
    static let day = 86_400_000.0

    public static func split(_ uid: String) -> (pid: String?, rest: String) {
        guard let i = uid.firstIndex(of: ":"), i > uid.startIndex else { return (nil, uid) }
        return (String(uid[..<i]), String(uid[uid.index(after: i)...]))
    }

    public static func key(_ ty: String, _ pk: String, _ rest: String) -> String { "\(ty)|\(pk)|\(rest)" }

    public static func parse(_ k: String) -> (ty: String, pk: String, rest: String) {
        let parts = k.split(separator: "|", maxSplits: 2, omittingEmptySubsequences: false).map(String.init)
        return (parts.count > 0 ? parts[0] : "", parts.count > 1 ? parts[1] : "", parts.count > 2 ? parts[2] : "")
    }

    /// '' for the first profile, "~<id>" for another one
    public static func profileTag(_ profile: String) -> String { profile.isEmpty || profile == "main" ? "" : "~\(profile)" }

    static func ofProfile(_ k: String, _ pt: String) -> Bool {
        guard let bar = k.firstIndex(of: "|") else { return false }
        let ty = k[..<bar]
        return ty.count == 1 + pt.count && ty.dropFirst() == pt[...]
    }

    /// { t, d, w } with the keys the value has (JSON.stringify leaves out what is undefined)
    static func pick(_ v: JSON?, _ keys: [String]) -> [String: JSON] {
        var o: [String: JSON] = [:]
        for k in keys { if let x = v?[k] { o[k] = x } }
        return o
    }

    /// JS's `x || d` for a number
    static func or(_ x: JSON?, _ d: Double) -> Double { if let n = x?.number, n != 0, !n.isNaN { return n }; return d }

    static func cleared(_ db: SyncDB, _ pt: String) -> Double {
        pt.isEmpty ? db.cleared : db.clearedBy?[pt] ?? 0
    }

    /// a snapshot without this device's playlist id, and back
    public static func portable(_ s: JSON) -> JSON {
        var o = s.object ?? [:]
        let series = o["seriesUid"]?.string ?? ""
        for k in ["uid", "pid", "seriesUid", "ts"] { o[k] = nil }
        if !series.isEmpty { o["sr"] = .string(split(series).rest) }
        return .object(o)
    }

    public static func local(_ v: JSON, pid: String, rest: String) -> [String: JSON] {
        var o = v.object ?? [:]
        let sr = o["sr"]?.string ?? ""
        o["sr"] = nil
        o["uid"] = .string("\(pid):\(rest)")
        o["pid"] = .string(pid)
        o["seriesUid"] = .string(sr.isEmpty ? "" : "\(pid):\(sr)")
        return o
    }

    /// this device's history, progress and favorites as records. pkOf: playlist id -> playlist key; items from a
    /// playlist that isn't here any more are left out
    public static func export(_ st: SyncLocal, pkOf: [String: String], profileTag pt: String = "") -> [String: SyncRecord] {
        var recs: [String: SyncRecord] = [:]
        func put(_ ty: String, _ uid: String, _ v: JSON, _ ts: Double) {
            let (pid, rest) = split(uid)
            guard let pid, let pk = pkOf[pid] else { return }
            let k = key(ty + pt, pk, rest)
            if recs[k] == nil || recs[k]!.ts < ts { recs[k] = SyncRecord(v: v, ts: ts) }
        }
        for (uid, p) in st.progress where p != .null {
            if p == false || p.number == 0 { continue }
            put("p", uid, .object(pick(p, ["t", "d", "w"])), or(p["ts"], 0))
        }
        for r in st.recent { if let uid = r["uid"]?.string { put("r", uid, portable(r), or(r["ts"], 0)) } }
        for uid in st.favs { if let f = st.favdata[uid] { put("f", uid, portable(f), or(f["ts"], 1)) } }
        // the Football page's teams: the same on every playlist, so under "*"
        for t in st.fbTeams {
            if let id = t["id"]?.string, !id.isEmpty { recs[key("t" + pt, "*", id)] = SyncRecord(v: .object([:]), ts: or(t["ts"], 1)) }
        }
        return recs
    }

    /// the newer record wins; at the very same moment a removal wins
    static func wins(_ a: SyncRecord, _ b: SyncRecord?) -> Bool {
        guard let b else { return true }
        return a.ts > b.ts || (a.ts == b.ts && a.deleted && !b.deleted)
    }

    @discardableResult
    public static func merge(_ db: inout SyncDB, _ recs: [String: SyncRecord]) -> Bool {
        var changed = false
        for (k, r) in recs where wins(r, db.recs[k]) { db.recs[k] = r; changed = true }
        return changed
    }

    /// another device's whole blob: { recs, cleared, clearedBy, … }
    @discardableResult
    public static func mergePayload(_ db: inout SyncDB, _ payload: JSON) -> Bool {
        var recs: [String: SyncRecord] = [:]
        for (k, r) in payload["recs"]?.object ?? [:] {
            guard case .number(let ts)? = r["ts"] else { continue }
            recs[k] = (r["del"]?.number ?? 0) != 0 ? SyncRecord(deletedAt: ts) : SyncRecord(v: r["v"], ts: ts)
        }
        var changed = merge(&db, recs)
        if let c = payload["cleared"]?.number, c > db.cleared { db.cleared = c; changed = true }
        for (pt, at) in payload["clearedBy"]?.object ?? [:] {
            if case .number(let n) = at, n > cleared(db, pt) {
                var by = db.clearedBy ?? [:]
                by[pt] = n
                db.clearedBy = by
                changed = true
            }
        }
        return changed
    }

    /// What was here after the last sync but is gone now was removed on this device: say so, so it goes everywhere.
    /// Only for playlists that are here (pks), so removing a playlist doesn't remove its history on the others.
    @discardableResult
    public static func markRemoved(_ db: inout SyncDB, known: [String], current recs: [String: SyncRecord],
                                   pks: Set<String>, now: Double, profileTag pt: String = "") -> Bool {
        var changed = false
        for k in known where ofProfile(k, pt) {
            let pk = parse(k).pk
            if recs[k] != nil || !(pks.contains(pk) || pk == "*") { continue }
            if let r = db.recs[k], !r.deleted { db.recs[k] = SyncRecord(deletedAt: now); changed = true }
        }
        return changed
    }

    /// A show removed from Recently viewed (gone: [{ uid, ts }]): every episode of it in the records goes, also those
    /// this device no longer had, or an older episode would bring the show back.
    @discardableResult
    public static func markShowsRemoved(_ db: inout SyncDB, gone: [JSON], pkOf: [String: String], now: Double,
                                        profileTag pt: String = "") -> Bool {
        var changed = false
        for g in gone {
            guard let uid = g["uid"]?.string else { continue }
            let (pid, rest) = split(uid)
            guard let pid, let pk = pkOf[pid] else { continue }
            let gts = g["ts"]?.number ?? -.infinity   // no time: JS's "r.ts > undefined" is false, so every episode goes
            for (k, r) in db.recs {
                if r.deleted || !k.hasPrefix("r\(pt)|") || r.ts > gts { continue }   // watched again after it was removed: stays
                let p = parse(k)
                if p.pk == pk && (p.rest == rest || r.v?["sr"]?.string == rest) { db.recs[k] = SyncRecord(deletedAt: now); changed = true }
            }
        }
        return changed
    }

    /// The synced records -> this device's progress, Recently viewed and favorites. pidOf: playlist key -> the
    /// playlist id here. Items of playlists that aren't here stay as they are.
    public static func apply(_ db: SyncDB, _ st: SyncLocal, pidOf: [String: String], pkOf: [String: String],
                             profileTag pt: String = "") -> SyncLocal {
        func here(_ uid: String) -> Bool { split(uid).pid.map { pkOf[$0] != nil } ?? false }
        let clearedAt = cleared(db, pt)
        var progress: [String: JSON] = [:]
        var recent: [JSON] = []
        var favs: [(String, JSON?)] = []
        for (uid, p) in st.progress where !here(uid) { progress[uid] = p }
        for r in st.recent where !here(r["uid"]?.string ?? "") && or(r["ts"], 0) > clearedAt { recent.append(r) }
        for uid in st.favs where !here(uid) { favs.append((uid, st.favdata[uid])) }
        var teams: [(String, Double)] = []
        for (k, r) in db.recs.sorted(by: { $0.key < $1.key }) {   // a fixed order for records at the same moment
            if r.deleted || !ofProfile(k, pt) { continue }
            let (_, pk, rest) = parse(k)
            let ty = k.first.map(String.init) ?? ""
            if ty == "t" && pk == "*" { teams.append((rest, r.ts)); continue }
            guard let pid = pidOf[pk] else { continue }
            let uid = "\(pid):\(rest)"
            let v = r.v ?? .null
            switch ty {
            case "p":
                var o = pick(v, ["t", "d", "w"])
                o["ts"] = .number(r.ts)
                progress[uid] = .object(o)
            case "r":
                if r.ts > clearedAt {
                    var o = local(v, pid: pid, rest: rest)
                    o["ts"] = .number(r.ts)
                    recent.append(.object(o))
                }
            case "f":
                var o = local(v, pid: pid, rest: rest)
                o["ts"] = .number(r.ts)
                favs.append((uid, .object(o)))
            default: break
            }
        }
        recent = recent.stableSorted { or($0["ts"], 0) > or($1["ts"], 0) }
        favs = favs.stableSorted { or($0.1?["ts"], 0) < or($1.1?["ts"], 0) }   // oldest first: the order they were added
        let keep = progress.keys.sorted { or(progress[$0]?["ts"], 0) > or(progress[$1]?["ts"], 0) }.prefix(500)
        var out = SyncLocal()
        out.progress = Dictionary(uniqueKeysWithValues: keep.map { ($0, progress[$0]!) })
        out.recent = Array(recent.prefix(60))
        out.favs = favs.map(\.0)
        out.favdata = Dictionary(favs.compactMap { u, f in f.map { (u, $0) } }, uniquingKeysWith: { $1 })
        out.fbTeams = teams.sorted { $0.1 != $1.1 ? $0.1 < $1.1 : $0.0 < $1.0 }.map { ["id": .string($0.0), "ts": .number($0.1)] }
        return out
    }

    /// Keep the records from growing forever: removals kept 90 days, the newest 1500 progress and 200 history records
    public static func prune(_ db: inout SyncDB, now: Double) {
        let cap = ["p": 1500, "r": 200]
        var by: [String: [(String, Double)]] = ["p": [], "r": []]
        for (k, r) in db.recs {
            if r.deleted { if now - r.ts > 90 * day { db.recs[k] = nil }; continue }
            let ty = String(k.prefix(1))
            if ty == "r", let bar = k.firstIndex(of: "|"), r.ts <= cleared(db, String(k[k.index(after: k.startIndex)..<bar])) {
                db.recs[k] = nil
                continue
            }
            by[ty]?.append((k, r.ts))
        }
        for (ty, list) in by {
            for (k, _) in list.sorted(by: { $0.1 > $1.1 }).dropFirst(cap[ty]!) { db.recs[k] = nil }
        }
    }
}
