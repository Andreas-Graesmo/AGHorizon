import AGHorizonKit
import SwiftUI
import UniformTypeIdentifiers

/// More › Playlists (ui.js renderPlaylists): every playlist with its state, to reload, change or remove, and Add playlist
struct PlaylistsPage: View {
    @EnvironmentObject private var model: AppModel
    @AppStorage(ActivePlaylist.key) private var active = ""
    @State private var adding = false
    @State private var removing: Playlist?
    @State private var reloading = false

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 0) {
                HStack(alignment: .center, spacing: 10) {
                    HStack(alignment: .firstTextBaseline, spacing: 8) {
                        Text("Playlists").font(.ag(27, .strong)).kerning(-0.3).foregroundStyle(Theme.text)
                        if !model.playlists.isEmpty {
                            Text("\(model.playlists.count)").font(.ag(13, .semibold)).foregroundStyle(Theme.accent)
                        }
                    }
                    Spacer()
                    Button { adding = true } label: { Label("Add playlist", systemImage: "plus") }.buttonStyle(.agAccent)
                }
                .padding(.bottom, 14)
                if model.playlists.isEmpty {
                    EmptyNote(title: "No playlists yet",
                              text: "Add an Xtream Codes login or an M3U playlist to start watching live TV, movies and series. Playlists and logins stay on this device: they are never synced.",
                              icon: "list.bullet")
                }
                VStack(spacing: 6) {
                    ForEach(model.playlists) { p in row(p) }
                }
                if !model.playlists.isEmpty {
                    Button {
                        reloading = true
                        Task {
                            await model.loadAll(force: true)
                            await model.loadGuides(force: true)
                            reloading = false
                        }
                    } label: {
                        Label(reloading ? "Reloading…" : "Reload all playlists", systemImage: "arrow.clockwise")
                    }
                    .buttonStyle(.agGhost)
                    .disabled(reloading)
                    .padding(.top, 18)
                }
            }
            .padding(.horizontal, 24).padding(.top, 34).padding(.bottom, 60)
        }
        .agPage()
        .agChrome()
        .sheet(isPresented: $adding) {
            NavigationStack { PlaylistEditor(playlist: nil) }
        }
        .confirmationDialog("Remove \(removing?.name ?? "")?", isPresented: Binding(get: { removing != nil }, set: { if !$0 { removing = nil } }),
                            titleVisibility: .visible) {
            Button("Remove", role: .destructive) {
                if let p = removing { model.remove(p) }
                removing = nil
            }
        }
    }

    private func meta(_ p: Playlist) -> String {
        var parts = [p.type.label]
        if p.added > 0 { parts.append("added " + Date(timeIntervalSince1970: p.added / 1000).formatted(.dateTime.month(.abbreviated).day())) }
        parts.append(p.updated > 0 ? "updated " + Look.shared.dateTime(Date(timeIntervalSince1970: p.updated / 1000))
                                   : "not updated yet")
        return parts.joined(separator: " · ")
    }

    private func row(_ p: Playlist) -> some View {
        let on = active == p.id || model.playlists.count == 1
        return HStack(spacing: 12) {
            ZStack(alignment: .bottomTrailing) {
                Image(systemName: p.type == .xtream ? "server.rack" : "list.bullet")
                    .font(.system(size: 14, weight: .medium)).foregroundStyle(Theme.muted)
                    .frame(width: 34, height: 34)
                    .background(Theme.panel, in: RoundedRectangle(cornerRadius: 8, style: .continuous))
                Circle().fill(dot(model.status[p.id])).frame(width: 9, height: 9)
                    .overlay(Circle().stroke(Theme.panel, lineWidth: 2)).offset(x: 2, y: 2)
            }
            VStack(alignment: .leading, spacing: 1) {
                Text(p.name).font(.ag(14, .strong)).foregroundStyle(Theme.text).lineLimit(1)
                Text(meta(p)).font(.ag(12)).foregroundStyle(Theme.muted).lineLimit(1)
                if let m = failure(model.status[p.id]) {
                    Text(m).font(.ag(12)).foregroundStyle(Theme.red).lineLimit(2)
                }
                switch model.guideState[p.id] {
                case .ok?: Text("TV guide: \(model.guides[p.id]?.channelCount ?? 0) channels").font(.ag(12)).foregroundStyle(Theme.muted)
                case .loading?: Text("TV guide: loading…").font(.ag(12)).foregroundStyle(Theme.muted)
                case .failed(let m)?: Text("TV guide: \(m)").font(.ag(12)).foregroundStyle(Color(hex: "#f2b84b")).lineLimit(2)
                case nil: EmptyView()
                }
            }
            Spacer(minLength: 4)
            HStack(spacing: 2) {
                Button {
                    Task {
                        await model.loadAll(force: true)
                        await model.loadGuides(force: true)
                    }
                } label: { iconLabel("arrow.clockwise") }
                    .accessibilityLabel("Update")
                NavigationLink { PlaylistEditor(playlist: p) } label: { iconLabel("pencil") }
                    .accessibilityLabel("Edit")
                Menu {
                    if model.playlists.count > 1 {
                        Button { active = active == p.id ? "" : p.id } label: {
                            Label(active == p.id ? "Show all playlists" : "Show only this one", systemImage: "eye")
                        }
                    }
                    Button(role: .destructive) { removing = p } label: { Label("Remove", systemImage: "trash") }
                } label: { iconLabel("ellipsis") }
            }
        }
        .padding(.leading, 12).padding(.trailing, 14).padding(.vertical, 10)
        .background(on ? Theme.panel3 : Theme.panel, in: RoundedRectangle(cornerRadius: 10, style: .continuous))
    }

    private func failure(_ s: LoadState?) -> String? {
        if case .failed(let m)? = s { return m }
        return nil
    }

    private func iconLabel(_ name: String) -> some View {
        Image(systemName: name).font(.system(size: 15, weight: .medium)).foregroundStyle(Theme.muted).frame(width: 34, height: 34)
    }

    private func dot(_ s: LoadState?) -> Color {
        switch s {
        case .ok?: return Theme.green
        case .failed?: return Theme.red
        case .loading?: return Color(hex: "#f2b84b")
        case nil: return Theme.muted
        }
    }
}

