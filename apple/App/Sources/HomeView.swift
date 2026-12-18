import AGHorizonKit
import SwiftUI

/// The dashboard (ui.js renderDashboard): a picture at the top that changes every 8 seconds, then rows of cards –
/// your favorites, live football, what you are watching, new episodes, what you watched, and Trending this week
struct HomeView: View {
    @EnvironmentObject private var model: AppModel
    @EnvironmentObject private var discover: Discover
    @EnvironmentObject private var router: Router
    @ObservedObject private var look = Look.shared
    /// the height the dashboard has on screen: what a Large or Full screen picture is sized by
    @State private var viewH: CGFloat = 0

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 0) {
                if model.playlists.isEmpty {
                    welcome
                } else {
                    let hero = heroItems
                    if hero.isEmpty {
                        Color.clear.frame(height: 26)
                    } else {
                        // the first row overlaps the picture, as on the web (not when it fills the screen)
                        HeroCarousel(slides: hero, avail: viewH).padding(.bottom, look.heroSize == "full" ? 0 : -44)
                    }
                    rows
                }
            }
            .padding(.bottom, 30)
        }
        .background(GeometryReader { g in
            Color.clear.onAppear { viewH = g.size.height }.onChange(of: g.size.height) { viewH = $0 }
        })
        .agPage()
        .agChrome()
        .refreshable { await model.loadAll(force: true) }
    }

    private var welcome: some View {
        VStack(spacing: 18) {
            EmptyNote(title: "Welcome to AG Horizon",
                      text: "Add an Xtream Codes login or an M3U playlist to start watching live TV, movies and series.",
                      icon: "sparkles.tv")
            Button { router.go(.playlists) } label: { Label("Add playlist", systemImage: "plus") }.buttonStyle(.agAccent)
            Text("Using AG Horizon on another device? Set up sync under Settings to bring your history, progress and favorites here. Playlists and logins aren’t synced: add the same playlist here too.")
                .font(.ag(13)).foregroundStyle(Theme.muted).multilineTextAlignment(.center).padding(.horizontal, 30)
        }
        .padding(.top, 40)
    }

    // MARK: the picture at the top

    /// Trending with a wide picture; else the newest movies and series; else what you watched; else your favorites
    private var heroItems: [HeroCarousel.Slide] {
        let hot = discover.trending.filter { !$0.t.backdrop.isEmpty }.prefix(5)
            .map { HeroCarousel.Slide(it: $0.it, tag: "Trending", t: $0.t) }
        if !hot.isEmpty { return hot }
        // (kept between redraws: sorting every film and series each time the page was drawn was most of its work)
        let newest = model.cachedList("hero-newest") {
            Array((model.shown(.movie) + model.shown(.series)).filter { $0.logo.hasPrefix("http") }.sorted { $0.added > $1.added }.prefix(5))
        }.map { HeroCarousel.Slide(it: $0, tag: "Recently added", t: nil) }
        if !newest.isEmpty { return newest }
        let rec = model.recent.compactMap { model.item($0["uid"]?.string ?? "") }.filter { $0.kind != .live && $0.logo.hasPrefix("http") }
            .prefix(5).map { HeroCarousel.Slide(it: $0, tag: "Recently watched", t: nil) }
        if !rec.isEmpty { return rec }
        return model.favs.compactMap { model.item($0) }.filter { $0.kind != .live && $0.logo.hasPrefix("http") }
            .prefix(5).map { HeroCarousel.Slide(it: $0, tag: "Favorite", t: nil) }
    }

    // MARK: rows

    private func mine(_ list: [JSON]) -> [JSON] { list.filter { model.playlist($0["pid"]?.string ?? "") != nil } }

    /// the rows in the order Settings › Dashboard sets (auto sort: favorites, football, what you are watching, new
    /// episodes, then what you watched, the kind you watched last first, Trending last), the ones switched off left out
    @ViewBuilder private var rows: some View {
        let favs = mine(model.favs.reversed().compactMap { model.favdata[$0] })
        ForEach(model.dashOrder.filter(\.on).map(\.id), id: \.self) { id in
            switch id {
            case "favorites": snapRail("Live now on your favorites", favs.filter { $0["kind"]?.string == "live" }, sub: nil, all: .favorites)
            case "fav-vod": snapRail("Your favorite series and movies", favs.filter { ["series", "movie"].contains($0["kind"]?.string ?? "") }, sub: nil, all: .favorites)
            case "football": LiveFootballRow()
            case "continue": continueRail
            case "recent-live": snapRail("Recently watched live TV", recent("live"), sub: nil, history: true, all: .recent)
            case "recent-series": snapRail("Recently watched series", recent("series"), sub: nil, history: true, all: .recent)
            case "recent-movies": snapRail("Recently watched movies", recent("movie"), sub: nil, history: true, all: .recent)
            default:
                if discover.trending.count >= 5 {
                    itemRail("Trending this week", discover.trending.map(\.it))
                } else if discover.trendDone || !discover.tmdb.available {
                    itemRail("Recently added", recentlyAdded)
                }
            }
        }
        if favs.isEmpty && model.recent.isEmpty && discover.trending.count < 5 && recentlyAdded.isEmpty {
            Text("Nothing watched yet – pick something under Live TV, Series or Movies. Your favorite channels and what you watch appear here.")
                .font(.ag(14)).foregroundStyle(Theme.muted)
                .padding(16).frame(maxWidth: .infinity, alignment: .leading)
                .background(Theme.panel, in: RoundedRectangle(cornerRadius: 12))
                .padding(.horizontal, 24).padding(.top, 26)
        }
    }

    /// a card in Continue watching
    private struct Cont { var snap: JSON; var sub: String; var fresh: Bool; var at: Double }

    /// Continue watching, one card per show, the latest first (ui.js renderDashboard): a film or an episode started
    /// and not finished, with how much is left; the next episode of a show whose last watched one is finished; and a
    /// followed series with new episodes, tagged so
    private var continuing: [Cont] {
        var out: [Cont] = []
        var going = Set<String>()
        func done(_ p: AppModel.Progress?) -> Bool { p.map { $0.watched || ($0.d > 0 && $0.t / $0.d > 0.95) } ?? false }
        func code(_ j: JSON) -> String { Discover.epCode(j) }
        for r in mine(model.recent) {
            let k = r["kind"]?.string ?? ""
            guard k == "movie" || k == "episode" || k == "series", let uid = r["uid"]?.string else { continue }
            let key = k == "series" ? uid : r["seriesUid"]?.string.flatMap { $0.isEmpty ? nil : $0 } ?? uid
            guard !going.contains(key) else { continue }
            let p = model.progress(uid)
            let at = r["ts"]?.number ?? 0
            let fresh = k == "movie" ? 0 : discover.newCount(key)
            if k != "series", let p, !p.watched, p.d > 0, p.t >= 30, !done(p) {
                going.insert(key)
                let left = max(1, Int(((p.d - p.t) / 60).rounded()))
                out.append(Cont(snap: r, sub: (k == "episode" ? "\(code(r)) · " : "") + "\(left) min left", fresh: fresh > 0, at: at))
                continue
            }
            if k == "movie" { continue }
            let next = k == "episode" && done(p) ? discover.next(after: r) : nil
            if let next, done(model.progress(next["uid"]?.string ?? "")) { continue }   // watched further another way
            let rec = discover.newEps[key]
            if let next {
                going.insert(key)
                out.append(Cont(snap: next, sub: "Next: \(code(next))", fresh: fresh > 0, at: max(at, fresh > 0 ? rec?["at"]?.number ?? 0 : 0)))
            } else if fresh > 0, let s = rec?["s"] {
                going.insert(key)
                out.append(Cont(snap: s, sub: newSub(key), fresh: true, at: max(at, rec?["at"]?.number ?? 0)))
            }
        }
        // followed series with new episodes that aren't in the history (a favorite not watched here)
        for (uid, rec) in discover.newEps where !going.contains(uid) && discover.newCount(uid) > 0 {
            guard let s = rec["s"], model.playlist(s["pid"]?.string ?? "") != nil else { continue }
            out.append(Cont(snap: s, sub: newSub(uid), fresh: true, at: rec["at"]?.number ?? 0))
        }
        return out.sorted { $0.at > $1.at }
    }

    private func newSub(_ uid: String) -> String {
        let fresh = discover.newEps[uid]?["fresh"]?.array ?? []
        return fresh.count == 1 ? "New: \(Discover.epCode(fresh[0]))" : "\(fresh.count) new episodes"
    }

    @ViewBuilder private var continueRail: some View {
        let list = continuing
        if !list.isEmpty {
            Rail(title: "Continue watching", count: list.count) {
                ForEach(Array(list.prefix(20).enumerated()), id: \.offset) { _, c in
                    SnapCell(snap: c.snap, sub: c.sub, tag: c.fresh ? "New episodes" : "").frame(width: 134)
                }
            }
        }
    }

    /// what you watched of a kind; series: one card per show
    private func recent(_ kind: String) -> [JSON] {
        let list = mine(model.recent)
        switch kind {
        case "live": return list.filter { $0["kind"]?.string == "live" }
        case "movie": return list.filter { $0["kind"]?.string == "movie" }
        default:
            var shows = Set<String>()
            return list.filter { r in
                let k = r["kind"]?.string ?? ""
                guard k == "episode" || k == "series" else { return false }
                let s = r["seriesUid"]?.string.flatMap { $0.isEmpty ? nil : $0 } ?? r["uid"]?.string ?? ""
                return shows.insert(s).inserted
            }
        }
    }

    private var recentlyAdded: [Item] {
        model.cachedList("recently-added") { newestMovies() }
    }

    private func newestMovies() -> [Item] {
        // the newest first; the playlist's order among those added at the same time
        let list: [Item] = model.shown(.movie)
        let order = Dictionary(list.enumerated().map { ($0.element.uid, $0.offset) }, uniquingKeysWith: { a, _ in a })
        let sorted = list.sorted { a, b in
            if a.added != b.added { return a.added > b.added }
            return (order[a.uid] ?? 0) < (order[b.uid] ?? 0)
        }
        return Array(sorted.prefix(20))
    }

    @ViewBuilder private func itemRail(_ title: String, _ items: [Item]) -> some View {
        if !items.isEmpty {
            Rail(title: title, count: items.count) {
                ForEach(items.prefix(20), id: \.uid) { it in
                    NavigationLink(value: it) { PosterCell(item: it) }.buttonStyle(.plain).frame(width: 134)
                        .cardMenu(it.uid)
                }
            }
        }
    }

    /// all: the page with every one of them – a row longer than the dashboard shows ends with a "Show all" card
    /// for it (ui.js dashRail)
    @ViewBuilder private func snapRail(_ title: String, _ snaps: [JSON], sub: ((JSON) -> String)?, history: Bool = false, all: MorePage? = nil) -> some View {
        if !snaps.isEmpty {
            let more = all != nil && snaps.count > Self.railMax
            let live = (snaps[0]["kind"]?.string ?? "live") == "live"
            Rail(title: title, count: snaps.count) {
                ForEach(Array(snaps.prefix(more ? Self.railMax - 1 : Self.railMax).enumerated()), id: \.offset) { _, s in
                    SnapCell(snap: s, sub: sub?(s) ?? "", history: history)
                        .frame(width: (s["kind"]?.string ?? "live") == "live" ? 238 : 134)
                }
                if more, let all {
                    ShowAllCard(live: live) { router.go(all) }
                        .accessibilityLabel("Show all: \(title)")
                }
            }
        }
    }
    static let railMax = 20
}

