import AGHorizonKit
import SwiftUI

/// Live TV: the channel playing at the top, the channels below, by category, with search
struct LiveView: View {
    @EnvironmentObject private var model: AppModel
    @EnvironmentObject private var player: PlayerController
    @AppStorage(ActivePlaylist.key) private var active = ""
    @State private var category = ""          // "" all, "★" favorites
    @State private var guideChannel: Item?

    private var all: [Item] { model.inView(.live, active) }

    private var shown: [Item] {
        all.filter { it in category.isEmpty || (category == "★" ? model.isFav(it.uid) : it.group == category) }
    }

    private let columns = Array(repeating: GridItem(.flexible(), spacing: 10, alignment: .top), count: 3)

    var body: some View {
        VStack(spacing: 0) {
            if let c = player.current, c.kind == .live {
                PlayerSlot()
                nowPlaying(c)
            }
            let items = shown
            GridHead(title: category.isEmpty ? "All channels" : category == "★" ? "Favorites" : category,
                     count: "\(items.count) channel\(items.count == 1 ? "" : "s")") {
                Menu {
                    Picker("Category", selection: $category) {
                        Text("All channels").tag("")
                        Label("Favorites", systemImage: "heart").tag("★")
                        ForEach(categories(all), id: \.self) { Text($0).tag($0) }
                    }
                } label: {
                    HeadMenuLabel(title: "Categories", icon: "sidebar.left", chevron: true)
                }
            }
            list(items)
        }
        .agPage()
        .agChrome()
        .refreshable {
            await model.load(.live, force: true)
            await model.loadGuides(force: true)
        }
        .navigationDestination(isPresented: Binding(get: { guideChannel != nil }, set: { if !$0 { guideChannel = nil } })) {
            if let c = guideChannel { ChannelGuideView(channel: c) }
        }
    }

    private func nowPlaying(_ c: Item) -> some View {
        HStack(spacing: 8) {
            VStack(alignment: .leading, spacing: 2) {
                Text(c.catchUp.map { "\($0.title) · \(c.name)" } ?? c.name).font(.ag(15, .strong)).lineLimit(1)
                TimelineView(.everyMinute) { ctx in
                    let nn = Guide.nowNext(model.programmes(c), at: ctx.date.timeIntervalSince1970 * 1000)
                    Text([nn.now.map { "Now: \($0.title)" }, nn.next.map { "Next: \(clock($0.start)) \($0.title)" }]
                        .compactMap { $0 }.joined(separator: " · "))
                        .font(.ag(12)).foregroundStyle(Theme.muted).lineLimit(2)
                }
            }
            Spacer()
            NavigationLink { ChannelGuideView(channel: channelOf(c)) } label: { Image(systemName: "list.bullet.rectangle") }
                .buttonStyle(.agSquare)
                .accessibilityLabel("TV guide")
            Button { model.toggleFav(c) } label: {
                Image(systemName: model.isFav(c.uid) ? "heart.fill" : "heart")
            }
            .buttonStyle(.agSquare)
            .accessibilityLabel(model.isFav(c.uid) ? "Remove from favorites" : "Add to favorites")
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 10)
        .background(Theme.panel)
    }

    /// a catch-up programme's channel
    private func channelOf(_ c: Item) -> Item {
        guard let uid = c.catchUp?.channelUid else { return c }
        return model.item(uid) ?? c
    }

    @ViewBuilder private func list(_ items: [Item]) -> some View {
        if all.isEmpty {
            if model.loading.contains(.live) {
                ProgressView().tint(Theme.muted).frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                ScrollView {
                    EmptyNote(title: "No channels", text: model.playlists.isEmpty ? "Add a playlist under More › Playlists." : "Pull down to load again.",
                              icon: "antenna.radiowaves.left.and.right")
                }
            }
        } else {
            ScrollView {
                LazyVGrid(columns: columns, spacing: 16) {
                    ForEach(items, id: \.uid) { it in
                        Button { player.play(it, channels: items) } label: { LiveCell(item: it) }
                            .buttonStyle(.plain)
                            .contextMenu {
                                Button { player.play(it, channels: items) } label: { Label("Watch", systemImage: "play.fill") }
                                Button { guideChannel = it } label: { Label("TV guide", systemImage: "list.bullet.rectangle") }
                                Button { model.toggleFav(it) } label: {
                                    Label(model.isFav(it.uid) ? "Remove from favorites" : "Add to favorites",
                                          systemImage: model.isFav(it.uid) ? "heart.slash" : "heart")
                                }
                            }
                    }
                }
                .padding(.horizontal, 12).padding(.top, 12).padding(.bottom, 28)
            }
        }
    }
}