/// Search (ui.js renderSearch): channels, movies and series in all the playlists, and programmes in their TV guides
struct SearchView: View {
    @EnvironmentObject private var model: AppModel
    @EnvironmentObject private var player: PlayerController
    @State private var query = ""
    @State private var found: (live: [Item], movies: [Item], series: [Item], progs: [(ch: Item, p: Programme)]) = ([], [], [], [])
    @FocusState private var focused: Bool

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 8) {
                Image(systemName: "magnifyingglass").foregroundStyle(Theme.muted)
                Text("All playlists").font(.ag(11, .semibold)).foregroundStyle(Theme.text)
                    .padding(.horizontal, 8).padding(.vertical, 3).background(Theme.panel3, in: SwiftUI.Capsule())
                TextField("Search channels, movies, series", text: $query)
                    .font(.ag(15)).focused($focused)
                    .textInputAutocapitalization(.never).autocorrectionDisabled().submitLabel(.search)
                if !query.isEmpty {
                    Button { query = "" } label: { Image(systemName: "xmark.circle.fill").foregroundStyle(Theme.muted) }
                        .accessibilityLabel("Clear search")
                }
            }
            .padding(.horizontal, 12).frame(height: 40)
            .background(Theme.panel, in: RoundedRectangle(cornerRadius: 10, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: 10, style: .continuous).stroke(Theme.line, lineWidth: 1))
            .padding(.horizontal, 14).padding(.vertical, 12)
            ScrollView {
                VStack(alignment: .leading, spacing: 0) {
                    if query.trimmingCharacters(in: .whitespaces).count < 2 {
                        Text("Type at least two letters. Results come from all your playlists and their TV guides.")
                            .font(.ag(15)).foregroundStyle(Theme.muted).multilineTextAlignment(.center)
                            .padding(24).frame(maxWidth: .infinity)
                            .overlay(RoundedRectangle(cornerRadius: 12).stroke(Theme.line, style: StrokeStyle(lineWidth: 1, dash: [5, 4])))
                            .padding(.horizontal, 14).padding(.top, 8)
                    } else if found.live.isEmpty && found.movies.isEmpty && found.series.isEmpty && found.progs.isEmpty {
                        EmptyNote(title: "Nothing found", text: "Nothing in your playlists or their TV guides matches “\(query)”.", icon: "magnifyingglass")
                    } else {
                        results
                    }
                }
                .padding(.bottom, 40)
            }
            .scrollDismissesKeyboard(.immediately)
        }
        .agPage()
        .agChrome()
        .onAppear { focused = true }
        .task(id: query) {
            try? await Task.sleep(nanoseconds: 220_000_000)
            guard !Task.isCancelled else { return }
            let q = query.trimmingCharacters(in: .whitespaces)
            guard q.count >= 2 else { found = ([], [], [], []); return }
            // Searched off the main thread: tens of thousands of channels and their guides took long enough there to
            // hold up the typing. What it needs is handed over as it is (copied only if it changes meanwhile); a newer
            // query cancels this one.
            let src = Source(live: model.list(.live), movies: model.list(.movie), series: model.list(.series),
                             hidden: model.hiddenCats, guides: model.guides, short: model.short, now: AppModel.now)
            let job = Task.detached(priority: .userInitiated) { Self.search(q, src) }
            let r = await withTaskCancellationHandler { await job.value } onCancel: { job.cancel() }
            guard !Task.isCancelled, let r else { return }
            found = r
        }
    }

    private struct Source: Sendable {
        var live: [Item], movies: [Item], series: [Item]
        var hidden: [String: Set<String>]
        var guides: [String: Guide], short: [String: [Programme]]
        var now: Double
    }

    /// what matches (as AppModel.shown: the hidden categories left out); programmes from now on, soonest first.
    /// nil: cancelled by a newer query.
    nonisolated private static func search(_ q: String, _ src: Source) -> (live: [Item], movies: [Item], series: [Item], progs: [(ch: Item, p: Programme)])? {
        func shown(_ list: [Item], _ mode: Mode) -> [Item] {
            src.hidden.isEmpty ? list : list.filter { !(src.hidden["\($0.pid):\(mode.rawValue)"]?.contains($0.group) ?? false) }
        }
        let live = shown(src.live, .live)
        var hits: [[Item]] = []
        for list in [live, shown(src.movies, .movie), shown(src.series, .series)] {
            var out: [Item] = []
            for (i, it) in list.enumerated() {
                if i % 2000 == 0 && Task.isCancelled { return nil }
                if matches(it, q) { out.append(it); if out.count >= 60 { break } }
            }
            hits.append(out)
        }
        var progs: [(ch: Item, p: Programme)] = []
        for (i, ch) in live.enumerated() {
            if i % 500 == 0 && Task.isCancelled { return nil }
            let list = src.guides[ch.pid]?.programmes(for: ch) ?? src.short[ch.uid] ?? []
            for p in list where p.end > src.now && p.title.range(of: q, options: [.caseInsensitive, .diacriticInsensitive]) != nil {
                progs.append((ch, p))
                if progs.count >= 200 { break }
            }
            if progs.count >= 200 { break }
        }
        progs.sort { $0.p.start < $1.p.start }
        return (hits[0], hits[1], hits[2], Array(progs.prefix(40)))
    }

    @ViewBuilder private var results: some View {
        if !found.live.isEmpty {
            Rail(title: "Channels", count: found.live.count) {
                ForEach(found.live, id: \.uid) { it in
                    Button { player.play(it, channels: found.live) } label: { LiveCell(item: it) }.buttonStyle(.plain).frame(width: 116)
                        .cardMenu(it.uid, channels: found.live)
                }
            }
        }
        if !found.series.isEmpty {
            Rail(title: "Series", count: found.series.count) {
                ForEach(found.series, id: \.uid) { it in
                    NavigationLink(value: it) { PosterCell(item: it) }.buttonStyle(.plain).frame(width: 134).cardMenu(it.uid)
                }
            }
        }
        if !found.movies.isEmpty {
            Rail(title: "Movies", count: found.movies.count) {
                ForEach(found.movies, id: \.uid) { it in
                    NavigationLink(value: it) { PosterCell(item: it) }.buttonStyle(.plain).frame(width: 134).cardMenu(it.uid)
                }
            }
        }
        if !found.progs.isEmpty {
            RailHead(title: "In the TV guide", count: found.progs.count).padding(.top, 26).padding(.bottom, 10)
            VStack(spacing: 6) {
                ForEach(Array(found.progs.enumerated()), id: \.offset) { _, x in
                    Button { player.play(x.ch, channels: model.list(.live)) } label: {
                        HStack(spacing: 10) {
                            LogoBox(url: x.ch.logo, name: x.ch.name, size: 34)
                            VStack(alignment: .leading, spacing: 2) {
                                Text(x.p.title).font(.ag(13.5, .semibold)).foregroundStyle(Theme.text).lineLimit(1)
                                Text("\(x.ch.name) · \(dayClock(x.p.start))–\(clock(x.p.end))").font(.ag(12)).foregroundStyle(Theme.muted).lineLimit(1)
                            }
                            Spacer(minLength: 0)
                            if x.p.start <= AppModel.now { LiveBadge() }
                        }
                        .padding(10)
                        .background(Theme.panel, in: RoundedRectangle(cornerRadius: 10, style: .continuous))
                    }
                    .buttonStyle(.plain)
                }
            }
            .padding(.horizontal, 24)
        }
    }
}

