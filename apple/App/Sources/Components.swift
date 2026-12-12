import AGHorizonKit
import SwiftUI

/// a logo or poster from a link, with the title's initials while it loads or when there is none
struct Artwork: View {
    var url: String
    var name: String
    var ratio: CGFloat = 2 / 3
    var fit = false

    var body: some View {
        ZStack {
            RoundedRectangle(cornerRadius: 8).fill(Theme.tile)
            if let u = URL(string: url), !url.isEmpty {
                AsyncImage(url: u) { phase in
                    if let image = phase.image {
                        image.resizable().aspectRatio(contentMode: fit ? .fit : .fill)
                    } else {
                        placeholder
                    }
                }
            } else {
                placeholder
            }
        }
        .aspectRatio(ratio, contentMode: .fit)
        .clipShape(RoundedRectangle(cornerRadius: 8))
    }

    private var placeholder: some View {
        SwiftUI.Text(TextTools.initials(name))
            .font(.ag(18, .heavy))
            .foregroundStyle(Theme.muted)
    }
}

/// how far into a film or episode you are
struct ProgressLine: View {
    var fraction: Double

    var body: some View {
        GeometryReader { g in
            ZStack(alignment: .leading) {
                Rectangle().fill(Theme.panel3)
                Rectangle().fill(Theme.accent).frame(width: g.size.width * max(0, min(1, fraction)))
            }
        }
        .frame(height: 3)
        .clipShape(RoundedRectangle(cornerRadius: 1.5))
    }
}

/// a poster with its title, for the movie and series grids (.poster-card)
struct PosterCell: View {
    @EnvironmentObject private var model: AppModel
    @EnvironmentObject private var discover: Discover
    var item: Item
    var sub = ""

    var body: some View {
        VStack(spacing: 0) {
            CardImage(url: item.logo, name: item.name, progress: model.progress(item.uid).map { $0.watched ? 0 : $0.fraction } ?? 0)
                .overlay(alignment: .topTrailing) {
                    let n = discover.newCount(item.uid)
                    if n > 0 { NewTag(text: n == 1 ? "New" : "\(n) new") }
                }
            CardTitle(title: item.name, sub: sub)
        }
        .contentShape(Rectangle())
    }
}

/// .badge.new: new episodes, on a card's picture
struct NewTag: View {
    var text: String

    var body: some View {
        Text(text.uppercased()).font(.ag(10, .heavy)).kerning(0.4)
            .padding(.horizontal, 6).padding(.vertical, 3)
            .background(Theme.accent, in: RoundedRectangle(cornerRadius: 6))
            .foregroundStyle(Theme.accentInk)
            .padding(6)
    }
}

/// .live-card: a channel's logo on a tile, its name, and what is on
struct LiveCell: View {
    @EnvironmentObject private var model: AppModel
    @EnvironmentObject private var player: PlayerController
    var item: Item

    var body: some View {
        VStack(spacing: 0) {
            CardImage(url: item.logo, name: item.name, live: true)
                .overlay {
                    if player.current?.uid == item.uid {
                        RoundedRectangle(cornerRadius: 10, style: .continuous).stroke(Theme.accent, lineWidth: 2)
                    }
                }
                .overlay(alignment: .bottomTrailing) {
                    if model.isFav(item.uid) {
                        Image(systemName: "heart").font(.system(size: 11, weight: .semibold)).foregroundStyle(.white)
                            .padding(5).background(Color.black.opacity(0.55), in: RoundedRectangle(cornerRadius: 7)).padding(5)
                    }
                }
            TimelineView(.everyMinute) { ctx in
                let t = ctx.date.timeIntervalSince1970 * 1000
                let now = Guide.nowNext(model.programmes(item), at: t).now
                CardTitle(title: item.name, sub: now?.title ?? item.group, lines: 1)
            }
        }
        .contentShape(Rectangle())
    }
}

/// a live channel in a list
struct ChannelRow: View {
    @EnvironmentObject private var model: AppModel
    @EnvironmentObject private var player: PlayerController
    var item: Item

    var body: some View {
        HStack(spacing: 12) {
            Artwork(url: item.logo, name: item.name, ratio: 1, fit: true).frame(width: 44)
            VStack(alignment: .leading, spacing: 2) {
                Text(item.name).lineLimit(1)
                    .foregroundStyle(player.current?.uid == item.uid ? Theme.accent : Theme.text)
                TimelineView(.everyMinute) { ctx in
                    let t = ctx.date.timeIntervalSince1970 * 1000
                    if let now = Guide.nowNext(model.programmes(item), at: t).now {
                        VStack(alignment: .leading, spacing: 3) {
                            Text(now.title).font(.ag(12)).foregroundStyle(Theme.muted).lineLimit(1)
                            ProgressLine(fraction: (t - now.start) / max(1, now.end - now.start)).frame(maxWidth: 120)
                        }
                    } else {
                        Text(item.group).font(.ag(12)).foregroundStyle(Theme.muted).lineLimit(1)
                    }
                }
            }
            Spacer()
            if model.isFav(item.uid) { Image(systemName: "heart.fill").font(.ag(12)).foregroundStyle(Theme.accent) }
        }
        .contentShape(Rectangle())
    }
}

/// a playlist's state, as a line under its name
struct StatusText: View {
    var state: LoadState?

    var body: some View {
        switch state {
        case .loading?: Text("Loading…").foregroundStyle(Theme.muted)
        case .ok?: Text("Loaded").foregroundStyle(Theme.green)
        case .failed(let m)?: Text(m).foregroundStyle(Theme.red)
        case nil: Text("Not loaded").foregroundStyle(Theme.muted)
        }
    }
}

