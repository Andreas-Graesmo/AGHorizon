import AGHorizonKit
import SwiftUI

/// A movie's or a series' page (workspace.js detail): its picture blurred behind the poster, what it is, Play and the
/// round buttons, what it is about, and a series' seasons and episodes. The player is at the top while it plays.
struct DetailView: View {
    @EnvironmentObject private var model: AppModel
    @EnvironmentObject private var player: PlayerController
    @EnvironmentObject private var discover: Discover
    @EnvironmentObject private var downloads: Downloads
    var item: Item

    @State private var detail: Library.Detail?
    @State private var tmdb: TMDBDetail?
    @State private var error: String?
    @State private var season = 0

    private var playingHere: Bool {
        guard let c = player.current else { return false }
        return c.uid == item.uid || (item.kind == .series && c.seriesUid == item.uid)
    }

    private var info: JSON { detail?.info ?? .null }
    private var seasons: [Int] { (detail?.seasons.keys).map { $0.sorted() } ?? [] }

    var body: some View {
        VStack(spacing: 0) {
            if playingHere { PlayerSlot() }
            ScrollView {
                VStack(alignment: .leading, spacing: 0) {
                    hero
                    VStack(alignment: .leading, spacing: 16) {
                        about
                        if item.kind == .series { episodes }
                    }
                    .padding(.horizontal, 24)
                    .padding(.bottom, 60)
                }
            }
        }
        .agPage()
        .agChrome(back: true)
        .task(id: item.uid) { await load() }
        .task(id: item.uid) {
            // the cast with photos, when the provider says which title on TMDB this is
            guard !item.tmdb.isEmpty, discover.tmdb.available else { return }
            tmdb = try? await discover.tmdb.title(tv: item.kind == .series, id: item.tmdb)
        }
        .onAppear { if item.kind == .series { discover.seen(item.uid) } }
    }

    private func load() async {
        guard let p = model.playlist(item.pid) else { error = "The playlist is gone"; return }
        do {
            let d = try await model.library.detail(item, p)
            detail = d
            discover.detailLoaded(item, d)
            if season == 0 {
                // the season of the episode you watched last, else the first
                let last = model.recent.first { $0["seriesUid"]?.string == item.uid }
                let s = Int(last?["season"]?.number ?? 0)
                season = d.seasons[s] != nil ? s : (d.seasons.keys.min() ?? 0)
            }
        } catch {
            self.error = error.localizedDescription
        }
    }

    // MARK: the top

    private var backdrop: String {
        if let a = info["backdrop_path"]?.array, let f = a.first?.string, !f.isEmpty { return f }
        if let f = info["backdrop_path"]?.string, !f.isEmpty { return f }
        return ""
    }

    private var poster: String { info["movie_image"]?.string ?? info["cover_big"]?.string ?? item.logo }

    private var facts: [String] {
        let year = item.year.isEmpty ? String((info["releasedate"]?.string ?? info["releaseDate"]?.string ?? info["release_date"]?.string ?? "").prefix(4)) : item.year
        let r = TextTools.rating(info["rating"]).isEmpty ? item.rating : TextTools.rating(info["rating"])
        return [year, info["duration"]?.string ?? "", info["genre"]?.string ?? item.genre, r.isEmpty || r == "0" ? "" : "★ \(r)"]
            .filter { !$0.isEmpty }
    }

