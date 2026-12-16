import AGHorizonKit
import SwiftUI

/// The dashboard's finds: TMDB's trending titles that are in the playlists (ui.js trendingItems), and new episodes of
/// the series you follow (newepisodes.js)
@MainActor
final class Discover: ObservableObject {
    let model: AppModel
    let tmdb: TMDB

    /// trending movies and series in the playlists whose length checks out, alternating, most popular first
    @Published private(set) var trending: [(it: Item, t: TMDBTitle)] = []
    /// the first answer about trending came (or failed): until then Home doesn't fall back to Recently added
    @Published private(set) var trendDone = false
    /// series uid -> { mod, at, eps: [episode id], list: [[episode id, season, num, title]] in order,
    /// fresh: [{ uid, season, num, title }], s: series snapshot }
    @Published private(set) var newEps: [String: JSON] = [:]
    /// series uid -> 1 followed / 0 not, as set in a card's menu
    @Published private(set) var neFollow: [String: JSON] = [:]
    /// a short notice at the bottom of the screen ("New episode of …")
    @Published var notice: String?

    private var trend: (movie: [TMDBTitle], tv: [TMDBTitle])?
    private var trendAt: Date?
    private var trendOk: [String: Bool]
    private var tried = Set<String>()
    private var checking = false
    private var indexes: [String: Trending.Index] = [:]   // "<pid>:<mode>:<count>" -> its lookups
    private var neBusy = false

    init(model: AppModel) {
        self.model = model
        tmdb = TMDB(key: Bundle.main.object(forInfoDictionaryKey: "AGHTMDBKey") as? String ?? "")
        trendOk = (model.store.get("tuner.trendOk")?.object ?? [:]).compactMapValues { j -> Bool? in
            if case .bool(let b) = j { return b }
            return j.number.map { $0 != 0 }
        }
        loadProfile()
        model.loaded = { [weak self] mode in
            guard let self else { return }
            if mode == .series { Task { await self.scanNewEpisodes() } }
            if mode != .live { self.match() }
        }
    }

    // MARK: trending

    /// asked once and again when 6 hours old
    func refreshTrending() async {
        guard tmdb.available else { trendDone = true; return }
        if let at = trendAt, Date().timeIntervalSince(at) < 6 * 3600 { return }
        trendAt = Date()
        if let t = try? await tmdb.trending() { trend = t }
        trendDone = true
        match()
    }

    private func index(_ items: [Item], _ mode: Mode) async -> Trending.Index {
        let k = "\(items.first?.pid ?? ""):\(mode.rawValue):\(items.count)"
        if let ix = indexes[k] { return ix }
        let ix = await Task.detached(priority: .utility) { Trending.Index(items) }.value
        indexes = indexes.filter { !$0.key.hasPrefix("\(items.first?.pid ?? ""):\(mode.rawValue):") }
        indexes[k] = ix
        return ix
    }

    private func match() {
        guard let tr = trend else { return }
        Task {
            var mi: [Trending.Index] = [], si: [Trending.Index] = []
            for l in model.catalogues(.movie) { mi.append(await index(l, .movie)) }
            for l in model.catalogues(.series) { si.append(await index(l, .series)) }
            let (mis, sis) = (mi, si)
            let (m, t) = await Task.detached(priority: .utility) { (Trending.match(tr.movie, mis), Trending.match(tr.tv, sis)) }.value
            var all: [(it: Item, t: TMDBTitle)] = []
            for i in 0..<max(m.count, t.count) {
                if i < m.count { all.append(m[i]) }
                if i < t.count { all.append(t[i]) }
            }
            show(all)
            verify(all)
        }
    }

    nonisolated private static func key(_ x: (it: Item, t: TMDBTitle)) -> String { "\(x.it.uid)|\(x.t.id)" }

    private func show(_ all: [(it: Item, t: TMDBTitle)]) {
        trending = all.filter { trendOk[Self.key($0)] == true }
    }