/// what a list shows when it has nothing (.empty-state): a big icon in the accent, a title and a line
struct EmptyNote: View {
    var title: String
    var text: String
    var icon: String

    var body: some View {
        VStack(spacing: 0) {
            Image(systemName: icon).font(.system(size: 34, weight: .regular)).foregroundStyle(Theme.accent).padding(.bottom, 14)
            Text(title).font(.ag(18, .strong)).foregroundStyle(Theme.text).padding(.bottom, 6).multilineTextAlignment(.center)
            Text(text).font(.ag(15)).foregroundStyle(Theme.muted).multilineTextAlignment(.center).frame(maxWidth: 420)
        }
        .padding(.horizontal, 20).padding(.vertical, 60)
        .frame(maxWidth: .infinity)
    }
}

/// categories in the order the provider gave them
func categories(_ items: [Item]) -> [String] {
    var seen = Set<String>(), out: [String] = []
    for it in items where !it.group.isEmpty && seen.insert(it.group).inserted { out.append(it.group) }
    return out
}

/// a search over names: every word somewhere in the name, any case or accent
func matches(_ it: Item, _ q: String) -> Bool {
    let words = q.split(separator: " ")
    guard !words.isEmpty else { return true }
    return words.allSatisfy { it.name.range(of: $0, options: [.caseInsensitive, .diacriticInsensitive]) != nil }
}

/// A card's long-press menu (ui.js cardMenuItems): only what fits the card. A channel: Watch. A film or an episode:
/// Play or Resume, Details, Mark as (not) watched. A series: Open. Then the heart (an episode's is its series'), and
/// Remove from history where the card is history (the dashboard's Recently watched rows and Recently viewed).
struct CardMenu: View {
    @EnvironmentObject private var model: AppModel
    @EnvironmentObject private var discover: Discover
    @EnvironmentObject private var player: PlayerController
    @EnvironmentObject private var router: Router
    var uid: String
    var history = false
    /// a channel's list a swipe goes through, when played from here
    var channels: [Item] = []
    /// the card's own snapshot, for one that is neither loaded nor kept (Continue watching's next episode)
    var snap: JSON? = nil

    var body: some View {
        // what is loaded, else the card's own record of it (an episode, or a playlist that isn't loaded)
        let loaded = model.item(uid)
        if let it = loaded ?? model.snapItem(uid) ?? snap.flatMap(AppModel.item(fromSnap:)) {
            switch it.kind {
            case .live:
                if let ch = loaded {
                    Button { player.play(ch, channels: channels.isEmpty ? model.shown(.live) : channels); router.open(ch, model: model) } label: {
                        Label("Watch", systemImage: "play.fill")
                    }
                }
            case .movie, .episode:
                let p = model.progress(it.uid)
                if it.kind == .episode || loaded != nil {
                    Button { play(it) } label: {
                        Label(p.map { !$0.watched && $0.t > 10 } == true ? "Resume" : "Play", systemImage: "play.fill")
                    }
                }
                Button { details(it) } label: { Label("Details", systemImage: "info.circle") }
                if p?.watched == true {
                    Button { model.clearProgress(it.uid) } label: { Label("Mark as not watched", systemImage: "checkmark.circle.badge.xmark") }
                } else {
                    Button { model.markWatched(it, d: p?.d ?? 0) } label: { Label("Mark as watched", systemImage: "checkmark.circle") }
                }
            case .series:
                Button { router.open(it, model: model) } label: { Label("Open", systemImage: "info.circle") }
            }
            // new episodes of a series (an episode's: its series'), followed or not
            let show = it.kind == .series ? it.uid : it.kind == .episode ? it.seriesUid : ""
            if !show.isEmpty {
                let on = discover.following(show)
                Button { discover.setFollowing(show, !on) } label: {
                    Label(on ? "Stop following new episodes" : "Follow new episodes", systemImage: on ? "bell.slash" : "bell")
                }
            }
            let fav = it.kind == .episode ? model.seriesOf(it) ?? it : it
            Button { model.toggleFav(fav) } label: {
                Label(model.isFav(fav.uid) ? "Remove from favorites" : "Add to favorites",
                      systemImage: model.isFav(fav.uid) ? "heart.slash" : "heart")
            }
        }
        if history && model.recent.contains(where: { $0["uid"]?.string == uid }) {
            Divider()
            Button(role: .destructive) { model.removeRecent(uid) } label: { Label("Remove from history", systemImage: "xmark") }
        }
    }

    private func details(_ it: Item) {
        if it.kind == .episode, let s = model.seriesOf(it) { router.open(s, model: model) } else { router.open(it, model: model) }
    }

    /// a film: its page, playing; an episode: its series' page, playing it (as the series has it) with the episodes
    /// after it
    private func play(_ it: Item) {
        if it.kind == .episode, let s = model.seriesOf(it) {
            Task {
                var ep = it, queue: [Item] = []
                if let p = model.playlist(s.pid), let d = try? await model.library.detail(s, p) {
                    let all = d.seasons.keys.sorted().flatMap { d.seasons[$0] ?? [] }
                    if let i = all.firstIndex(where: { $0.uid == it.uid }) { ep = all[i]; queue = Array(all.dropFirst(i + 1)) }
                }
                if !ep.url.isEmpty { player.play(ep, queue: queue) }
                router.open(s, model: model)
            }
        } else {
            player.play(it)
            router.open(it, model: model)
        }
    }
}

extension View {
    /// the card's long-press menu
    func cardMenu(_ uid: String, history: Bool = false, channels: [Item] = [], snap: JSON? = nil) -> some View {
        contextMenu { CardMenu(uid: uid, history: history, channels: channels, snap: snap) }
    }
}