    private var hero: some View {
        let pl = model.playlist(item.pid)
        let wide = backdrop
        return ZStack(alignment: .bottomLeading) {
            // .dt-bg: the wide picture, or the poster blurred
            GeometryReader { g in
                if !wide.isEmpty {
                    RemoteImage(url: wide).frame(width: g.size.width, height: g.size.height).clipped().opacity(0.55)
                } else {
                    RemoteImage(url: poster)
                        .frame(width: g.size.width + 80, height: g.size.height + 80)
                        .blur(radius: 40).opacity(0.45)
                        .frame(width: g.size.width, height: g.size.height).clipped()
                }
            }
            LinearGradient(stops: [.init(color: Theme.bg, location: 0), .init(color: Theme.bg.opacity(0.6), location: 0.4),
                                   .init(color: Theme.bg.opacity(0.15), location: 1)], startPoint: .bottom, endPoint: .top)
            VStack(alignment: .leading, spacing: 0) {
                if !playingHere {
                    RemoteImage(url: poster)
                        .frame(width: 140, height: 210)
                        .background(Theme.tile)
                        .clipShape(RoundedRectangle(cornerRadius: 6, style: .continuous))
                        .shadow(color: .black.opacity(0.6), radius: 20, y: 14)
                        .padding(.bottom, 26)
                }
                Eyebrow(text: [item.kind == .series ? "Series" : "Movie", pl?.name ?? ""].filter { !$0.isEmpty }.joined(separator: " · "))
                Text(item.name).font(.ag(34, .bold)).kerning(-0.4).foregroundStyle(Theme.text)
                    .lineLimit(3).padding(.top, 6).padding(.bottom, 10)
                if !facts.isEmpty {
                    HStack(spacing: 6) {
                        ForEach(facts, id: \.self) { f in
                            Text(f).font(.ag(12, .semibold)).foregroundStyle(Theme.text.opacity(0.9)).lineLimit(1)
                                .padding(.horizontal, 8).padding(.vertical, 3)
                                .background(Theme.panel3.opacity(0.8), in: RoundedRectangle(cornerRadius: 6))
                        }
                    }
                    .padding(.bottom, 4)
                }
                buttons.padding(.top, 8)
                if item.kind == .movie, model.startAt(item) > 0, let p = model.progress(item.uid) {
                    HStack(spacing: 10) {
                        ProgressLine(fraction: p.fraction).frame(maxWidth: 160)
                        Text("\(TextTools.duration(max(0, p.d - p.t))) left").font(.ag(12)).foregroundStyle(Theme.muted)
                    }
                    .padding(.top, 12)
                }
            }
            .padding(.horizontal, 24).padding(.top, playingHere ? 24 : 56).padding(.bottom, 20)
        }
    }

    // MARK: Play and the round buttons

    /// a series' Play: the episode you are in the middle of, the one after the last you finished, or the first
    private var nextEpisode: Item? {
        guard let d = detail else { return nil }
        let all = d.seasons.keys.sorted().flatMap { d.seasons[$0] ?? [] }
        guard !all.isEmpty else { return nil }
        if let last = model.recent.first(where: { $0["seriesUid"]?.string == item.uid && $0["kind"]?.string == "episode" }),
           let i = all.firstIndex(where: { $0.uid == last["uid"]?.string }) {
            if model.progress(all[i].uid)?.watched == true { return i + 1 < all.count ? all[i + 1] : all[i] }
            return all[i]
        }
        return all[0]
    }

    private func epCode(_ e: Item) -> String { String(format: "S%02dE%02d", e.season, e.num) }