/// "Today 19:30", "Thu 07:00"
func dayClock(_ ms: Double) -> String {
    let d = Date(timeIntervalSince1970: ms / 1000)
    if Calendar.current.isDateInToday(d) { return clock(ms) }
    return d.formatted(.dateTime.weekday(.abbreviated)) + " " + clock(ms)
}

/// Favorites and Recently viewed: channels as cards in a column, series and movies as posters
struct SnapSections: View {
    var snaps: [JSON]
    var history = false
    private let columns = Array(repeating: GridItem(.flexible(), spacing: 10, alignment: .top), count: 3)

    var body: some View {
        let live = snaps.filter { $0["kind"]?.string == "live" }
        let series = snaps.filter { ["series", "episode"].contains($0["kind"]?.string ?? "") }
        let movies = snaps.filter { $0["kind"]?.string == "movie" }
        VStack(alignment: .leading, spacing: 0) {
            if !live.isEmpty {
                RailHead(title: "Live TV", count: live.count).padding(.horizontal, -24).padding(.top, 18).padding(.bottom, 12)
                VStack(spacing: 8) {
                    ForEach(Array(live.enumerated()), id: \.offset) { _, s in SnapCell(snap: s, history: history) }
                }
            }
            if !series.isEmpty { grid("Series", series) }
            if !movies.isEmpty { grid("Movies", movies) }
        }
        .padding(.horizontal, 14)
    }

