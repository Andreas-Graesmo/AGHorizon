import AGHorizonKit
import SwiftUI

/// Live TV: the channel playing at the top, the channels below, by category, with search
struct LiveView: View {
    @EnvironmentObject private var model: AppModel
    @EnvironmentObject private var player: PlayerController
    @State private var category = ""          // "" all, "★" favorites
    @State private var query = ""
    @State private var guideChannel: Item?

    private var all: [Item] { model.shown(.live) }

    private var shown: [Item] {
        all.filter { it in
            (category.isEmpty || (category == "★" ? model.isFav(it.uid) : it.group == category)) && matches(it, query)
        }
    }

    var body: some View {
        VStack(spacing: 0) {
            if let c = player.current, c.kind == .live {
                PlayerSlot()
                nowPlaying(c)
            }
            list
        }
        .navigationTitle(category.isEmpty ? "Live TV" : category == "★" ? "Favorites" : category)
        .navigationBarTitleDisplayMode(.inline)
        .searchable(text: $query, prompt: "Search channels")
        .toolbar {
            ToolbarItem(placement: .navigationBarTrailing) {
                NavigationLink { GuideGridView(channels: shown) } label: { Image(systemName: "calendar") }
            }
            ToolbarItem(placement: .navigationBarTrailing) {
                NavigationLink { MultiviewView() } label: { Image(systemName: "square.grid.2x2") }
                    .accessibilityLabel("Multi view")
            }
            ToolbarItem(placement: .navigationBarTrailing) {
                Menu {
                    Picker("Category", selection: $category) {
                        Text("All channels").tag("")
                        Text("Favorites").tag("★")
                        ForEach(categories(all), id: \.self) { Text($0).tag($0) }
                    }
                } label: {
                    Image(systemName: "line.3.horizontal.decrease.circle")
                }
            }
        }
        .refreshable {
            await model.load(.live, force: true)
            await model.loadGuides(force: true)
        }
        .navigationDestination(isPresented: Binding(get: { guideChannel != nil }, set: { if !$0 { guideChannel = nil } })) {
            if let c = guideChannel { ChannelGuideView(channel: c) }
        }
    }

    private func nowPlaying(_ c: Item) -> some View {
        HStack {
            VStack(alignment: .leading, spacing: 2) {
                Text(c.catchUp.map { "\($0.title) · \(c.name)" } ?? c.name).font(.headline).lineLimit(1)
                TimelineView(.everyMinute) { ctx in
                    let nn = Guide.nowNext(model.programmes(c), at: ctx.date.timeIntervalSince1970 * 1000)
                    Text([nn.now.map { "Now: \($0.title)" }, nn.next.map { "Next: \(clock($0.start)) \($0.title)" }]
                        .compactMap { $0 }.joined(separator: " · "))
                        .font(.caption).foregroundStyle(.secondary).lineLimit(2)
                }
            }
            Spacer()
            NavigationLink { ChannelGuideView(channel: channelOf(c)) } label: { Image(systemName: "list.bullet.rectangle") }
            Button { model.toggleFav(c) } label: {
                Image(systemName: model.isFav(c.uid) ? "star.fill" : "star")
            }
        }
        .padding(.horizontal)
        .padding(.vertical, 8)
    }

    /// a catch-up programme's channel
    private func channelOf(_ c: Item) -> Item {
        guard let uid = c.catchUp?.channelUid else { return c }
        return model.item(uid) ?? c
    }

    @ViewBuilder private var list: some View {
        if all.isEmpty {
            if model.loading.contains(.live) {
                ProgressView().frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                EmptyNote(title: "No channels", text: model.playlists.isEmpty ? "Add a playlist under More." : "Pull down to load again.",
                          icon: "tv")
            }
        } else {
            let items = shown
            List(items, id: \.uid) { it in
                Button { player.play(it, channels: items) } label: { ChannelRow(item: it) }
                    .buttonStyle(.plain)
                    .contextMenu {
                        Button { guideChannel = it } label: { Label("TV guide", systemImage: "list.bullet.rectangle") }
                        Button { model.toggleFav(it) } label: {
                            Label(model.isFav(it.uid) ? "Remove from favorites" : "Add to favorites", systemImage: "star")
                        }
                    }
                    .swipeActions {
                        Button { model.toggleFav(it) } label: {
                            Label(model.isFav(it.uid) ? "Unfavorite" : "Favorite", systemImage: "star")
                        }
                        .tint(Theme.accent)
                    }
                    .swipeActions(edge: .leading) {
                        Button { guideChannel = it } label: { Label("Guide", systemImage: "list.bullet.rectangle") }
                    }
            }
            .listStyle(.plain)
        }
    }
}