/// .rail: a heading with a count, and a row of cards that scrolls sideways
struct Rail<Content: View>: View {
    var title: String
    var count: Int?
    @ViewBuilder var content: Content

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            RailHead(title: title, count: count)
            ScrollView(.horizontal, showsIndicators: false) {
                LazyHStack(alignment: .top, spacing: 14) { content }
                    .padding(.horizontal, 24).padding(.top, 10).padding(.bottom, 4)
            }
        }
        .padding(.top, 26)
    }
}

/// The dashboard's picture: a title's wide picture (or its poster, blurred), what it is, and Details
struct HeroCarousel: View {
    struct Slide {
        var it: Item
        var tag: String
        var t: TMDBTitle?
    }

    @EnvironmentObject private var model: AppModel
    var slides: [Slide]
    /// the page shown: with more than one slide, page 0 is the last slide again and page n + 1 the first again, so a
    /// swipe goes round (on reaching one of those, the carousel moves to the real one without a jump you can see)
    @State private var index = 1
    @State private var changed = Date()   // when the slide last changed, by hand or by itself
    @State private var info: [String: JSON] = [:]   // uid -> the title's details (its wide picture, plot, genre)

    /// the dashboard's height on screen (Settings › Appearance › Dashboard picture: Large and Full screen)
    var avail: CGFloat = 0