    /// A provider file much shorter or longer than the title on TMDB (a trailer, part of a cinema recording) isn't the
    /// real thing, so Trending leaves it out. Each title is checked once; the verdicts are kept (tuner.trendOk).
    private func verify(_ all: [(it: Item, t: TMDBTitle)]) {
        let todo = all.filter { trendOk[Self.key($0)] == nil && !tried.contains(Self.key($0)) }
        guard !checking, !todo.isEmpty else { return }
        checking = true
        for x in todo { tried.insert(Self.key(x)) }
        Task {
            // three at a time
            var queue = todo[...]
            while !queue.isEmpty {
                let batch = Array(queue.prefix(3))
                queue = queue.dropFirst(batch.count)
                let results = await withTaskGroup(of: (String, Bool?).self, returning: [(String, Bool?)].self) { g in
                    for x in batch { g.addTask { (Self.key(x), await self.check(x)) } }
                    var out: [(String, Bool?)] = []
                    for await r in g { out.append(r) }
                    return out
                }
                for (k, ok) in results { if let ok { trendOk[k] = ok } }
            }
            let keep = Set(all.map(Self.key))
            trendOk = trendOk.filter { keep.contains($0.key) }
            model.store.set("tuner.trendOk", .object(trendOk.mapValues { .bool($0) }))
            checking = false
            show(all)
        }
    }

    /// nil: couldn't tell, asked again next time the app starts
    private func check(_ x: (it: Item, t: TMDBTitle)) async -> Bool? {
        let series = x.it.kind == .series
        guard let tm = try? await tmdb.title(tv: series, id: String(x.t.id)), tm.runtime > 0 else { return true }
        if series { return Trending.lengthsMatch(Double(x.it.runtime), Double(tm.runtime)) }
        guard let p = model.playlist(x.it.pid), let d = try? await model.library.detail(x.it, p) else { return nil }
        return Trending.lengthsMatch(Trending.runtimeSecs(d.info) / 60, Double(tm.runtime))
    }

    // MARK: new episodes

    private static let recheck: Double = 12 * 3600e3   // a provider that sends no last_modified: looked at again after this long

    /// what this profile follows: read again when switching
    func loadProfile() {
        newEps = model.store.get("tuner.newEps")?.object ?? [:]
        neFollow = model.store.get("tuner.neFollow")?.object ?? [:]
    }

    private func saveNewEps() { model.store.set("tuner.newEps", .object(newEps)) }

    func newCount(_ uid: String) -> Int { following(uid) ? newEps[uid]?["fresh"]?.array?.count ?? 0 : 0 }

    /// followed for new episodes: as set in a card's menu; else your favorite series and the shows in your history
    func following(_ uid: String) -> Bool {
        if let on = neFollow[uid]?.number { return on != 0 }
        return model.isFav(uid) || model.recent.contains { r in
            (r["kind"]?.string == "series" ? r["uid"]?.string : r["seriesUid"]?.string) == uid
        }
    }

    func setFollowing(_ uid: String, _ on: Bool) {
        neFollow[uid] = .number(on ? 1 : 0)
        model.store.set("tuner.neFollow", .object(neFollow))
        if !on, case .object(var o)? = newEps[uid] {
            o["fresh"] = .array([])
            newEps[uid] = .object(o)
            saveNewEps()
        }
        if on { Task { await scanNewEpisodes() } }
    }

    /// The series of a playlist whose episodes are kept track of: those followed, and the shows in the history even
    /// when not followed (Continue watching needs their next episode)
    private func followed(_ pid: String) -> [String] {
        var out: [String] = []
        func add(_ s: String?) { if let s, !s.isEmpty, !out.contains(s) { out.append(s) } }
        for f in model.favdata.values where f["pid"]?.string == pid && f["kind"]?.string == "series" { add(f["uid"]?.string) }
        for r in model.recent where r["pid"]?.string == pid {
            let k = r["kind"]?.string
            if k == "series" { add(r["uid"]?.string) } else if k == "episode" { add(r["seriesUid"]?.string) }
        }
        for (uid, on) in neFollow where on.number == 1 && uid.hasPrefix(pid + ":") { add(uid) }
        return out
    }

