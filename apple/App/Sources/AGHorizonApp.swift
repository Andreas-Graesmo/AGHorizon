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
    @ObservedObject private var look = Look.shared

    init() {
        // room for the posters (AsyncImage keeps them in URLCache.shared): the standard 4 MB in memory and 20 MB on disk
        // threw them out within a screen or two, and they were downloaded again on the way back
        URLCache.shared = URLCache(memoryCapacity: 64 << 20, diskCapacity: 512 << 20, directory: nil)
        let m = AppModel()
        Look.shared.load(m.store)   // the colours, and the bars UIKit draws in them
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
                .font(.ag(15))
                .preferredColorScheme(look.scheme)
        }
    }
}

enum AppTab: Hashable, CaseIterable { case home, live, movies, series, more }

/// which tab is showing, and the pages opened in each
@MainActor
final class Router: ObservableObject {
    @Published var tab = AppTab.home
    @Published var paths: [AppTab: NavigationPath] = [:]
    /// the page the More tab shows, and Settings' pane
    @Published var morePage = MorePage.playlists
    @Published var settingsPane = SettingsPane.appearance
    /// the More sheet is up
    @Published var moreOpen = false
    /// the playlist switcher (My playlists) is up
    @Published var switcherOpen = false

    /// a tab bar button: More opens its sheet (the bar stays on the page you are on); the tab you are on goes back to
    /// its first page
    func pick(_ t: AppTab) {
        if t == .more {
            withAnimation(.easeOut(duration: 0.18)) { moreOpen.toggle() }
            return
        }
        if t == tab { paths[t] = NavigationPath() }
        tab = t
        moreOpen = false
    }

    /// one of the pages behind More (or search, or a settings pane), in the More tab
    func go(_ p: MorePage, pane: SettingsPane? = nil) {
        morePage = p
        if let pane { settingsPane = pane }
        paths[.more] = NavigationPath()
        tab = .more
        withAnimation(.easeOut(duration: 0.18)) { moreOpen = false }
    }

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
    @State private var visited: Set<AppTab> = [.home]
    @State private var asking = false
    @State private var asked = false
    @EnvironmentObject private var model: AppModel
    @EnvironmentObject private var player: PlayerController
    @EnvironmentObject private var router: Router
    @EnvironmentObject private var discover: Discover
    @EnvironmentObject private var reminders: Reminders
    @ObservedObject private var look = Look.shared
    @Environment(\.colorScheme) private var scheme

    var body: some View {
        VStack(spacing: 0) {
            // the tabs you have been to stay, so each keeps its place
            ZStack {
                ForEach(AppTab.allCases, id: \.self) { t in
                    if visited.contains(t) {
                        tab(t)
                            .environment(\.activeTab, router.tab == t)
                            .opacity(router.tab == t ? 1 : 0)
                            .allowsHitTesting(router.tab == t)
                            .accessibilityHidden(router.tab != t)
                    }
                }
            }
            AGTabBar()
        }
        .id(look.version)   // Settings › Appearance changed: drawn again in the new colours
        .background(Theme.bg.ignoresSafeArea())
        .ignoresSafeArea(.keyboard, edges: .bottom)
        .onChange(of: scheme) { look.system(dark: $0 == .dark) }
        .onReceive(router.$tab) { visited.insert($0) }
        .onChange(of: router.moreOpen) { player.covered = $0 || router.switcherOpen }
        .onChange(of: router.switcherOpen) { player.covered = $0 || router.moreOpen }
        .overlay {
            if router.switcherOpen { SwitcherPopup().transition(.opacity) }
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
                    .font(.ag(13, .medium))
                    .padding(.horizontal, 14).padding(.vertical, 10)
                    .background(Theme.panel2, in: RoundedRectangle(cornerRadius: 12))
                    .overlay(RoundedRectangle(cornerRadius: 12).stroke(Theme.line, lineWidth: 1))
                    .shadow(color: .black.opacity(0.4), radius: 14, y: 6)
                    .foregroundStyle(Theme.text)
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
            #if DEBUG
            Screens.setUp(model)
            #endif
            async let t: Void = discover.refreshTrending()
            await model.loadAll(force: false)
            await model.loadGuides()
            await t
            #if DEBUG
            await Screens.show(router, model)
            #endif
        }
        .onReceive(player.$openRequest.compactMap { $0 }) { it in
            router.open(it, model: model)
            player.openRequest = nil
        }
    }
}

extension RootView {
    /// a tab: its pages in a navigation stack, the More sheet over them
    @ViewBuilder func tab(_ t: AppTab) -> some View {
        NavigationStack(path: router.path(t)) {
            switch t {
            case .home: HomeView().destinations()
            case .live: LiveView().destinations()
            case .series: BrowseView(mode: .series).destinations()
            case .movies: BrowseView(mode: .movie).destinations()
            case .more: MoreRoot().destinations()
            }
        }
        .overlay {
            if router.moreOpen { MoreSheet() }
        }
    }
}

/// the More tab: the page picked in the More sheet
struct MoreRoot: View {
    @EnvironmentObject private var router: Router
    @EnvironmentObject private var model: AppModel
    @AppStorage(ActivePlaylist.key) private var active = ""

    var body: some View {
        switch router.morePage {
        case .playlists: PlaylistsPage()
        case .search: SearchView()
        case .favorites: FavoritesPage()
        case .recent: RecentPage()
        case .guide: GuideGridView(channels: model.inView(.live, active), root: true)
        case .topRated: TopRatedView(root: true)
        case .football: FootballView(root: true)
        case .multiview: MultiviewView(root: true)
        case .downloads: DownloadsView(root: true)
        case .reminders: RemindersView(root: true)
        case .settings: SettingsPage()
        }
    }
}

extension View {
    /// a page's title: in the top bar's middle, or – a page of the More tab – in the page, under the web app's top bar
    @ViewBuilder func agTitle(_ title: String, root: Bool) -> some View {
        if root {
            VStack(spacing: 0) {
                PageTitle(title: title).padding(.horizontal, 14).padding(.top, 16).padding(.bottom, 8)
                self
            }
            .agPage()
            .agChrome()
        } else {
            navigationTitle(title).navigationBarTitleDisplayMode(.inline)
        }
    }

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
