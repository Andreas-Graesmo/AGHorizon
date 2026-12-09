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

    @Published private(set) var playlists: [Playlist]
    @Published private(set) var status: [String: LoadState] = [:]
    @Published private(set) var items: [Mode: [Item]] = [:]
    @Published private(set) var loading: Set<Mode> = []

    @Published private(set) var guides: [String: Guide] = [:]          // playlist id -> its XMLTV guide
    @Published private(set) var guideState: [String: LoadState] = [:]
    @Published private(set) var short: [String: [Programme]] = [:]     // channel uid -> Xtream's short guide

    @Published private(set) var favs: [String]
    @Published private(set) var favdata: [String: JSON]
    @Published private(set) var recent: [JSON]
    @Published private(set) var progress: [String: JSON]

    init(store: Store = .standard(secrets: KeychainSecrets())) {
        self.store = store
        library = Library(fileText: { p in try? String(contentsOf: AppModel.fileURL(p.id), encoding: .utf8) })
        playlists = store.playlists
        favs = (store.get("tuner.favs")?.array ?? []).compactMap(\.string)
        favdata = store.get("tuner.favdata")?.object ?? [:]
        recent = store.get("tuner.recent")?.array ?? []
        progress = store.get("tuner.progress")?.object ?? [:]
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
    }

    func list(_ mode: Mode) -> [Item] { items[mode] ?? [] }

    /// an item by its uid, among what is loaded
    func item(_ uid: String) -> Item? {
        for m in [Mode.live, .movie, .series] { if let it = items[m]?.first(where: { $0.uid == uid }) { return it } }
        return nil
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
        store.set("tuner.favs", .array(favs.map(JSON.string)))
        store.set("tuner.favdata", .object(favdata))
    }

    func pushRecent(_ it: Item) {
        var s = Self.snap(it)
        s["ts"] = .number(Self.now)
        recent = Array(([JSON.object(s)] + recent.filter { $0["uid"]?.string != it.uid }).prefix(60))
        store.set("tuner.recent", .array(recent))
    }

    func clearRecent() {
        recent = []
        store.set("tuner.recent", .array([]))
    }

    struct Progress {
        var t: Double, d: Double, watched: Bool
        var fraction: Double { watched ? 1 : d > 0 ? min(1, t / d) : 0 }
    }

    func progress(_ uid: String) -> Progress? {
        guard let p = progress[uid], let t = p["t"]?.number else { return nil }
        return Progress(t: t, d: p["d"]?.number ?? 0, watched: (p["w"]?.number ?? 0) != 0)
    }

    /// where to start: where you stopped, unless that was the very start or the end (mobile.js iosPlay)
    func startAt(_ it: Item) -> Double {
        guard it.isVod, let p = progress(it.uid), !p.watched, p.t > 10, p.d == 0 || p.d - p.t > 20 else { return 0 }
        return p.t
    }

    func saveProgress(_ it: Item, t: Double, d: Double) {
        guard it.kind == .movie || it.kind == .episode, d.isFinite, d >= 60 else { return }
        progress[it.uid] = ["t": .number(t), "d": .number(d), "w": .number(d - t < min(90, d * 0.04) ? 1 : 0), "ts": .number(Self.now)]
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
        store.set("tuner.progress", .object(progress))
    }

    /// films and episodes started but not finished, newest first
    var continueWatching: [JSON] {
        recent.filter { r in
            guard let uid = r["uid"]?.string, let p = progress(uid) else { return false }
            return !p.watched && p.t > 10
        }
    }
}