    @ViewBuilder private var buttons: some View {
        HStack(spacing: 8) {
            if item.kind == .movie {
                let resume = model.startAt(item) > 0
                Button { player.play(item) } label: {
                    Label(resume ? "Resume" : "Play", systemImage: "play.fill")
                }
                .buttonStyle(AGButtonStyle(kind: .white, compact: true))
            } else if let ep = nextEpisode, let d = detail {
                Button {
                    let all = d.seasons.keys.sorted().flatMap { d.seasons[$0] ?? [] }
                    let i = all.firstIndex { $0.uid == ep.uid } ?? 0
                    player.play(ep, queue: Array(all.dropFirst(i + 1)))
                } label: {
                    HStack(spacing: 10) {
                        Image(systemName: "play.fill").font(.system(size: 13))
                        VStack(alignment: .leading, spacing: 0) {
                            Text(model.startAt(ep) > 0 ? "Resume" : "Play").font(.ag(12.5, .strong))
                            Text(epCode(ep)).font(.ag(11, .medium))
                        }
                    }
                    .padding(.vertical, -2)
                }
                .buttonStyle(AGButtonStyle(kind: .white, compact: true))
            }
            Button { model.toggleFav(item) } label: {
                Image(systemName: model.isFav(item.uid) ? "heart.fill" : "heart")
                    .foregroundStyle(model.isFav(item.uid) ? Theme.accent : Theme.text)
            }
            .buttonStyle(.agSquare)
            .accessibilityLabel(model.isFav(item.uid) ? "Remove from favorites" : "Add to favorites")
            if item.kind == .movie {
                let watched = model.progress(item.uid)?.watched == true
                Button { model.markWatched(item, d: model.progress(item.uid)?.d ?? 0) } label: {
                    Image(systemName: watched ? "checkmark.circle.fill" : "checkmark.circle")
                        .foregroundStyle(watched ? Theme.accent : Theme.text)
                }
                .buttonStyle(.agSquare)
                .accessibilityLabel("Mark as watched")
                .disabled(watched)
                if Downloads.canDownload(item) {
                    DownloadButton(item: item).buttonStyle(.agSquare)
                }
            }
        }
    }

    // MARK: what it is about

    @ViewBuilder private var about: some View {
        let plot = info["plot"]?.string ?? info["description"]?.string ?? item.plot
        if !plot.isEmpty { Text(plot).font(.ag(14.5)).lineSpacing(4).foregroundStyle(Theme.soft) }
        let cast = info["cast"]?.string ?? info["actors"]?.string ?? item.cast
        if let t = tmdb, !t.cast.isEmpty {
            CastRow(cast: t.cast)
        } else if !cast.isEmpty {
            fact("Cast", cast)
        }
        if let d = info["director"]?.string, !d.isEmpty { fact("Director", d) }
        if let error { Text(error).foregroundStyle(Theme.red).font(.ag(14)) }
        if detail == nil && error == nil && item.kind == .series { ProgressView().tint(Theme.muted).frame(maxWidth: .infinity) }
    }

    private func fact(_ k: String, _ v: String) -> some View {
        (Text(k + "  ").font(.ag(13, .strong)).foregroundColor(Theme.muted) + Text(v).font(.ag(13.5)).foregroundColor(Theme.text))
            .lineSpacing(3)
    }

    // MARK: a series' episodes

    private func downloadSeason(_ eps: [Item]) {
        guard let p = model.playlist(item.pid) else { return }
        for e in eps { downloads.add(e, playlist: p, series: item) }
    }

    @ViewBuilder private var episodes: some View {
        if let d = detail, !seasons.isEmpty {
            let list = d.seasons[season] ?? []
            HStack(spacing: 8) {
                Text("Episodes").font(.ag(14.5, .strong)).foregroundStyle(Theme.text)
                Text("\(seasons.reduce(0) { $0 + (d.seasons[$1]?.count ?? 0) })").font(.ag(12.5)).foregroundStyle(Theme.muted)
            }
            .padding(.top, 6)
            if seasons.count > 1 {
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 8) {
                        ForEach(seasons, id: \.self) { s in Chip("Season \(s)", on: s == season) { season = s } }
                    }
                }
            }
            VStack(spacing: 4) {
                ForEach(Array(list.enumerated()), id: \.element.uid) { i, ep in
                    Button {
                        // what comes after: the rest of this season, then the next seasons
                        let later = seasons.filter { $0 > season }.flatMap { d.seasons[$0] ?? [] }
                        player.play(ep, queue: Array(list.dropFirst(i + 1)) + later)
                    } label: {
                        EpisodeRow(episode: ep, seriesLogo: poster) {
                            if Downloads.canDownload(ep) {
                                Button { downloadSeason([ep]) } label: { Label("Download episode", systemImage: "arrow.down.circle") }
                                Button { downloadSeason(list) } label: { Label("Download the season", systemImage: "square.and.arrow.down.on.square") }
                            }
                            Button { model.markWatched(ep, d: model.progress(ep.uid)?.d ?? 0) } label: {
                                Label("Mark as watched", systemImage: "checkmark.circle")
                            }
                        }
                    }
                    .buttonStyle(.plain)
                }
            }
        } else if detail != nil {
            Text("No episodes").font(.ag(14)).foregroundStyle(Theme.muted)
        }
    }
}

