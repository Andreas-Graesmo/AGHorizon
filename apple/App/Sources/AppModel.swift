import AGHorizonKit
import SwiftUI

/// How a playlist is doing
enum LoadState: Equatable {
    case loading, ok
    case failed(String)
}

/// The app's state: playlists and what is in them, and one profile's favorites, history and where you stopped –
/// stored under the same keys and in the same shape as the web app's (core.js), so sync can carry them.
@MainActor
final class AppModel: ObservableObject {
    let store: Store
    let library: Library

    @Published private(set) var playlists: [Playlist] { didSet { listsChanged() } }
    @Published private(set) var status: [String: LoadState] = [:]
    @Published private(set) var items: [Mode: [Item]] = [:] { didSet { listsChanged() } }
    @Published private(set) var loading: Set<Mode> = []

    @Published private(set) var guides: [String: Guide] = [:]          // playlist id -> its XMLTV guide
    @Published private(set) var guideState: [String: LoadState] = [:]
    @Published private(set) var short: [String: [Programme]] = [:]     // channel uid -> Xtream's short guide

    @Published private(set) var favs: [String] { didSet { listsChanged() } }
    @Published private(set) var favdata: [String: JSON]
    @Published private(set) var recent: [JSON]
    /// Where you stopped, by uid. Not announced on every write: playback writes it every 5 s, and each time every view
    /// that follows the model was drawn again, the whole catalogue with it. A change you make is announced at once;
    /// one from playback when a title becomes watched, and otherwise at most once a minute (saveProgress).
    private(set) var progress: [String: JSON] { willSet { if !quietProgress { objectWillChange.send() } } }
    private var quietProgress = false
    private var progressAnnounced = 0.0

    /// What the lists views are made from changed: the views kept below are made again, the index of uids too
    private(set) var listVersion = 0
    private var uidIndex: [String: Item]?
    private var viewCache: [String: (version: Int, list: [Item])] = [:]
    private func listsChanged() {
        listVersion &+= 1
        uidIndex = nil
        viewCache.removeAll()
    }

    /// A list a view shows (filtered and sorted), kept until the lists or the key change: a view is drawn again often
    /// (each time the model changes), and sorting tens of thousands of titles each time was most of the work.
    func cachedList(_ key: String, _ make: () -> [Item]) -> [Item] {
        let k = "\(key)|\(store.get("tuner.hiddenCats")?.hashValue ?? 0)"
        if let c = viewCache[k], c.version == listVersion { return c.list }
        let list = make()
        if viewCache.count > 24 { viewCache.removeAll() }
        viewCache[k] = (listVersion, list)
        return list
    }

    init(store: Store = .standard(secrets: KeychainSecrets())) {
        self.store = store
        library = Library(fileText: { p in try? String(contentsOf: AppModel.fileURL(p.id), encoding: .utf8) })
        playlists = store.playlists
        favs = []
        favdata = [:]
        recent = []
        progress = [:]
        // this device starts as a set profile, when it has one (Settings › Profiles › Start as)
        if let d = store.get("tuner.profileDefault")?.string, !d.isEmpty, profilesList().contains(where: { $0.id == d }) {
            store.switchProfile(d)
        }
        profiles = profilesList()
        loadProfileState()
    }

    /// what one profile has: read again when switching
    private func loadProfileState() {
        favs = (store.get("tuner.favs")?.array ?? []).compactMap(\.string)
        favdata = store.get("tuner.favdata")?.object ?? [:]
        recent = store.get("tuner.recent")?.array ?? []
        progress = store.get("tuner.progress")?.object ?? [:]
    }

    /// something sync carries changed here (sync.js SYNC_WATCH)
    var changed: ((String) -> Void)?
    private var applying = false

    private func persist(_ k: String, _ v: JSON) {
        store.set(k, v)
        if !applying { changed?(k) }
    }

    // MARK: profiles (profiles.js)

    struct Profile: Identifiable, Hashable {
        var id: String
        var name: String
        var ts: Double
    }

    @Published private(set) var profiles: [Profile] = []
    var profileId: String { store.profile }
    var currentProfile: Profile { profiles.first { $0.id == profileId } ?? profiles[0] }

