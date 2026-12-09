import AGHorizonKit
import SwiftUI

/// Live TV: the channel playing at the top, the channels below, by category, with search
struct LiveView: View {
    @EnvironmentObject private var model: AppModel
    @EnvironmentObject private var player: PlayerController
    @State private var category = ""          // "" all, "★" favorites
    @State private var query = ""

    private var all: [Item] { model.list(.live) }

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
        .refreshable { await model.load(.live, force: true) }
    }

    private func nowPlaying(_ c: Item) -> some View {
        HStack {
            VStack(alignment: .leading) {
                Text(c.name).font(.headline).lineLimit(1)
                Text(c.group).font(.caption).foregroundStyle(.secondary)
            }
            Spacer()
            Button { model.toggleFav(c) } label: {
                Image(systemName: model.isFav(c.uid) ? "star.fill" : "star")
            }
        }
        .padding(.horizontal)
        .padding(.vertical, 8)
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
                    .swipeActions {
                        Button { model.toggleFav(it) } label: {
                            Label(model.isFav(it.uid) ? "Unfavorite" : "Favorite", systemImage: "star")
                        }
                        .tint(Theme.accent)
                    }
            }
            .listStyle(.plain)
        }
    }
}