    /// Standard is the web app on a phone: clamp(280px, 44vh, 400px). Large leaves the first row's cards peeking up;
    /// Full screen fills what is in view.
    private var height: CGFloat {
        let standard = min(400, max(280, UIScreen.main.bounds.height * 0.44))
        guard avail > 300 else { return standard }
        switch Look.shared.heroSize {
        case "large": return max(standard, avail - 80)
        case "full": return max(standard, avail)
        default: return standard
        }
    }
    private let timer = Timer.publish(every: 1, on: .main, in: .common).autoconnect()

    private var n: Int { slides.count }
    /// the slide a page shows
    private func slideAt(_ page: Int) -> Int { n > 1 ? ((page - 1) % n + n) % n : 0 }

    var body: some View {
        let i = slideAt(index)
        TabView(selection: $index) {
            if n > 1 {
                ForEach(0..<(n + 2), id: \.self) { k in slide(slides[slideAt(k)]).tag(k) }
            } else if let s = slides.first {
                slide(s).tag(1)
            }
        }
        .tabViewStyle(.page(indexDisplayMode: .never))
        .frame(height: height)
        .overlay(alignment: .bottomTrailing) { dots(i).padding(.trailing, 30).padding(.bottom, 60) }
        .onChange(of: index) { k in
            changed = Date()
            guard n > 1, k == 0 || k == n + 1 else { return }
            // past either end: once the swipe has settled, the same slide's real page, without an animation
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.35) {
                var t = Transaction()
                t.disablesAnimations = true
                withTransaction(t) { index = k == 0 ? n : 1 }
            }
        }
        // the next slide 8 s after the last change: a swipe or a tap on a dot starts the 8 s again
        .onReceive(timer) { now in
            guard n > 1, now.timeIntervalSince(changed) >= 8 else { return }
            withAnimation(.easeInOut(duration: 0.5)) { index += 1 }
        }
        .onChange(of: n) { _ in index = 1 }
        .task(id: slides.map(\.it.uid).joined()) { await loadInfo() }
    }

    /// the details of xtream titles: their wide picture and plot
    private func loadInfo() async {
        for s in slides where s.it.xtream && info[s.it.uid] == nil {
            guard let p = model.playlist(s.it.pid), let d = try? await model.library.detail(s.it, p) else { continue }
            info[s.it.uid] = d.info
        }
    }

    private func backdrop(_ s: Slide) -> String {
        if let t = s.t, !t.backdrop.isEmpty { return t.backdrop }
        let i = info[s.it.uid] ?? .null
        if let a = i["backdrop_path"]?.array, let f = a.first?.string, f.hasPrefix("http") { return f }
        if let f = i["backdrop_path"]?.string, f.hasPrefix("http") { return f }
        return ""
    }

    private func slide(_ s: Slide) -> some View {
        let wide = backdrop(s)
        let i = info[s.it.uid] ?? .null
        let poster = i["movie_image"]?.string ?? i["cover_big"]?.string ?? s.it.logo
        let pl = model.playlist(s.it.pid)
        let kind = s.it.kind == .series ? "Series" : "Movie"
        let year = String((i["releasedate"]?.string ?? i["release_date"]?.string ?? s.it.year).prefix(4))
        let genre = (i["genre"]?.string ?? s.it.genre).split(separator: ",").prefix(3).map { $0.trimmingCharacters(in: .whitespaces) }.joined(separator: ", ")
        let rating = TextTools.rating(i["rating"]).isEmpty ? s.it.rating : TextTools.rating(i["rating"])
        let meta = [year, genre, rating.isEmpty || rating == "0" ? "" : "★ " + rating].filter { !$0.isEmpty }
        let plot = s.t?.overview.isEmpty == false ? s.t!.overview : (i["plot"]?.string ?? s.it.plot)
        return ZStack(alignment: .bottomLeading) {
            GeometryReader { g in
                Group {
                    if !wide.isEmpty {
                        RemoteImage(url: wide).frame(width: g.size.width, height: g.size.height).clipped()
                    } else {
                        RemoteImage(url: poster)
                            .frame(width: g.size.width + 80, height: g.size.height + 80)
                            .blur(radius: 30).saturation(1.15).opacity(0.6)
                            .frame(width: g.size.width, height: g.size.height).clipped()
                    }
                }
            }
            // the web app's veil: the corner the text sits in, and a short fade at the bottom into the page's colour
            // (the picture shows to the left edge). On a light palette the corner is darkened all the same and the
            // text stays white (only white reads well on most pictures); the fade to the light page is shorter.
            // (light: the dark corner sits a little higher, and a longer, gentle fade into the page, so no hard edge)
            EllipticalGradient(stops: [.init(color: veil.opacity(dark ? 0.82 : 0.62), location: 0), .init(color: veil.opacity(dark ? 0.5 : 0.36), location: 0.45),
                                       .init(color: veil.opacity(0), location: 1)],
                               center: dark ? .bottomLeading : UnitPoint(x: 0, y: 0.78), startRadiusFraction: 0, endRadiusFraction: dark ? 0.78 : 0.7)
            if dark {
                LinearGradient(stops: [.init(color: Theme.bg, location: 0.02), .init(color: Theme.bg.opacity(0.4), location: 0.2),
                                       .init(color: Theme.bg.opacity(0), location: 0.4)], startPoint: .bottom, endPoint: .top)
            } else {
                LinearGradient(stops: [.init(color: Theme.bg, location: 0), .init(color: Theme.bg, location: 0.05),
                                       .init(color: Theme.bg.opacity(0.72), location: 0.11), .init(color: Theme.bg.opacity(0.38), location: 0.19),
                                       .init(color: Theme.bg.opacity(0.12), location: 0.26), .init(color: Theme.bg.opacity(0), location: 0.32)],
                               startPoint: .bottom, endPoint: .top)
            }
            VStack(alignment: .leading, spacing: 0) {
                Eyebrow(text: [kind, s.tag, pl?.name ?? ""].filter { !$0.isEmpty }.joined(separator: " · "), color: ink).padding(.bottom, 10)
                Text(s.t?.title.isEmpty == false ? s.t!.title : s.it.name)
                    .font(.ag(28, .bold)).kerning(-0.5).foregroundStyle(ink).lineLimit(2)
                if !meta.isEmpty {
                    Text(meta.joined(separator: "  ·  ")).font(.ag(13, .semibold)).foregroundStyle(ink.opacity(0.86))
                        .lineLimit(1).padding(.top, 12)
                }
                if !plot.isEmpty {
                    Text(plot).font(.ag(14)).lineSpacing(3).foregroundStyle(ink.opacity(0.82)).lineLimit(2).padding(.top, 12)
                }
                NavigationLink(value: s.it) { Label("Details", systemImage: "info.circle") }
                    .buttonStyle(.agWhite).padding(.top, 18)
            }
            .shadow(color: .black.opacity(dark ? 0 : 0.4), radius: 7, y: 1)
            .padding(.horizontal, 24).padding(.bottom, 60)
        }
        .frame(height: height)
        .clipped()
    }

    /// the text over the picture: white on a light palette too, over a dark corner (see slide)
    private var dark: Bool { Look.shared.isDark }
    private var ink: Color { dark ? Theme.text : .white }
    private var veil: Color { dark ? Theme.bg : Color(hex: "#080a10") }

    private func dots(_ i: Int) -> some View {
        HStack(spacing: 9) {
            if n > 1 {
                ForEach(0..<n, id: \.self) { k in
                    SwiftUI.Capsule().fill(k == i ? ink : ink.opacity(dark ? 0.35 : 0.5))
                        .frame(width: k == i ? 22 : 5, height: 5)
                        .padding(.vertical, 12).contentShape(Rectangle())   // easier to tap than it looks
                        .onTapGesture { withAnimation { index = k + 1 } }
                        .accessibilityLabel("Show \(k + 1)")
                }
            }
        }
        .frame(height: 39)
        .animation(.easeInOut(duration: 0.2), value: i)
    }
}