    /// the episode after this one (of a show kept track of), as a snapshot to show and play, or nil
    func next(after ep: JSON) -> JSON? {
        guard let show = ep["seriesUid"]?.string, let pid = ep["pid"]?.string,
              let list = newEps[show]?["list"]?.array, let id = ep["id"]?.string,
              let i = list.firstIndex(where: { $0[0]?.string == id }), i + 1 < list.count else { return nil }
        let n = list[i + 1]
        guard let nid = n[0]?.string else { return nil }
        var o: [String: JSON] = ["uid": .string("\(pid):e\(nid)"), "pid": .string(pid), "id": .string(nid), "kind": .string("episode"),
                                 "name": .string(n[3]?.string ?? ""), "seriesUid": .string(show),
                                 "season": n[1] ?? .number(1), "num": n[2] ?? .number(0)]
        for k in ["seriesName", "seriesLogo"] { if let v = ep[k] { o[k] = v } }
        return .object(o)
    }

    /// Each series kept track of whose "last modified" changed has its episodes asked for again, one at a time;
    /// episodes not seen before are new (for a series followed). The first time a series is seen its episodes are only
    /// noted. Xtream only.
    func scanNewEpisodes() async {
        guard !neBusy else { return }
        neBusy = true
        defer { neBusy = false }
        var found: [(String, [JSON])] = []
        let series = model.list(.series)
        for p in model.playlists where p.type == .xtream {
            let byUid = Dictionary(series.filter { $0.pid == p.id }.map { ($0.uid, $0) }, uniquingKeysWith: { a, _ in a })
            for uid in followed(p.id) {
                guard let s = byUid[uid] else { continue }
                let rec = newEps[uid]
                // (and once more for a record from before the episode list was kept)
                let due = rec == nil || rec?["list"] == nil || (s.added != 0 ? rec?["mod"]?.number != s.added
                                                      : AppModel.now - (rec?["at"]?.number ?? 0) > Self.recheck)
                guard due, let d = try? await model.library.detail(s, p, fresh: true) else { continue }
                let fresh = store(s, d, notify: true)
                if !fresh.isEmpty { found.append((s.name, fresh)) }
            }
        }
        if let first = found.first {
            let (name, fresh) = first
            notice = fresh.count == 1 ? "New episode of \(name): \(Self.epCode(fresh[0]))" : "\(fresh.count) new episodes of \(name)"
            if found.count > 1 { notice! += " (and \(found.count - 1) more series)" }
        }
    }

    /// Keep a series' episodes. Those not there last time are new, for a series followed and when `notify` (a scan;
    /// a series opened has them in view). Returns the new ones.
    @discardableResult private func store(_ s: Item, _ d: Library.Detail, notify: Bool) -> [JSON] {
        let eps = d.seasons.keys.sorted().flatMap { (d.seasons[$0] ?? []).sorted { $0.num < $1.num } }
        guard !eps.isEmpty else { return [] }
        let rec = newEps[s.uid]
        let follow = following(s.uid)
        let had = Set((rec?["eps"]?.array ?? []).compactMap(\.string))
        let fresh: [JSON] = rec == nil || !follow || !notify ? [] : eps.filter { !had.contains($0.id) }.map {
            ["uid": .string($0.uid), "season": .number(Double($0.season)), "num": .number(Double($0.num)), "title": .string($0.title)]
        }
        let all = follow ? (rec?["fresh"]?.array ?? []) + fresh : []
        let at = fresh.isEmpty && rec != nil ? rec?["at"]?.number ?? AppModel.now : AppModel.now
        newEps[s.uid] = ["mod": .number(s.added), "at": .number(at), "eps": .array(eps.map { .string($0.id) }),
                         "list": .array(eps.map { .array([.string($0.id), .number(Double($0.season)), .number(Double($0.num)), .string($0.title)]) }),
                         "fresh": .array(Array(all.suffix(20))), "s": .object(AppModel.snap(s))]
        saveNewEps()
        return fresh
    }

    /// a series' page loaded its episodes: kept, when it is one kept track of (so the next episode is known at once)
    func detailLoaded(_ s: Item, _ d: Library.Detail) {
        guard s.kind == .series, s.xtream, newEps[s.uid] != nil || followed(s.pid).contains(s.uid) else { return }
        if let r = newEps[s.uid], r["list"] != nil, s.added != 0, r["mod"]?.number == s.added { return }
        store(s, d, notify: false)
    }

