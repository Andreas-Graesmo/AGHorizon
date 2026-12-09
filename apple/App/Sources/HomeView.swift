import AGHorizonKit
import SwiftUI

/// The start: continue watching, favorites and what you watched lately
struct HomeView: View {
    @EnvironmentObject private var model: AppModel
    @EnvironmentObject private var discover: Discover

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 24) {
                if model.playlists.isEmpty {
                    EmptyNote(title: "Welcome to AG Horizon", text: "Add your IPTV playlist under More to get started.",
                              icon: "sparkles.tv")
                }
                LiveFootballRow()
                row("Continue watching", model.continueWatching, wide: true)
                newEpisodes
                if discover.trending.count >= 5 {
                    itemRow("Trending this week", discover.trending.map(\.it))
                } else if discover.trendDone {
                    // too few found, or no TMDB: the newest instead
                    itemRow("Recently added", recentlyAdded)
                }
                row("Favorites", model.favs.compactMap { model.favdata[$0] }.reversed(), wide: false)
                row("Recently viewed", model.recent, wide: false)
            }
            .padding(.vertical)
        }
        .navigationTitle("AG Horizon")
        .toolbar {
            ToolbarItem(placement: .navigationBarTrailing) {
                NavigationLink(value: Page.topRated) { Image(systemName: "star.circle") }
                    .accessibilityLabel("Top rated")
            }
        }
        .refreshable { await model.loadAll(force: true) }
    }

    private var recentlyAdded: [Item] {
        Array((model.shown(.movie) + model.shown(.series)).filter { $0.added > 0 }.sorted { $0.added > $1.added }.prefix(20))
    }

    @ViewBuilder private var newEpisodes: some View {
        let list = discover.newEpItems
        if !list.isEmpty {
            VStack(alignment: .leading, spacing: 8) {
                Text("New episodes").font(.title3.bold()).padding(.horizontal)
                ScrollView(.horizontal, showsIndicators: false) {
                    LazyHStack(alignment: .top, spacing: 12) {
                        ForEach(Array(list.prefix(20).enumerated()), id: \.offset) { _, s in
                            let uid = s["uid"]?.string ?? ""
                            let fresh = discover.newEps[uid]?["fresh"]?.array ?? []
                            VStack(alignment: .leading, spacing: 2) {
                                SnapCell(snap: s, wide: false)
                                Text(fresh.count == 1 ? "New: \(Discover.epCode(fresh[0]))" : "\(fresh.count) new episodes")
                                    .font(.caption2).foregroundStyle(Theme.accent)
                            }
                            .frame(width: 110)
                        }
                    }
                    .padding(.horizontal)
                }
            }
        }
    }

    @ViewBuilder private func itemRow(_ title: String, _ items: [Item]) -> some View {
        if !items.isEmpty {
            VStack(alignment: .leading, spacing: 8) {
                Text(title).font(.title3.bold()).padding(.horizontal)
                ScrollView(.horizontal, showsIndicators: false) {
                    LazyHStack(alignment: .top, spacing: 12) {
                        ForEach(items.prefix(20), id: \.uid) { it in
                            NavigationLink(value: it) { PosterCell(item: it) }.buttonStyle(.plain).frame(width: 110)
                        }
                    }
                    .padding(.horizontal)
                }
            }
        }
    }

    @ViewBuilder private func row(_ title: String, _ snaps: [JSON], wide: Bool) -> some View {
        if !snaps.isEmpty {
            VStack(alignment: .leading, spacing: 8) {
                Text(title).font(.title3.bold()).padding(.horizontal)
                ScrollView(.horizontal, showsIndicators: false) {
                    LazyHStack(alignment: .top, spacing: 12) {
                        ForEach(Array(snaps.prefix(30).enumerated()), id: \.offset) { _, s in
                            SnapCell(snap: s, wide: wide).frame(width: wide ? 200 : 110)
                        }
                    }
                    .padding(.horizontal)
                }
            }
        }
    }
}

/// a favorite or something watched, from its snapshot: opens its page, or plays a channel
struct SnapCell: View {
    @EnvironmentObject private var model: AppModel
    @EnvironmentObject private var player: PlayerController
    @EnvironmentObject private var router: Router
    var snap: JSON
    var wide: Bool

    private var uid: String { snap["uid"]?.string ?? "" }
    private var kind: String { snap["kind"]?.string ?? "live" }
    private var name: String {
        kind == "episode" ? "\(snap["seriesName"]?.string ?? "") · \(snap["name"]?.string ?? "")" : snap["name"]?.string ?? ""
    }
    private var logo: String {
        let s = snap["seriesLogo"]?.string ?? ""
        return kind == "episode" && !s.isEmpty ? s : snap["logo"]?.string ?? ""
    }

    var body: some View {
        Button(action: open) {
            VStack(alignment: .leading, spacing: 4) {
                ZStack(alignment: .bottom) {
                    Artwork(url: logo, name: name, ratio: wide || kind == "live" ? 16 / 9 : 2 / 3, fit: kind == "live")
                    if let p = model.progress(uid), p.fraction > 0.01 { ProgressLine(fraction: p.fraction).padding(6) }
                }
                Text(name).font(.caption).lineLimit(2)
            }
        }
        .buttonStyle(.plain)
    }

    private func open() {
        if kind == "episode" {
            // an episode: play it from its series' episodes when they are known, else open the series
            if let s = model.item(snap["seriesUid"]?.string ?? "") {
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