/// a picture from a link that fills its frame (nothing while it loads)
struct RemoteImage: View {
    var url: String

    var body: some View {
        if let u = URL(string: url), !url.isEmpty {
            AsyncImage(url: u) { phase in
                if let image = phase.image { image.resizable().aspectRatio(contentMode: .fill) } else { Theme.panel }
            }
        } else {
            Theme.panel
        }
    }
}

/// a favorite or something watched, from its snapshot: a poster card, or a channel's card. Opens its page, or plays
/// a channel
struct SnapCell: View {
    @EnvironmentObject private var model: AppModel
    @EnvironmentObject private var player: PlayerController
    @EnvironmentObject private var router: Router
    var snap: JSON
    var sub = ""
    /// a Recently watched row or Recently viewed: its menu can take it out
    var history = false
    /// a tag on the picture (Continue watching: "New episodes")
    var tag = ""

    private var uid: String { snap["uid"]?.string ?? "" }
    private var kind: String { snap["kind"]?.string ?? "live" }
    private var name: String {
        kind == "episode" ? (snap["seriesName"]?.string ?? snap["name"]?.string ?? "") : snap["name"]?.string ?? ""
    }
    private var logo: String {
        let s = snap["seriesLogo"]?.string ?? ""
        return kind == "episode" && !s.isEmpty ? s : snap["logo"]?.string ?? ""
    }