    private func profilesList() -> [Profile] {
        var list = (store.get("tuner.profiles")?.array ?? []).compactMap { j -> Profile? in
            guard let id = j["id"]?.string, id.range(of: "^[a-z0-9]{1,16}$", options: .regularExpression) != nil,
                  let name = j["name"]?.string, !name.isEmpty else { return nil }
            return Profile(id: id, name: name, ts: j["ts"]?.number ?? 1)
        }
        if !list.contains(where: { $0.id == "main" }) { list.insert(Profile(id: "main", name: "Main", ts: 1), at: 0) }
        return list
    }

    private func saveProfiles(_ list: [Profile]) {
        profiles = list
        persist("tuner.profiles", .array(list.map { ["id": .string($0.id), "name": .string($0.name), "ts": .number($0.ts)] }))
    }

    func switchProfile(_ id: String) {
        guard id != profileId, profiles.contains(where: { $0.id == id }) else { return }
        store.switchProfile(id)
        loadProfileState()
        objectWillChange.send()
        changed?("profile")
    }

    func addProfile(_ name: String) {
        let n = String(name.trimmingCharacters(in: .whitespaces).prefix(30))
        guard !n.isEmpty else { return }
        saveProfiles(profiles + [Profile(id: TextTools.randomId(), name: n, ts: Self.now)])
    }

    func renameProfile(_ id: String, _ name: String) {
        let n = String(name.trimmingCharacters(in: .whitespaces).prefix(30))
        guard !n.isEmpty else { return }
        saveProfiles(profiles.map { $0.id == id ? Profile(id: id, name: n, ts: Self.now) : $0 })
    }

    func deleteProfile(_ id: String) {
        guard id != "main" else { return }
        if id == profileId { switchProfile("main") }
        var gone = (store.get("tuner.profilesGone")?.array ?? []).filter { $0["id"]?.string != id }
        gone.append(["id": .string(id), "ts": .number(Self.now)])
        store.set("tuner.profilesGone", .array(gone))
        store.forgetProfile(id)
        if store.get("tuner.profileDefault")?.string == id { store.set("tuner.profileDefault", "") }
        saveProfiles(profiles.filter { $0.id != id })
    }

    var profileDefault: String {
        get { store.get("tuner.profileDefault")?.string ?? "" }
        set { store.set("tuner.profileDefault", .string(newValue)); objectWillChange.send() }
    }

    /// the list of profiles as sync records ("u|*|<id>")
    func profileRecords() -> [String: SyncRecord] {
        var recs: [String: SyncRecord] = [:]
        for p in profiles where p.id != "main" || p.ts > 1 { recs["u|*|\(p.id)"] = SyncRecord(v: ["name": .string(p.name)], ts: p.ts) }
        for g in store.get("tuner.profilesGone")?.array ?? [] {
            if let id = g["id"]?.string { recs["u|*|\(id)"] = SyncRecord(deletedAt: g["ts"]?.number ?? 0) }
        }
        return recs
    }

    /// profiles added, renamed or removed on another device
    func applyProfiles(_ db: SyncDB) {
        var here = Dictionary(uniqueKeysWithValues: profiles.map { ($0.id, $0) })
        var order = profiles.map(\.id)
        var changedAny = false
        for (k, r) in db.recs where k.hasPrefix("u|*|") {
            let id = String(k.dropFirst(4))
            guard id.range(of: "^[a-z0-9]{1,16}$", options: .regularExpression) != nil else { continue }
            let mine = here[id]
            if r.deleted {
                if id != "main", let mine, mine.ts <= r.ts {
                    here[id] = nil
                    order.removeAll { $0 == id }
                    store.forgetProfile(id)
                    changedAny = true
                }
            } else if mine == nil || mine!.ts < r.ts {
                if mine == nil { order.append(id) }
                here[id] = Profile(id: id, name: String((r.v?["name"]?.string ?? "Profile").prefix(30)), ts: r.ts)
                changedAny = true
            }
        }
        guard changedAny else { return }
        applying = true
        saveProfiles(order.compactMap { here[$0] })
        applying = false
        if here[profileId] == nil { switchProfile("main") }
    }

    // MARK: the Football page's teams (synced)

    var footballTeams: [String] { (store.get("tuner.fbTeams")?.array ?? []).compactMap(\.string) }