    static func epCode(_ e: JSON) -> String {
        String(format: "S%02dE%02d", Int(e["season"]?.number ?? 1), Int(e["num"]?.number ?? 0))
    }

    /// seen: the series was opened
    func seen(_ uid: String) {
        guard newCount(uid) > 0 else { return }
        if case .object(var o)? = newEps[uid] {
            o["fresh"] = .array([])
            newEps[uid] = .object(o)
        }
        saveNewEps()
    }
}

struct Genre: Hashable {
    var id: Int
    var name: String
}

/// The pages a list can open besides a title's own
enum Page: Hashable { case topRated }

/// Top rated (toprated.js): TMDB's best rated movies or series, of the genres picked, that are in your playlists – best
/// first, with TMDB's rating. TMDB's list is read 20 at a time until there are enough to show; Show more reads on.
struct TopRatedView: View {
    /// the More tab's page: the web app's top bar, the title in the page
    var root = false
    @EnvironmentObject private var model: AppModel
    @EnvironmentObject private var discover: Discover

    @State private var tv = false
    @State private var picked: [String: [Int]] = [:]
    @State private var genres: [Bool: [Genre]] = [:]
    @State private var hits: [(it: Item, t: TMDBTitle)] = []
    @State private var page = 0
    @State private var pages = 1
    @State private var busy = false
    @State private var err = ""
    @State private var job = 0

    private static let want = 40          // titles found before it stops reading; Show more asks for this many more
    private static let pagesAtOnce = 15   // pages read for one ask at most (300 titles)
    private let columns = Array(repeating: GridItem(.flexible(), spacing: 10, alignment: .top), count: 3)