    var body: some View {
        Button(action: open) {
            if kind == "live" {
                ChanCard(channel: model.item(uid), name: name, logo: logo, group: snap["group"]?.string ?? "")
            } else {
                VStack(spacing: 0) {
                    CardImage(url: logo, name: name, progress: model.progress(uid).map { $0.watched ? 0 : $0.fraction } ?? 0)
                        .overlay(alignment: .topLeading) { if !tag.isEmpty { NewTag(text: tag) } }
                    CardTitle(title: name, sub: sub)
                }
            }
        }
        .buttonStyle(.plain)
        .cardMenu(uid, history: history, snap: snap)
    }

    private func open() {
        if kind == "episode" {
            // an episode: play it from its series' episodes when they are known, else open the series
            if let ep = AppModel.item(fromSnap: snap), let s = model.seriesOf(ep) {
                Task {
                    if let p = model.playlist(s.pid), let d = try? await model.library.detail(s, p) {
                        let all = d.seasons.keys.sorted().flatMap { d.seasons[$0] ?? [] }
                        if let i = all.firstIndex(where: { $0.uid == uid }) {
                            player.play(all[i], queue: Array(all.dropFirst(i + 1)))
                        }
                    }
                    router.open(s, model: model)
                }
            }
        } else if let it = model.item(uid) {
            if it.kind == .live {
                player.play(it, channels: model.list(.live))
                router.open(it, model: model)
            } else {
                router.open(it, model: model)
            }
        }
    }
}

