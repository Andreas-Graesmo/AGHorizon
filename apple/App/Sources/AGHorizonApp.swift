import Combine
import AGHorizonKit
import SwiftUI

@main
struct AGHorizonApp: App {
    @UIApplicationDelegateAdaptor(AppDelegate.self) private var delegate
    @StateObject private var model: AppModel
    @StateObject private var player: PlayerController
    @StateObject private var router = Router()
    @StateObject private var sync: SyncService
    @StateObject private var discover: Discover
    @StateObject private var reminders: Reminders
    @StateObject private var downloads: Downloads
    @StateObject private var football = FootballIndex()

    init() {
        let m = AppModel()
        _model = StateObject(wrappedValue: m)
        let d = Downloads()
        let pc = PlayerController(model: m)
        pc.downloads = d
        d.model = m
        _player = StateObject(wrappedValue: pc)
        _downloads = StateObject(wrappedValue: d)
        _sync = StateObject(wrappedValue: SyncService(model: m))
        _discover = StateObject(wrappedValue: Discover(model: m))
        _reminders = StateObject(wrappedValue: Reminders(model: m))
    }

    var body: some Scene {
        WindowGroup {
            RootView()
                .environmentObject(model)
                .environmentObject(player)
                .environmentObject(router)
                .environmentObject(sync)
                .environmentObject(discover)
                .environmentObject(reminders)
                .environmentObject(downloads)
                .environmentObject(football)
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
    @EnvironmentObject private var discover: Discover
    @EnvironmentObject private var reminders: Reminders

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
        .onChange(of: model.profileId) { _ in
            player.stop()
            discover.loadProfile()
            reminders.load()
        }
        .onReceive(reminders.$notice.compactMap { $0 }) { n in
            discover.notice = n
            reminders.notice = nil
        }
        .onAppear {
            let (player, model) = (player, model)
            reminders.watch = { it in player.play(it, channels: model.shown(.live)) }
        }
        .overlay(alignment: .bottom) {
            if let n = discover.notice {
                Text(n)
                    .font(.footnote.weight(.medium))
                    .padding(.horizontal, 14).padding(.vertical, 10)
                    .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 12))
                    .padding(.bottom, 64).padding(.horizontal)
                    .onTapGesture { discover.notice = nil }
                    .task(id: n) {
                        try? await Task.sleep(nanoseconds: 5_000_000_000)
                        if discover.notice == n { discover.notice = nil }
                    }
                    .transition(.opacity)
            }
        }
        .task {
            async let t: Void = discover.refreshTrending()
            await model.loadAll(force: false)
            await model.loadGuides()
            await t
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
            .navigationDestination(for: Page.self) { page in
                switch page {
                case .topRated: TopRatedView()
                }
            }
    }
}
