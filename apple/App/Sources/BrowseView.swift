import AGHorizonKit
import SwiftUI

/// Movies or Series: posters by category, newest first, with search
struct BrowseView: View {
    @EnvironmentObject private var model: AppModel
    var mode: Mode
    @State private var category = ""
    @State private var query = ""

    private var all: [Item] { model.shown(mode) }

    private var shown: [Item] {
        let list = all.filter { (category.isEmpty || $0.group == category) && matches($0, query) }
        return category.isEmpty && query.isEmpty ? list.sorted { $0.added > $1.added } : list
    }

    private let columns = [GridItem(.adaptive(minimum: 104), spacing: 12)]

    var body: some View {
        Group {
            if all.isEmpty {
                if model.loading.contains(mode) {
                    ProgressView()
                } else {
                    EmptyNote(title: mode == .movie ? "No movies" : "No series",
                              text: model.playlists.isEmpty ? "Add a playlist under More." : "Pull down to load again.",
                              icon: mode == .movie ? "film" : "rectangle.stack")
                }
            } else {
                ScrollView {
                    LazyVGrid(columns: columns, spacing: 16) {
                        ForEach(shown, id: \.uid) { it in
                            NavigationLink(value: it) { PosterCell(item: it) }.buttonStyle(.plain)
                        }
                    }
                    .padding()
                }
            }
        }
        .navigationTitle(category.isEmpty ? (mode == .movie ? "Movies" : "Series") : category)
        .navigationBarTitleDisplayMode(.inline)
        .searchable(text: $query, prompt: mode == .movie ? "Search movies" : "Search series")
        .toolbar {
            ToolbarItem(placement: .navigationBarTrailing) {
                Menu {
                    Picker("Category", selection: $category) {
                        Text(mode == .movie ? "All movies" : "All series").tag("")
                        ForEach(categories(all), id: \.self) { Text($0).tag($0) }
                    }
                } label: {
                    Image(systemName: "line.3.horizontal.decrease.circle")
                }
            }
        }
        .refreshable { await model.load(mode, force: true) }
    }
}