/// .more-card: the last card of a dashboard row with more in it than it shows – an arrow and "Show all", in plain
/// colours, the accent colour while pressed; as tall as the row's cards (a poster's picture, or a channel card)
struct ShowAllCard: View {
    var live: Bool
    var action: () -> Void

    var body: some View {
        Button(action: action) { EmptyView() }
            .buttonStyle(Style(live: live))
    }

    private struct Style: ButtonStyle {
        var live: Bool
        func makeBody(configuration: Configuration) -> some View {
            let on = configuration.isPressed
            let shape = RoundedRectangle(cornerRadius: 10, style: .continuous)
            let label = Group {
                Image(systemName: "chevron.right").font(.system(size: live ? 18 : 22, weight: .semibold))
                    .foregroundStyle(on ? Theme.accent : Theme.muted)
                Text("Show all").font(.ag(13, .strong)).foregroundStyle(on ? Theme.accent : Theme.text)
            }
            return Group {
                if live { HStack(spacing: 8) { label } } else { VStack(spacing: 6) { label } }
            }
            .frame(width: live ? 150 : 134)
            .frame(height: live ? 78 : 201)
            .background(on ? Theme.panel2 : Theme.panel, in: shape)
            .overlay(shape.strokeBorder(on ? Theme.accent : Theme.line, style: StrokeStyle(lineWidth: 1, dash: [4, 3])))
            .contentShape(shape)
        }
    }
}