    func toggleFootballTeam(_ id: String) {
        var ids = footballTeams
        if let i = ids.firstIndex(of: id) {
            ids.remove(at: i)
        } else {
            ids.append(id)
            var at = store.get("tuner.fbTeamsAt")?.object ?? [:]
            at[id] = .number(Self.now)
            persist("tuner.fbTeamsAt", .object(at))
        }
        persist("tuner.fbTeams", .array(ids.map(JSON.string)))
        objectWillChange.send()
    }

    // MARK: sync's view of this profile

    /// Recently viewed, where you stopped, favorites and the Football page's teams, as sync wants them
    func syncLocal() -> SyncLocal {
        var l = SyncLocal()
        l.progress = progress
        l.recent = recent
        l.favs = favs
        l.favdata = favdata
        let at = store.get("tuner.fbTeamsAt")?.object ?? [:]
        l.fbTeams = (store.get("tuner.fbTeams")?.array ?? []).compactMap(\.string).map { ["id": .string($0), "ts": at[$0] ?? 1] }
        return l
    }

    /// what sync merged: put it in place, without counting it as a change here
    func applySync(_ next: SyncLocal) {
        applying = true
        defer { applying = false }
        let teams = next.fbTeams.compactMap { $0["id"]?.string }
        if JSON.array(teams.map(JSON.string)) != store.get("tuner.fbTeams") ?? .array([]) {
            persist("tuner.fbTeams", .array(teams.map(JSON.string)))
            persist("tuner.fbTeamsAt", .object(Dictionary(next.fbTeams.compactMap { t in t["id"]?.string.map { ($0, t["ts"] ?? 1) } }, uniquingKeysWith: { $1 })))
        }
        if next.progress != progress { progress = next.progress; persist("tuner.progress", .object(progress)) }
        if next.recent != recent { recent = next.recent; persist("tuner.recent", .array(recent)) }
        if next.favs != favs || next.favdata != favdata {
            favs = next.favs
            favdata = next.favdata
            persist("tuner.favs", .array(favs.map(JSON.string)))
            persist("tuner.favdata", .object(favdata))
        }
    }

    static var now: Double { (Date().timeIntervalSince1970 * 1000).rounded() }

    // MARK: playlists

    /// M3U playlists added as a file: their text, kept by the app
    nonisolated static func fileURL(_ id: String) -> URL {
        let dir = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("Playlist files", isDirectory: true)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir.appendingPathComponent("\(id).m3u")
    }

    func playlist(_ id: String) -> Playlist? { playlists.first { $0.id == id } }

    func save(_ p: Playlist, fileText: String? = nil) {
        var p = p
        if let fileText { try? fileText.write(to: Self.fileURL(p.id), atomically: true, encoding: .utf8) }
        p.updated = Self.now
        if let i = playlists.firstIndex(where: { $0.id == p.id }) {
            playlists[i] = p
        } else {
            p.added = Self.now
            playlists.append(p)
        }
        store.playlists = playlists
        changed?("tuner.playlists")
        Task {
            await library.forget(p.id)
            await loadAll(force: false)
        }
    }

    func remove(_ p: Playlist) {
        playlists.removeAll { $0.id == p.id }
        store.playlists = playlists
        try? FileManager.default.removeItem(at: Self.fileURL(p.id))
        status[p.id] = nil
        for (m, list) in items { items[m] = list.filter { $0.pid != p.id } }
        Task { await library.forget(p.id) }
    }

    func loadAll(force: Bool) async {
        await withTaskGroup(of: Void.self) { g in
            for m in [Mode.live, .movie, .series] { g.addTask { await self.load(m, force: force) } }
        }
    }

    func load(_ mode: Mode, force: Bool = false) async {
        if loading.contains(mode) && !force { return }
        loading.insert(mode)
        defer { loading.remove(mode) }
        var all: [Item] = []
        for p in playlists {
            if status[p.id] == nil { status[p.id] = .loading }
            do {
                all += try await library.items(p, mode, force: force)
                status[p.id] = .ok
            } catch {
                status[p.id] = .failed(error.localizedDescription)
            }
        }
        items[mode] = all
        loaded?(mode)
    }

    /// a section's lists arrived (New episodes looks at the series)
    var loaded: ((Mode) -> Void)?
    /// the subtitles' look changed (the player shows it at once)
    var lookChanged: (() -> Void)?

    /// each playlist's movies or series, the playlists in their order (ui.js catalogues)
    func catalogues(_ mode: Mode) -> [[Item]] {
        let all = shown(mode)
        return playlists.map { p in all.filter { $0.pid == p.id } }.filter { !$0.isEmpty }
    }

