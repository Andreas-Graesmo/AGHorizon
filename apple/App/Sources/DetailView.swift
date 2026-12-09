import AGHorizonKit
import SwiftUI

/// A movie's or a series' page: the player when it is playing, what it is about, and a series' episodes
struct DetailView: View {
    @EnvironmentObject private var model: AppModel
    @EnvironmentObject private var player: PlayerController
    @EnvironmentObject private var discover: Discover
    @EnvironmentObject private var downloads: Downloads
    var item: Item

    private func downloadSeason(_ eps: [Item]) {
        guard let p = model.playlist(item.pid) else { return }
        for e in eps { downloads.add(e, playlist: p, series: item) }
    }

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
                VStack(alignment: .leading, spacing: 16) {
                    if !playingHere { header }
                    titleBlock
                    if item.kind == .movie { movieButtons }
                    about
                    if item.kind == .series { episodes }
                }
                .padding()
            }
        }
        .navigationTitle(item.name)
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .navigationBarTrailing) {
                if item.kind == .movie { DownloadButton(item: item) }
            }
            ToolbarItem(placement: .navigationBarTrailing) {
                Button { model.toggleFav(item) } label: {
                    Image(systemName: model.isFav(item.uid) ? "star.fill" : "star")
                }
            }
        }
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

    // MARK: parts

    private var backdrop: String {
        if let a = info["backdrop_path"]?.array, let f = a.first?.string { return f }
        return info["backdrop_path"]?.string ?? info["cover_big"]?.string ?? info["movie_image"]?.string ?? item.logo
    }

    private var header: some View {
        Artwork(url: backdrop, name: item.name, ratio: 16 / 9)
    }

    private var titleBlock: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(item.name).font(.title2.bold())
            let facts = [item.year.isEmpty ? (info["releasedate"]?.string ?? info["releaseDate"]?.string ?? "").prefix(4).description : item.year,
                         TextTools.rating(info["rating"]).isEmpty ? item.rating : TextTools.rating(info["rating"]),
                         info["duration"]?.string ?? "",
                         info["genre"]?.string ?? item.genre]
                .filter { !$0.isEmpty }
            if !facts.isEmpty { Text(facts.joined(separator: " · ")).font(.subheadline).foregroundStyle(.secondary) }
        }
    }

    private var movieButtons: some View {
        let p = model.progress(item.uid)
        let resume = model.startAt(item) > 0
        return VStack(alignment: .leading, spacing: 8) {
            Button {
                player.play(item)
            } label: {
                Label(resume ? "Resume" : "Play", systemImage: "play.fill")
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 6)
            }
            .buttonStyle(.borderedProminent)
            if resume, let p {
                ProgressLine(fraction: p.fraction)
                Text("\(TextTools.duration(max(0, p.d - p.t))) left").font(.caption).foregroundStyle(.secondary)
            }
        }
    }

    @ViewBuilder private var about: some View {
        let plot = info["plot"]?.string ?? info["description"]?.string ?? item.plot
        if !plot.isEmpty { Text(plot).font(.body) }
        let cast = info["cast"]?.string ?? info["actors"]?.string ?? item.cast
        if let t = tmdb, !t.cast.isEmpty {
            CastRow(cast: t.cast)
        } else if !cast.isEmpty {
            Text("Cast: ").font(.subheadline.bold()) + Text(cast).font(.subheadline)
        }
        if let d = info["director"]?.string, !d.isEmpty {
            Text("Director: ").font(.subheadline.bold()) + Text(d).font(.subheadline)
        }
        if let error { Text(error).foregroundStyle(.red).font(.callout) }
        if detail == nil && error == nil && item.kind == .series { ProgressView().frame(maxWidth: .infinity) }
    }

    @ViewBuilder private var episodes: some View {
        if let d = detail, !seasons.isEmpty {
            if seasons.count > 1 {
                Picker("Season", selection: $season) {
                    ForEach(seasons, id: \.self) { Text("Season \($0)").tag($0) }
                }
                .pickerStyle(.menu)
            }
            let list = d.seasons[season] ?? []
            ForEach(Array(list.enumerated()), id: \.element.uid) { i, ep in
                Button {
                    // what comes after: the rest of this season, then the next seasons
                    let later = seasons.filter { $0 > season }.flatMap { d.seasons[$0] ?? [] }
                    player.play(ep, queue: Array(list.dropFirst(i + 1)) + later)
                } label: {
                    EpisodeRow(episode: ep)
                }
                .buttonStyle(.plain)
                .contextMenu {
                    if Downloads.canDownload(ep) {
                        Button { downloadSeason(list.filter { $0.uid == ep.uid }) } label: { Label("Download episode", systemImage: "arrow.down.circle") }
                        Button { downloadSeason(list) } label: { Label("Download the season", systemImage: "square.and.arrow.down.on.square") }
                    }
                }
            }
        } else if detail != nil {
            Text("No episodes").foregroundStyle(.secondary)
        }
    }
}

struct EpisodeRow: View {
    @EnvironmentObject private var model: AppModel
    @EnvironmentObject private var player: PlayerController
    var episode: Item

    var body: some View {
        HStack(alignment: .top, spacing: 12) {
            ZStack(alignment: .bottom) {
                Artwork(url: episode.logo.isEmpty ? episode.seriesLogo : episode.logo, name: episode.name, ratio: 16 / 9)
                if let p = model.progress(episode.uid), p.fraction > 0.01 { ProgressLine(fraction: p.fraction).padding(4) }
            }
            .frame(width: 120)
            VStack(alignment: .leading, spacing: 4) {
                Text(episode.title.isEmpty ? episode.name : episode.title)
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(player.current?.uid == episode.uid ? Theme.accent : Color.primary)
                    .lineLimit(2)
                let meta = ["E\(episode.num)", episode.duration].filter { !$0.isEmpty }.joined(separator: " · ")
                Text(meta).font(.caption).foregroundStyle(.secondary)
                if !episode.plot.isEmpty { Text(episode.plot).font(.caption).foregroundStyle(.secondary).lineLimit(3) }
            }
            Spacer(minLength: 0)
            DownloadMark(uid: episode.uid)
            if model.progress(episode.uid)?.watched == true {
                Image(systemName: "checkmark.circle.fill").foregroundStyle(Theme.accent)
            }
        }
        .contentShape(Rectangle())
    }
}