    private func grid(_ title: String, _ list: [JSON]) -> some View {
        VStack(alignment: .leading, spacing: 0) {
            RailHead(title: title, count: list.count).padding(.horizontal, -24).padding(.top, 22).padding(.bottom, 12)
            LazyVGrid(columns: columns, spacing: 16) {
                ForEach(Array(list.enumerated()), id: \.offset) { _, s in SnapCell(snap: s, history: history) }
            }
        }
    }
}

/// More › Favorites: from all the playlists
struct FavoritesPage: View {
    @EnvironmentObject private var model: AppModel

    var body: some View {
        let snaps = model.favs.reversed().compactMap { model.favdata[$0] }
        ScrollView {
            VStack(alignment: .leading, spacing: 0) {
                PageTitle(title: "Favorites").padding(.horizontal, 14).padding(.top, 16)
                if snaps.isEmpty {
                    EmptyNote(title: "No favorites yet",
                              text: "Tap the ♥ on a channel, movie or series and it will be listed here – from all your playlists.",
                              icon: "heart")
                } else {
                    SnapSections(snaps: snaps)
                }
            }
            .padding(.bottom, 40)
        }
        .agPage()
        .agChrome()
    }
}

/// More › Recently viewed: newest first
struct RecentPage: View {
    @EnvironmentObject private var model: AppModel
    @State private var confirm = false

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 0) {
                HStack {
                    PageTitle(title: "Recently viewed")
                    if !model.recent.isEmpty {
                        Button("Clear") { confirm = true }.buttonStyle(.agGhost)
                    }
                }
                .padding(.horizontal, 14).padding(.top, 16)
                if model.recent.isEmpty {
                    EmptyNote(title: "Nothing here yet", text: "What you watch shows up here, newest first.", icon: "clock")
                } else {
                    SnapSections(snaps: model.recent, history: true)
                }
            }
            .padding(.bottom, 40)
        }
        .agPage()
        .agChrome()
        .confirmationDialog("Clear Recently viewed?", isPresented: $confirm, titleVisibility: .visible) {
            Button("Clear", role: .destructive) { model.clearRecent() }
        }
    }
}