    func list(_ mode: Mode) -> [Item] { items[mode] ?? [] }

    /// an item by its uid, among what is loaded
    func item(_ uid: String) -> Item? {
        // from an index made once per change of the lists (not a search through every title, per card)
        if uidIndex == nil {
            var m: [String: Item] = [:]
            for mode in [Mode.live, .movie, .series] { for it in items[mode] ?? [] where m[it.uid] == nil { m[it.uid] = it } }
            uidIndex = m
        }
        return uidIndex?[uid]
    }

    // MARK: the TV guide

    func loadGuides(force: Bool = false) async {
        for p in playlists {
            guideState[p.id] = .loading
            do {
                guides[p.id] = try await library.guide(p, force: force)
                guideState[p.id] = .ok
            } catch {
                guides[p.id] = nil
                guideState[p.id] = .failed(error.localizedDescription)
            }
        }
    }

    /// a channel's programmes: from the guide, else Xtream's short guide for it (asked for when it plays)
    func programmes(_ ch: Item) -> [Programme]? {
        if let l = guides[ch.pid]?.programmes(for: ch) { return l }
        if let l = short[ch.uid], !l.isEmpty { return l }
        return nil
    }

    func loadShortGuide(_ ch: Item) async {
        guard ch.xtream, guides[ch.pid]?.programmes(for: ch) == nil, let p = playlist(ch.pid) else { return }
        let l = await library.shortGuide(ch, p)
        if !l.isEmpty { short[ch.uid] = l }
    }

    /// a programme from the channel's archive, as an item to play
    func catchUp(_ ch: Item, _ prog: Programme) async -> Item? {
        guard let p = playlist(ch.pid), Xtream.canCatchUp(ch, prog) else { return nil }
        return Xtream.catchUp(ch, prog, p, timeZone: await library.timeZone(p))
    }

    // MARK: favorites, history, where you stopped

    /// just enough to list an item later (core.js snap)
    static func snap(_ it: Item) -> [String: JSON] {
        var o: [String: JSON] = [
            "uid": .string(it.uid), "pid": .string(it.pid), "id": .string(it.id), "kind": .string(it.kind.rawValue),
            "name": .string(it.name), "logo": .string(it.logo), "group": .string(it.group), "year": .string(it.year),
            "rating": .string(it.rating), "seriesUid": .string(it.seriesUid), "seriesName": .string(it.seriesName),
            "season": .number(Double(it.season)), "num": .number(Double(it.num)),
        ]
        if !it.seriesLogo.isEmpty { o["seriesLogo"] = .string(it.seriesLogo) }
        return o
    }

    /// a card's title as kept in Recently viewed or the favorites: for what isn't loaded (an episode never is; a
    /// channel or a film whose playlist isn't), so its menu still has what fits it
    func snapItem(_ uid: String) -> Item? {
        guard let j = recent.first(where: { $0["uid"]?.string == uid }) ?? favdata[uid] else { return nil }
        return Self.item(fromSnap: j)
    }

    static func item(fromSnap j: JSON) -> Item? {
        guard let uid = j["uid"]?.string, let pid = j["pid"]?.string, let kind = Item.Kind(rawValue: j["kind"]?.string ?? "") else { return nil }
        let id = j["id"]?.string ?? (uid.hasPrefix(pid + ":") ? String(uid.dropFirst(pid.count + 1)) : "")
        var it = Item(uid: uid, pid: pid, id: id, kind: kind, name: j["name"]?.string ?? "")
        it.logo = j["logo"]?.string ?? ""
        it.group = j["group"]?.string ?? ""
        it.year = j["year"]?.string ?? ""
        it.rating = j["rating"]?.string ?? ""
        it.seriesUid = j["seriesUid"]?.string ?? ""
        it.seriesName = j["seriesName"]?.string ?? ""
        it.seriesLogo = j["seriesLogo"]?.string ?? ""
        it.season = Int(j["season"]?.number ?? 0)
        it.num = Int(j["num"]?.number ?? 0)
        return it
    }