    private var type: String { tv ? "tv" : "movie" }
    private var chosen: [Int] { picked[type] ?? [] }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 14) {
                Picker("", selection: $tv) {
                    Text("Movies").tag(false)
                    Text("Series").tag(true)
                }
                .pickerStyle(.segmented)
                if !discover.tmdb.available {
                    EmptyNote(title: "Not available", text: "Top rated comes from TMDB, which this build of the app has no key for.", icon: "star")
                } else if model.playlists.isEmpty {
                    EmptyNote(title: "No playlists", text: "Add a playlist first: Top rated shows the best rated titles that are in it.", icon: "star")
                } else {
                    genreChips
                    LazyVGrid(columns: columns, spacing: 16) {
                        ForEach(Array(hits.enumerated()), id: \.element.it.uid) { i, h in
                            NavigationLink(value: h.it) { card(h, rank: i + 1) }.buttonStyle(.plain).cardMenu(h.it.uid)
                        }
                    }
                    footer
                }
            }
            .padding()
        }
        .agPage()
        .agTitle("Top rated", root: root)
        .onAppear {
            tv = model.store.get("tuner.trType")?.string == "tv"
            let g = model.store.get("tuner.trGenres")?.object ?? [:]
            picked = g.mapValues { ($0.array ?? []).compactMap { $0.number.map { Int($0) } } }
        }
        .task(id: "\(tv)|\(chosen)|\(model.list(tv ? .series : .movie).count)") { await start() }
    }

    @ViewBuilder private var genreChips: some View {
        if let list = genres[tv] {
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 8) {
                    chip("All", on: chosen.isEmpty) { setGenres([]) }
                    ForEach(list, id: \.id) { g in
                        chip(g.name, on: chosen.contains(g.id)) {
                            setGenres(chosen.contains(g.id) ? chosen.filter { $0 != g.id } : chosen + [g.id])
                        }
                    }
                }
            }
        }
    }

    private func chip(_ name: String, on: Bool, _ action: @escaping () -> Void) -> some View {
        Chip(name, on: on, action: action)
    }

    private func setGenres(_ g: [Int]) {
        picked[type] = g
        model.store.set("tuner.trGenres", .object(picked.mapValues { .array($0.map { .number(Double($0)) }) }))
    }

    private func card(_ h: (it: Item, t: TMDBTitle), rank: Int) -> some View {
        let sub = [h.t.rating > 0 ? "★ " + String(format: "%.1f", h.t.rating) : "", h.t.year.isEmpty ? h.it.year : h.t.year]
            .filter { !$0.isEmpty }
        return VStack(spacing: 0) {
            CardImage(url: h.it.logo.isEmpty ? h.t.poster : h.it.logo, name: h.it.name)
                .overlay(alignment: .topLeading) {
                    Text("#\(rank)").font(.ag(11, .heavy)).foregroundStyle(.white)
                        .padding(.horizontal, 6).padding(.vertical, 3)
                        .background(Color.black.opacity(0.65), in: RoundedRectangle(cornerRadius: 6)).padding(6)
                }
            CardTitle(title: h.it.name, sub: sub.joined(separator: " · "))
        }
    }

    @ViewBuilder private var footer: some View {
        let what = tv ? "series" : "movies"
        let more = page < pages
        VStack(spacing: 10) {
            if !err.isEmpty {
                Text(err).foregroundStyle(Theme.red)
            } else if busy {
                HStack { ProgressView(); Text("Looking through TMDB’s top rated \(what)… \(hits.isEmpty ? "" : "\(hits.count) found")") }
            } else if hits.isEmpty {
                Text("None of TMDB’s top rated \(what)\(chosen.isEmpty ? "" : " of these genres") are in your playlists\(more ? " so far" : "").")
            } else if !more {
                Text("That’s all of them: \(hits.count) in your playlists.")
            }
            if !busy && more && err.isEmpty {
                Button("Show more") { Task { await read(job, want: hits.count + Self.want) } }.buttonStyle(.agGhost)
            }
        }
        .font(.ag(13))
        .foregroundStyle(Theme.muted)
        .frame(maxWidth: .infinity)
    }

    private func start() async {
        model.store.set("tuner.trType", .string(type))
        guard discover.tmdb.available else { return }
        let t = tv
        if genres[t] == nil, let g = try? await discover.tmdb.genres(tv: t) { genres[t] = g.map { Genre(id: $0.id, name: $0.name) } }
        if model.list(t ? .series : .movie).isEmpty { await model.load(t ? .series : .movie) }
        job += 1
        hits = []
        page = 0
        pages = 1
        err = ""
        await read(job, want: Self.want)
    }

    /// reads TMDB's list on until `want` titles are found, the list ends, or pagesAtOnce pages were read
    private func read(_ j: Int, want: Int) async {
        busy = true
        err = ""
        defer { if j == job { busy = false } }
        let t = tv, g = chosen
        let ix = model.catalogues(t ? .series : .movie).map(Trending.Index.init)
        var seen = Set(hits.map(\.it.uid))
        var n = 0
        while hits.count < want && page < pages && n < Self.pagesAtOnce && j == job {
            do {
                let r = try await discover.tmdb.topRated(tv: t, genres: g, page: page + 1)
                guard j == job else { return }
                page = r.page
                pages = r.pages
                n += 1
                for h in Trending.match(r.results, ix) where seen.insert(h.it.uid).inserted { hits.append(h) }
            } catch {
                if j == job { err = (error as? LocalizedError)?.errorDescription ?? "TMDB could not be reached." }
                return
            }
        }
    }
}

/// the cast with their photos, from TMDB (a title the provider gave a TMDB id)
struct CastRow: View {
    var cast: [TMDBDetail.Person]

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("Cast").font(.ag(16, .semibold))
            ScrollView(.horizontal, showsIndicators: false) {
                LazyHStack(alignment: .top, spacing: 12) {
                    ForEach(Array(cast.enumerated()), id: \.offset) { _, c in
                        VStack(spacing: 4) {
                            Artwork(url: c.photo, name: c.name, ratio: 1).frame(width: 64).clipShape(Circle())
                            Text(c.name).font(.ag(11, .semibold)).lineLimit(2).multilineTextAlignment(.center)
                            Text(c.role).font(.ag(11)).foregroundStyle(Theme.muted).lineLimit(2).multilineTextAlignment(.center)
                        }
                        .frame(width: 76)
                    }
                }
            }
        }
    }
}