/// a simple flow: chips that wrap onto the next line
struct FlowLayout: Layout {
    var spacing: CGFloat = 8

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let width = proposal.width ?? .infinity
        var x: CGFloat = 0, y: CGFloat = 0, line: CGFloat = 0, widest: CGFloat = 0
        for v in subviews {
            let s = v.sizeThatFits(.unspecified)
            if x > 0 && x + s.width > width { x = 0; y += line + spacing; line = 0 }
            x += s.width + spacing
            line = max(line, s.height)
            widest = max(widest, x - spacing)
        }
        return CGSize(width: proposal.width ?? widest, height: y + line)
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        var x = bounds.minX, y = bounds.minY, line: CGFloat = 0
        for v in subviews {
            let s = v.sizeThatFits(.unspecified)
            if x > bounds.minX && x + s.width > bounds.maxX { x = bounds.minX; y += line + spacing; line = 0 }
            v.place(at: CGPoint(x: x, y: y), proposal: ProposedViewSize(s))
            x += s.width + spacing
            line = max(line, s.height)
        }
    }
}

/// Settings' sections (ui.js renderSettings): a row of buttons, and the one picked under them
enum SettingsPane: String, CaseIterable, Hashable {
    case appearance, dashboard, profiles, football, playback, languages, categories, downloads, sync, about

    var title: String {
        switch self {
        case .appearance: return "Appearance"
        case .dashboard: return "Dashboard"
        case .profiles: return "Profiles"
        case .football: return "Football"
        case .playback: return "Playback"
        case .languages: return "Languages"
        case .categories: return "Hidden categories"
        case .downloads: return "Downloads"
        case .sync: return "Sync"
        case .about: return "About"
        }
    }

    var icon: String {
        switch self {
        case .appearance: return "sun.max"
        case .dashboard: return "square.grid.2x2"
        case .profiles: return "person"
        case .football: return "soccerball"
        case .playback: return "play"
        case .languages: return "globe"
        case .categories: return "eye.slash"
        case .downloads: return "arrow.down.circle"
        case .sync: return "cloud"
        case .about: return "info.circle"
        }
    }

    var sub: String {
        switch self {
        case .appearance: return "Theme, palettes and accent colour."
        case .dashboard: return "What the dashboard shows, and in which order."
        case .profiles: return "Who is watching: each has their own favorites, history and progress."
        case .football: return "Your teams, your main team, and live football on the dashboard."
        case .playback: return "The next episode, and how the player decodes video."
        case .languages: return "Audio and subtitle languages, and subtitles from OpenSubtitles."
        case .categories: return "Categories you don’t want to see, per playlist."
        case .downloads: return "Where downloads are saved, and when they run."
        case .sync: return "Favorites, history and progress on all your devices. Never playlists or logins."
        case .about: return "The app, and what it keeps."
        }
    }
}

/// More › Settings
struct SettingsPage: View {
    @EnvironmentObject private var router: Router

