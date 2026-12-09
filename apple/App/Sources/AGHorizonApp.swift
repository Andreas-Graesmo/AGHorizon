import Combine
import AGHorizonKit
import SwiftUI

@main
struct AGHorizonApp: App {
    @StateObject private var model: AppModel
    @StateObject private var player: PlayerController
    @StateObject private var router = Router()
    @StateObject private var sync: SyncService

    init() {
        let m = AppModel()
        _model = StateObject(wrappedValue: m)
        _player = StateObject(wrappedValue: PlayerController(model: m))
        _sync = StateObject(wrappedValue: SyncService(model: m))
    }

    var body: some Scene {
        WindowGroup {
            RootView()
                .environmentObject(model)
                .environmentObject(player)
                .environmentObject(router)
                .environmentObject(sync)
                .tint(Theme.accent)
                .preferredColorScheme(.dark)
        }
    }
}

enum Theme {
    static let accent = Color(red: 1, green: 0.48, blue: 0.35)
}

enum AppTab: Hashable { case home, live, movies, series, more }

/// which tab is showing, and the pages opened in each
@MainActor
final class Router: ObservableObject {
    @Published var tab = AppTab.home
    @Published var paths: [AppTab: NavigationPath] = [:]

    func path(_ t: AppTab) -> Binding<NavigationPath> {
        Binding(get: { self.paths[t] ?? NavigationPath() }, set: { self.paths[t] = $0 })
    }

    /// a title's page: in its own tab
    func open(_ it: Item, model: AppModel) {
        switch it.kind {
        case .live:
            tab = .live
        case .movie:
            tab = .movies
            var p = NavigationPath()
            p.append(it)
            paths[.movies] = p
        case .series:
            tab = .series
            var p = NavigationPath()
            p.append(it)
            paths[.series] = p
        case .episode:
            tab = .series
            var p = NavigationPath()
            if let s = model.item(it.seriesUid) { p.append(s) }
            paths[.series] = p
        }
    }
}

struct RootView: View {
    @State private var asking = false
    @State private var asked = false
    @EnvironmentObject private var model: AppModel
    @EnvironmentObject private var player: PlayerController
    @EnvironmentObject private var router: Router

    var body: some View {
        TabView(selection: $router.tab) {
            NavigationStack(path: router.path(.home)) { HomeView().destinations() }
                .tabItem { Label("Home", systemImage: "house") }.tag(AppTab.home)
            NavigationStack(path: router.path(.live)) { LiveView().destinations() }
                .tabItem { Label("Live TV", systemImage: "tv") }.tag(AppTab.live)
            NavigationStack(path: router.path(.movies)) { BrowseView(mode: .movie).destinations() }
                .tabItem { Label("Movies", systemImage: "film") }.tag(AppTab.movies)
            NavigationStack(path: router.path(.series)) { BrowseView(mode: .series).destinations() }
                .tabItem { Label("Series", systemImage: "rectangle.stack") }.tag(AppTab.series)
            NavigationStack(path: router.path(.more)) { MoreView().destinations() }
                .tabItem { Label("More", systemImage: "ellipsis.circle") }.tag(AppTab.more)
        }
        .background(WindowReader { player.attach(to: $0) })
        .sheet(isPresented: $asking) { WhoIsWatching() }
        .onAppear {
            if !asked && model.profiles.count > 1 && model.profileDefault.isEmpty { asking = true }
            asked = true
        }
        .onChange(of: model.profileId) { _ in player.stop() }
        .task {
            await model.loadAll(force: false)
            await model.loadGuides()
        }
        .onReceive(player.$openRequest.compactMap { $0 }) { it in
            router.open(it, model: model)
            player.openRequest = nil
        }
    }
}

extension View {
    /// the pages any list can open
    func destinations() -> some View {
        navigationDestination(for: Item.self) { DetailView(item: $0) }
    }
}
