#if DEBUG
import AGHorizonKit
import Foundation

/// For the CI's screenshots (Debug builds only): AGH_DEMO, a playlist link to add when there is none, and AGH_SCREEN,
/// the screen to show once it has loaded – home, live, series, movies, more, series-page, movie-page, guide, search,
/// playlists, settings, sync, languages, favorites.
@MainActor
enum Screens {
    static func setUp(_ model: AppModel) {
        let env = ProcessInfo.processInfo.environment
        if let url = env["AGH_DEMO"], !url.isEmpty, model.playlists.isEmpty {
            var p = Playlist(name: "Demo", type: .m3u)
            p.url = url
            model.save(p)
        }
    }

    static func show(_ router: Router, _ model: AppModel) async {
        guard let screen = ProcessInfo.processInfo.environment["AGH_SCREEN"] else { return }
        // the demo playlist loads on its own: wait for it (15 s at most)
        for _ in 0..<30 where model.list(.series).isEmpty || model.loading.count > 0 {
            try? await Task.sleep(nanoseconds: 500_000_000)
        }
        switch screen {
        case "live": router.tab = .live
        case "series": router.tab = .series
        case "movies": router.tab = .movies
        case "more": router.moreOpen = true
        case "series-page": if let s = model.list(.series).first { router.open(s, model: model) }
        case "movie-page": if let m = model.list(.movie).dropFirst().first { router.open(m, model: model) }
        case "guide": router.go(.guide)
        case "search": router.go(.search)
        case "playlists": router.go(.playlists)
        case "settings": router.go(.settings)
        case "sync": router.go(.settings, pane: .sync)
        case "languages": router.go(.settings, pane: .languages)
        case "dashboard": router.go(.settings, pane: .dashboard)
        case "football-settings": router.go(.settings, pane: .football)
        case "reminders": router.go(.reminders)
        case "light":   // kept: so it goes last
            Look.shared.set("theme", "light")
            router.tab = .home
        case "favorites": router.go(.favorites)
        default: router.tab = .home
        }
    }
}
#endif