/// .chan-card: a channel on the dashboard – its logo, what is on, and how far it has come
struct ChanCard: View {
    @EnvironmentObject private var model: AppModel
    var channel: Item?
    var name: String
    var logo: String
    var group: String

    var body: some View {
        TimelineView(.everyMinute) { ctx in
            let t = ctx.date.timeIntervalSince1970 * 1000
            let now = channel.flatMap { Guide.nowNext(model.programmes($0), at: t).now }
            VStack(alignment: .leading, spacing: 3) {
                HStack(spacing: 10) {
                    LogoBox(url: logo, name: name, size: 36)
                    VStack(alignment: .leading, spacing: 3) {
                        Text(name).font(.ag(12.5, .strong)).foregroundStyle(Theme.text).lineLimit(1)
                        Text(now.map { $0.title.isEmpty ? "On air" : $0.title } ?? group).font(.ag(11)).foregroundStyle(Theme.muted).lineLimit(1)
                    }
                    Spacer(minLength: 0)
                }
                HStack(spacing: 8) {
                    LiveBadge()
                    GeometryReader { g in
                        ZStack(alignment: .leading) {
                            Rectangle().fill(Color.white.opacity(0.25))
                            Rectangle().fill(Theme.red)
                                .frame(width: g.size.width * (now.map { max(0, min(1, (t - $0.start) / max(1, $0.end - $0.start))) } ?? 0))
                        }
                    }
                    .frame(height: 3).clipShape(SwiftUI.Capsule())
                    if let now { Text("\(clock(now.start)) – \(clock(now.end))").font(.ag(10.5).monospacedDigit()).foregroundStyle(Theme.muted) }
                }
                .padding(.top, 2)
            }
            .padding(.horizontal, 12).padding(.vertical, 10)
            .background(Theme.panel, in: RoundedRectangle(cornerRadius: 10, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: 10, style: .continuous).stroke(Theme.line, lineWidth: 1))
        }
    }
}

/// .live-badge: a red dot and LIVE
struct LiveBadge: View {
    var body: some View {
        HStack(spacing: 5) {
            Circle().fill(Theme.red).frame(width: 6, height: 6)
            Text("LIVE").font(.ag(10, .heavy)).kerning(0.5).foregroundStyle(Theme.red)
        }
    }
}

/// a channel's logo on a small dark square
struct LogoBox: View {
    var url: String
    var name: String
    var size: CGFloat

    var body: some View {
        ZStack {
            RoundedRectangle(cornerRadius: 8, style: .continuous).fill(Theme.panel3.opacity(0.6))
            if let u = URL(string: url), !url.isEmpty {
                AsyncImage(url: u) { phase in
                    if let image = phase.image {
                        image.resizable().aspectRatio(contentMode: .fit).padding(3)
                    } else {
                        Text(TextTools.initials(name)).font(.ag(size * 0.33, .heavy)).foregroundStyle(Theme.muted)
                    }
                }
            } else {
                Text(TextTools.initials(name)).font(.ag(size * 0.33, .heavy)).foregroundStyle(Theme.muted)
            }
        }
        .frame(width: size, height: size)
        .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
    }
}

/// .c-img .bar: how far into a film or episode, along a card's bottom edge
struct CardBar: View {
    var fraction: Double

    var body: some View {
        GeometryReader { g in
            ZStack(alignment: .leading) {
                Rectangle().fill(Color.white.opacity(0.25))
                Rectangle().fill(Theme.accent).frame(width: g.size.width * max(0, min(1, fraction)))
            }
        }
        .frame(height: 4)
    }
}
