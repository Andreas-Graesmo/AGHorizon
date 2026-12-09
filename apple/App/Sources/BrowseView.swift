import AGHorizonKit
import SwiftUI

/// Movies or Series (workspace.js): posters in a grid under a bar with the category, how many, the order and Refine
struct BrowseView: View {
    @EnvironmentObject private var model: AppModel
    @AppStorage(ActivePlaylist.key) private var active = ""
    var mode: Mode
    @State private var category = ""
    @AppStorage("agh.vodSort") private var sort = "added"
    @State private var favOnly = false
    @State private var minRating = 0
    @State private var fromYear = 0

    private struct Sort: Hashable {
        var id: String
        var label: String
    }

    private static let sorts = [Sort(id: "added", label: "Newest"), Sort(id: "az", label: "A – Z"), Sort(id: "rating", label: "Top rated"),
                                Sort(id: "year", label: "Release year"), Sort(id: "", label: "Provider order")]

    private var all: [Item] { model.inView(mode, active) }

    private var shown: [Item] {
        var list = all.filter { category.isEmpty || $0.group == category }
        if favOnly { list = list.filter { model.isFav($0.uid) } }
        if minRating > 0 { list = list.filter { (Double($0.rating) ?? 0) >= Double(minRating) } }
        if fromYear > 0 { list = list.filter { (Int($0.year) ?? 0) >= fromYear } }
        switch sort {
        case "added": return list.sorted { $0.added != $1.added ? $0.added > $1.added : $0.num < $1.num }
        case "az": return list.sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
        case "rating": return list.sorted { (Double($0.rating) ?? 0) > (Double($1.rating) ?? 0) }
        case "year": return list.sorted { (Int($0.year) ?? 0) > (Int($1.year) ?? 0) }
        default: return list
        }
    }

    private var refined: Bool { favOnly || minRating > 0 || fromYear > 0 || !category.isEmpty }

    private let columns = Array(repeating: GridItem(.flexible(), spacing: 10, alignment: .top), count: 3)

    var body: some View {
        let items = shown
        VStack(spacing: 0) {
            GridHead(title: category.isEmpty ? (mode == .movie ? "All movies" : "All series") : category,
                     count: "\(items.count) \(mode == .movie ? (items.count == 1 ? "movie" : "movies") : "series")") {
                Menu {
                    Picker("Order", selection: $sort) {
                        ForEach(Self.sorts, id: \.id) { Text($0.label).tag($0.id) }
                    }
                } label: {
                    HeadMenuLabel(title: Self.sorts.first { $0.id == sort }?.label ?? "Newest", icon: "line.3.horizontal.decrease")
                }
                Menu {
                    Picker("Category", selection: $category) {
                        Text(mode == .movie ? "All movies" : "All series").tag("")
                        ForEach(categories(all), id: \.self) { Text($0).tag($0) }
                    }
                    .pickerStyle(.menu)
                    Toggle(isOn: $favOnly) { Label("Favorites only", systemImage: "heart") }
                    Picker("Rating", selection: $minRating) {
                        Text("Any rating").tag(0)
                        ForEach([5, 6, 7, 8], id: \.self) { Text("★ \($0) or more").tag($0) }
                    }
                    .pickerStyle(.menu)
                    Picker("Released", selection: $fromYear) {
                        Text("Any year").tag(0)
                        ForEach([2020, 2015, 2010, 2000, 1990], id: \.self) { Text("\(String($0)) or later").tag($0) }
                    }
                    .pickerStyle(.menu)
                    if refined {
                        Button("Clear") { category = ""; favOnly = false; minRating = 0; fromYear = 0 }
                    }
                } label: {
                    HeadMenuLabel(title: "Refine", icon: "slider.horizontal.3", chevron: true)
                        .overlay(alignment: .topTrailing) {
                            if refined { Circle().fill(Theme.accent).frame(width: 7, height: 7).offset(x: 2, y: -2) }
                        }
                }
            }
            if all.isEmpty {
                if model.loading.contains(mode) {
                    ProgressView().tint(Theme.muted).frame(maxWidth: .infinity, maxHeight: .infinity)
                } else {
                    ScrollView {
                        EmptyNote(title: mode == .movie ? "No movies" : "No series",
                                  text: model.playlists.isEmpty ? "Add a playlist under More › Playlists." : "Pull down to load again.",
                                  icon: mode == .movie ? "film" : "tv")
                    }
                }
            } else {
                ScrollView {
                    if items.isEmpty {
                        EmptyNote(title: "Nothing here", text: "No \(mode == .movie ? "movies" : "series") match what you picked under Refine.",
                                  icon: "slider.horizontal.3")
                    }
                    LazyVGrid(columns: columns, spacing: 16) {
                        ForEach(items, id: \.uid) { it in
                            NavigationLink(value: it) { PosterCell(item: it) }.buttonStyle(.plain)
                                .contextMenu {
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
        .agPage()
        .agChrome()
        .refreshable { await model.load(mode, force: true) }
    }
}