    /// an episode's series: loaded, kept, or made from what the episode knows of it
    func seriesOf(_ ep: Item) -> Item? {
        guard !ep.seriesUid.isEmpty else { return nil }
        if let s = item(ep.seriesUid) ?? snapItem(ep.seriesUid) { return s }
        let id = ep.seriesUid.hasPrefix(ep.pid + ":") ? String(ep.seriesUid.dropFirst(ep.pid.count + 1)) : ""
        var s = Item(uid: ep.seriesUid, pid: ep.pid, id: id, kind: .series, name: ep.seriesName)
        s.logo = ep.seriesLogo
        return s
    }

    func isFav(_ uid: String) -> Bool { favs.contains(uid) }

    func toggleFav(_ it: Item) {
        if let i = favs.firstIndex(of: it.uid) {
            favs.remove(at: i)
            favdata[it.uid] = nil
        } else {
            favs.append(it.uid)
            var s = Self.snap(it)
            s["ts"] = .number(Self.now)
            favdata[it.uid] = .object(s)
        }
        persist("tuner.favs", .array(favs.map(JSON.string)))
        persist("tuner.favdata", .object(favdata))
    }

    /// a favorite out, known only by its snapshot (its playlist not loaded)
    func removeFav(_ uid: String) {
        guard let i = favs.firstIndex(of: uid) else { return }
        favs.remove(at: i)
        favdata[uid] = nil
        persist("tuner.favs", .array(favs.map(JSON.string)))
        persist("tuner.favdata", .object(favdata))
    }

    func pushRecent(_ it: Item) {
        var s = Self.snap(it)
        s["ts"] = .number(Self.now)
        recent = Array(([JSON.object(s)] + recent.filter { $0["uid"]?.string != it.uid }).prefix(60))
        persist("tuner.recent", .array(recent))
    }

    func clearRecent() {
        recent = []
        persist("tuner.recent", .array([]))
        changed?("cleared")
    }

    /// one thing out of Recently viewed; for a show, all of it (ui.js), and sync is told so its older episodes go too
    func removeRecent(_ uid: String) {
        guard let r = recent.first(where: { $0["uid"]?.string == uid }) else { return }
        let kind = r["kind"]?.string ?? ""
        let show = kind == "episode" || kind == "series" ? Self.showKey(r) : nil
        recent = recent.filter { show != nil ? Self.showKey($0) != show : $0["uid"]?.string != uid }
        persist("tuner.recent", .array(recent))
        if let show {
            var gone = store.get("tuner.recentGone")?.array ?? []
            gone.append(["uid": .string(show), "ts": .number(Self.now)])
            persist("tuner.recentGone", .array(Array(gone.suffix(50))))
        }
    }

    static func showKey(_ r: JSON) -> String {
        let s = r["seriesUid"]?.string ?? ""
        return s.isEmpty ? r["uid"]?.string ?? "" : s
    }

    struct Progress {
        var t: Double, d: Double, watched: Bool
        var fraction: Double { watched ? 1 : d > 0 ? min(1, t / d) : 0 }
    }

    func progress(_ uid: String) -> Progress? {
        guard let p = progress[uid], let t = p["t"]?.number else { return nil }
        return Progress(t: t, d: p["d"]?.number ?? 0, watched: (p["w"]?.number ?? 0) != 0)
    }

    /// where to start: where you stopped, unless that was the very start or the end
    func startAt(_ it: Item) -> Double {
        guard it.isVod, let p = progress(it.uid), !p.watched, p.t > 10, p.d == 0 || p.d - p.t > 20 else { return 0 }
        return p.t
    }

    func saveProgress(_ it: Item, t: Double, d: Double) {
        guard it.kind == .movie || it.kind == .episode, d.isFinite, d >= 60 else { return }
        let watched = d - t < min(90, d * 0.04)
        let at = Date().timeIntervalSince1970
        quietProgress = progress(it.uid)?.watched == watched && at - progressAnnounced < 60
        if !quietProgress { progressAnnounced = at }
        defer { quietProgress = false }
        progress[it.uid] = ["t": .number(t), "d": .number(d), "w": .number(watched ? 1 : 0), "ts": .number(Self.now)]
        persistProgress()
    }

    /// Mark as not watched: as if never started
    func clearProgress(_ uid: String) {
        progress[uid] = nil
        persistProgress()
    }

    func markWatched(_ it: Item, d: Double) {
        guard it.isVod else { return }
        progress[it.uid] = ["t": 0, "d": .number(d), "w": 1, "ts": .number(Self.now)]
        persistProgress()
    }