    var body: some View {
        let pane = router.settingsPane
        VStack(alignment: .leading, spacing: 0) {
            FlowLayout(spacing: 8) {
                ForEach(SettingsPane.allCases, id: \.self) { p in
                    Chip(p.title, on: p == pane, icon: p.icon) { router.settingsPane = p }
                }
            }
            .padding(.horizontal, 14).padding(.top, 18)
            PageTitle(title: pane.title, sub: pane.sub).padding(.horizontal, 14).padding(.top, 22).padding(.bottom, 4)
            Group {
                switch pane {
                case .appearance: AppearanceView()
                case .dashboard: DashboardSettingsView()
                case .football: FootballSettingsView()
                case .downloads: DownloadsSettingsView()
                case .profiles: ProfilesView()
                case .playback: PlayerSettingsView()
                case .languages: LanguagesView()
                case .categories: HiddenCategoriesView()
                case .sync: SyncView()
                case .about: AboutPane()
                }
            }
            .frame(maxHeight: .infinity)
        }
        .agPage()
        .agChrome()
    }
}

/// Settings › About
struct AboutPane: View {
    @EnvironmentObject private var model: AppModel
    @EnvironmentObject private var discover: Discover

    /// the commit this copy was built from (set by CI), to tell builds apart
    private static var build: String {
        let b = Bundle.main.infoDictionary?["AGHBuild"] as? String ?? ""
        return b.isEmpty ? "" : "\nBuild \(b)"
    }

    /// the version in package.json, 3.6.0-beta.1 (CFBundleShortVersionString has only 3.6.0)
    private static var version: String {
        let info = Bundle.main.infoDictionary
        let full = info?["AGHVersion"] as? String ?? ""
        return full.isEmpty ? info?["CFBundleShortVersionString"] as? String ?? "" : full
    }

    var body: some View {
        ScrollView {
            SetCard {
                SetRow(title: "AG Horizon " + Self.version,
                       sub: "Live TV, movies and series from your own playlists." + Self.build, first: true)
                SetRow(title: "Recently viewed", sub: "What you watched, newest first. Your progress and favorites stay.") {
                    Button("Clear Recently viewed") { model.clearRecent() }
                        .buttonStyle(.agGhost).disabled(model.recent.isEmpty)
                }
            }
            .padding(.horizontal, 14).padding(.top, 12)
            VStack(spacing: 8) {
                if discover.tmdb.available {
                    Text("This product uses the TMDB API but is not endorsed or certified by TMDB.")
                }
                Text("Video is played by VLCKit from VideoLAN (LGPL 2.1).")
            }
            .font(.ag(13)).foregroundStyle(Theme.muted).multilineTextAlignment(.center)
            .frame(maxWidth: .infinity).padding(.horizontal, 24).padding(.top, 16).padding(.bottom, 30)
        }
    }
}

/// adding or changing a playlist: an Xtream account, an M3U link or an M3U file
struct PlaylistEditor: View {
    @EnvironmentObject private var model: AppModel
    @Environment(\.dismiss) private var dismiss

    let original: Playlist?
    @State private var p: Playlist
    @State private var link = ""
    @State private var fileText: String?
    @State private var importing = false
    @State private var checking = false
    @State private var checkResult: String?
    @State private var confirmDelete = false

    init(playlist: Playlist?) {
        original = playlist
        _p = State(initialValue: playlist ?? Playlist(name: "", type: .xtream))
    }

    private var valid: Bool {
        switch p.type {
        case .xtream: return !Xtream.normServer(p.server).isEmpty && !p.username.isEmpty && !p.password.isEmpty
        case .m3u: return URL(string: p.url)?.scheme != nil
        case .file: return fileText != nil || original?.type == .file
        }
    }