/// .ep: an episode – its picture (or the series' poster with its number), its title, and a menu
struct EpisodeRow<Actions: View>: View {
    @EnvironmentObject private var model: AppModel
    @EnvironmentObject private var player: PlayerController
    var episode: Item
    var seriesLogo = ""
    @ViewBuilder var actions: Actions

    var body: some View {
        let playing = player.current?.uid == episode.uid
        let p = model.progress(episode.uid)
        // the episode's own still, with its number in the corner; with none (or only the series poster
        // repeated, as most lists do), the series poster blurred and dimmed, with the number in the middle
        let poster = episode.seriesLogo.isEmpty ? seriesLogo : episode.seriesLogo
        let still = !episode.logo.isEmpty && episode.logo != poster && episode.logo != seriesLogo
        HStack(spacing: 10) {
            ZStack {
                if still {
                    RemoteImage(url: episode.logo)
                    Text(episode.num > 0 ? "\(episode.num)" : "").font(.ag(12, .heavy)).foregroundStyle(.white)
                        .shadow(color: .black.opacity(0.8), radius: 2, y: 1)
                        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .bottomLeading)
                        .padding(.leading, 7).padding(.bottom, 6)
                } else {
                    RemoteImage(url: poster)
                        .scaleEffect(1.35).blur(radius: 10).brightness(-0.3).saturation(1.2)
                    Text(episode.num > 0 ? "\(episode.num)" : "").font(.ag(20, .heavy)).foregroundStyle(.white)
                        .shadow(color: .black.opacity(0.8), radius: 2, y: 1)
                }
            }
            .frame(width: 92, height: 52)
            .background(Theme.tile)
            .overlay(alignment: .bottom) { if let p, p.fraction > 0.01, !p.watched { CardBar(fraction: p.fraction) } }
            .clipShape(RoundedRectangle(cornerRadius: 7, style: .continuous))
            VStack(alignment: .leading, spacing: 3) {
                Text(episode.title.isEmpty ? episode.name : episode.title)
                    .font(.ag(16, .semibold))
                    .foregroundStyle(playing ? Theme.accent : Theme.text)
                    .lineLimit(2)
                if !episode.plot.isEmpty { Text(episode.plot).font(.ag(12.5)).foregroundStyle(Theme.muted).lineLimit(2) }
            }
            Spacer(minLength: 0)
            if p?.watched == true {
                Image(systemName: "checkmark").font(.system(size: 14, weight: .semibold)).foregroundStyle(Theme.accent)
            } else if !episode.duration.isEmpty {
                Text(episode.duration).font(.ag(12.5)).foregroundStyle(Theme.muted)
            }
            DownloadMark(uid: episode.uid)
            Menu { actions } label: {
                Image(systemName: "ellipsis").rotationEffect(.degrees(90))
                    .font(.system(size: 15, weight: .semibold)).foregroundStyle(Theme.muted)
                    .frame(width: 33, height: 33)
            }
        }
        .padding(.horizontal, 10).padding(.vertical, 8)
        .background(playing ? Theme.panel : Color.clear, in: RoundedRectangle(cornerRadius: 10, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 10, style: .continuous).stroke(playing ? Theme.line : Color.clear, lineWidth: 1))
        .contentShape(Rectangle())
    }
}

extension EpisodeRow where Actions == EmptyView {
    init(episode: Item, seriesLogo: String = "") {
        self.init(episode: episode, seriesLogo: seriesLogo) { EmptyView() }
    }
}