    private func persistProgress() {
        if progress.count > 500 {
            let old = progress.keys.sorted { (progress[$0]?["ts"]?.number ?? 0) < (progress[$1]?["ts"]?.number ?? 0) }
            for k in old.prefix(progress.count - 500) { progress[k] = nil }
        }
        persist("tuner.progress", .object(progress))
    }

    /// films and episodes started but not finished, newest first
    var continueWatching: [JSON] {
        recent.filter { r in
            guard let uid = r["uid"]?.string, let p = progress(uid) else { return false }
            return !p.watched && p.t > 10
        }
    }
}

extension AppModel {
    /// Settings › Playback: the next episode plays when one ends (on unless switched off)
    var autonext: Bool {
        get { store.get("tuner.autonext")?.bool ?? true }
        set { store.set("tuner.autonext", .bool(newValue)); objectWillChange.send() }
    }
}

/// Settings › Dashboard (ui.js DASH_ROWS, dashRows, dashOrder): which rows Home shows, and in which order
extension AppModel {
    /// [id, name, what it is]
    static let dashRows: [(id: String, name: String, about: String)] = [
        ("favorites", "Live now on your favorites", "Your favorite channels."),
        ("fav-vod", "Your favorite series and movies", ""),
        ("continue", "Continue watching", "Movies and episodes you started and haven’t finished, the next episode of the series you watch, and series you follow that got new episodes."),
        ("football", "Live football", "Your teams’ matches while they are on, one card per match with the channels showing it. Only shows during a match."),
        ("recent-live", "Recently watched live TV", ""),
        ("recent-series", "Recently watched series", ""),
        ("recent-movies", "Recently watched movies", ""),
        ("trending", "Trending this week", "Or Recently added, when Trending isn’t available."),
    ]

    struct DashRow: Hashable { var id: String; var on: Bool }

    /// the rows as set: a row the saved list doesn't know goes in at its usual place, on
    var dashRowsSet: [DashRow] {
        let known = Set(Self.dashRows.map(\.id))
        var out = (store.get("tuner.dashRows")?.array ?? []).compactMap { j -> DashRow? in
            guard let id = j["id"]?.string, known.contains(id) else { return nil }
            return DashRow(id: id, on: j["on"]?.bool ?? true)
        }
        for (i, r) in Self.dashRows.enumerated() where !out.contains(where: { $0.id == r.id }) {
            let prev = i > 0 ? (out.firstIndex { $0.id == Self.dashRows[i - 1].id } ?? -1) : -1
            out.insert(DashRow(id: r.id, on: true), at: prev + 1)
        }
        return out
    }

    func setDashRows(_ rows: [DashRow]) {
        store.set("tuner.dashRows", .array(rows.map { .object(["id": .string($0.id), "on": .bool($0.on)]) }))
        objectWillChange.send()
    }

    /// auto sort: on unless switched off
    var dashAuto: Bool {
        get { store.get("tuner.dashAuto")?.bool ?? true }
        set {
            if !newValue { setDashRows(dashOrder) }   // the arrows start from the order auto sort had
            store.set("tuner.dashAuto", .bool(newValue))
            objectWillChange.send()
        }
    }

    /// the rows in the order Home shows them: auto sort puts favorites first, then live football, what you are
    /// watching and new episodes, then Recently watched with the kind watched last first, Trending last
    var dashOrder: [DashRow] {
        let rows = dashRowsSet
        guard dashAuto else { return rows }
        let first = ["favorites", "fav-vod", "football", "continue"]
        let kinds = ["live": "recent-live", "episode": "recent-series", "series": "recent-series", "movie": "recent-movies"]
        var last: [String: Int] = [:]
        for (i, r) in recent.enumerated() {
            if let id = kinds[r["kind"]?.string ?? ""], last[id] == nil, playlist(r["pid"]?.string ?? "") != nil { last[id] = i }
        }
        func rank(_ r: DashRow) -> Int {
            if let f = first.firstIndex(of: r.id) { return f }
            if let l = last[r.id] { return 10 + l }
            return r.id == "trending" ? 1_000_000 : 100_000 + (Self.dashRows.firstIndex { $0.id == r.id } ?? 0)
        }
        return rows.enumerated().sorted { (rank($0.element), $0.offset) < (rank($1.element), $1.offset) }.map(\.element)
    }
}