    var body: some View {
        Form {
            Section {
                TextField("Name", text: $p.name)
                Picker("Type", selection: $p.type) {
                    Text("Xtream Codes").tag(Playlist.Kind.xtream)
                    Text("M3U link").tag(Playlist.Kind.m3u)
                    Text("M3U file").tag(Playlist.Kind.file)
                }
            }
            .listRowBackground(Theme.panel)
            switch p.type {
            case .xtream:
                Section {
                    TextField("Paste a get.php or player_api.php link", text: $link)
                        .textInputAutocapitalization(.never).autocorrectionDisabled()
                        .onChange(of: link) { t in
                            if let x = Xtream.parseLink(t) {
                                p.server = x.server
                                p.username = x.username
                                p.password = x.password
                                link = ""
                            }
                        }
                } footer: { Text("Or fill in the fields below.") }
                .listRowBackground(Theme.panel)
                Section("Account") {
                    TextField("Server, e.g. http://provider.example:8080", text: $p.server)
                        .keyboardType(.URL).textInputAutocapitalization(.never).autocorrectionDisabled()
                    TextField("Username", text: $p.username).textInputAutocapitalization(.never).autocorrectionDisabled()
                    SecureField("Password", text: $p.password)
                    Picker("Live streams as", selection: $p.format) {
                        Text("Automatic").tag("m3u8")
                        Text("MPEG-TS").tag("ts")
                        Text("HLS (m3u8)").tag("hls")
                    }
                    if p.format == "m3u8" {
                        Text("Automatic: MPEG-TS, which carries on cleanly after a pause and in Picture in Picture; HLS if the provider refuses it.")
                            .font(.ag(13)).foregroundStyle(Theme.muted)
                    }
                    Button(checking ? "Checking…" : "Check the login") { check() }.disabled(!valid || checking)
                    if let checkResult { Text(checkResult).font(.ag(13)).foregroundStyle(Theme.muted) }
                }
                .listRowBackground(Theme.panel)
            case .m3u:
                Section("Link") {
                    TextField("https://…/playlist.m3u", text: $p.url)
                        .keyboardType(.URL).textInputAutocapitalization(.never).autocorrectionDisabled()
                }
                .listRowBackground(Theme.panel)
            case .file:
                Section("File") {
                    Button(fileText != nil ? "Chosen: \(p.fileName)" : original?.type == .file ? "Choose again (\(p.fileName))" : "Choose a file…") {
                        importing = true
                    }
                }
                .listRowBackground(Theme.panel)
            }
            Section("Optional") {
                TextField("TV guide link (XMLTV)", text: $p.epgUrl)
                    .keyboardType(.URL).textInputAutocapitalization(.never).autocorrectionDisabled()
                TextField("User agent the provider wants", text: $p.ua)
                    .textInputAutocapitalization(.never).autocorrectionDisabled()
            }
            .listRowBackground(Theme.panel)
            if original != nil {
                Section {
                    Button("Remove playlist", role: .destructive) { confirmDelete = true }
                }
                .listRowBackground(Theme.panel)
            }
        }
        .agForm()
        .navigationTitle(original == nil ? "Add playlist" : "Edit playlist")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            if original == nil {
                ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } }
            }
            ToolbarItem(placement: .confirmationAction) { Button("Save") { save() }.disabled(!valid) }
        }
        .fileImporter(isPresented: $importing, allowedContentTypes: [.data, .text, .plainText]) { result in
            guard case .success(let url) = result else { return }
            let scoped = url.startAccessingSecurityScopedResource()
            defer { if scoped { url.stopAccessingSecurityScopedResource() } }
            if let d = try? Data(contentsOf: url) {
                fileText = String(decoding: d, as: UTF8.self)
                p.fileName = url.lastPathComponent
                if p.name.isEmpty { p.name = url.deletingPathExtension().lastPathComponent }
            }
        }
        .confirmationDialog("Remove \(p.name)?", isPresented: $confirmDelete, titleVisibility: .visible) {
            Button("Remove", role: .destructive) {
                if let original { model.remove(original) }
                dismiss()
            }
        }
    }

    private func check() {
        checking = true
        checkResult = nil
        let candidate = p
        Task {
            do { checkResult = try await model.library.check(candidate) } catch { checkResult = error.localizedDescription }
            checking = false
        }
    }

    private func save() {
        var x = p
        x.server = x.type == .xtream ? Xtream.normServer(x.server) : x.server
        x.url = x.url.trimmingCharacters(in: .whitespacesAndNewlines)
        if x.name.trimmingCharacters(in: .whitespaces).isEmpty {
            x.name = x.type == .xtream ? (URL(string: x.server)?.host ?? "Playlist") : (URL(string: x.url)?.host ?? x.fileName)
        }
        model.save(x, fileText: x.type == .file ? fileText : nil)
        dismiss()
    }
}
