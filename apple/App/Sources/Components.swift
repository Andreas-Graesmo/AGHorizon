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
            RoundedRectangle(cornerRadius: 8).fill(Color.white.opacity(0.08))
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
            .font(.system(size: 18, weight: .semibold))
            .foregroundStyle(.secondary)
    }
}

/// how far into a film or episode you are
struct ProgressLine: View {
    var fraction: Double

    var body: some View {
        GeometryReader { g in
            ZStack(alignment: .leading) {
                Rectangle().fill(Color.white.opacity(0.25))
                Rectangle().fill(Theme.accent).frame(width: g.size.width * max(0, min(1, fraction)))
            }
        }
        .frame(height: 3)
        .clipShape(RoundedRectangle(cornerRadius: 1.5))
    }
}

/// a poster with its title, for the movie and series grids
struct PosterCell: View {
    @EnvironmentObject private var model: AppModel
    @EnvironmentObject private var discover: Discover
    var item: Item

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            ZStack(alignment: .bottom) {
                Artwork(url: item.logo, name: item.name)
                if let p = model.progress(item.uid), p.fraction > 0.01 {
                    ProgressLine(fraction: p.fraction).padding(6)
                }
            }
            .overlay(alignment: .topTrailing) {
                let n = discover.newCount(item.uid)
                if n > 0 {
                    Text(n == 1 ? "NEW" : "\(n) NEW").font(.caption2.bold())
                        .padding(.horizontal, 5).padding(.vertical, 2)
                        .background(Theme.accent, in: RoundedRectangle(cornerRadius: 4))
                        .foregroundStyle(Color.black)
                        .padding(4)
                }
            }
            Text(item.name).font(.caption).lineLimit(2).foregroundStyle(.primary)
            if !item.year.isEmpty { Text(item.year).font(.caption2).foregroundStyle(.secondary) }
        }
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
                    .foregroundStyle(player.current?.uid == item.uid ? Theme.accent : Color.primary)
                TimelineView(.everyMinute) { ctx in
                    let t = ctx.date.timeIntervalSince1970 * 1000
                    if let now = Guide.nowNext(model.programmes(item), at: t).now {
                        VStack(alignment: .leading, spacing: 3) {
                            Text(now.title).font(.caption).foregroundStyle(.secondary).lineLimit(1)
                            ProgressLine(fraction: (t - now.start) / max(1, now.end - now.start)).frame(maxWidth: 120)
                        }
                    } else {
                        Text(item.group).font(.caption).foregroundStyle(.secondary).lineLimit(1)
                    }
                }
            }
            Spacer()
            if model.isFav(item.uid) { Image(systemName: "star.fill").font(.caption).foregroundStyle(Theme.accent) }
        }
        .contentShape(Rectangle())
    }
}

/// a playlist's state, as a line under its name
struct StatusText: View {
    var state: LoadState?

    var body: some View {
        switch state {
        case .loading?: Text("Loading…").foregroundStyle(.secondary)
        case .ok?: Text("Loaded").foregroundStyle(.green)
        case .failed(let m)?: Text(m).foregroundStyle(.red)
        case nil: Text("Not loaded").foregroundStyle(.secondary)
        }
    }
}

/// what a list shows when it has nothing
struct EmptyNote: View {
    var title: String
    var text: String
    var icon: String

    var body: some View {
        VStack(spacing: 10) {
            Image(systemName: icon).font(.system(size: 40)).foregroundStyle(.secondary)
            Text(title).font(.headline)
            Text(text).font(.subheadline).foregroundStyle(.secondary).multilineTextAlignment(.center)
        }
        .padding(30)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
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
