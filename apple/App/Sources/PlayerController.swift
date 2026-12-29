import AGHorizonKit
import SwiftUI
import UIKit

/// The player (Player.swift's PlayerView, VLC) over the SwiftUI screens: in the box of the page that shows what is
/// playing (PlayerSlot), or small in a corner while browsing elsewhere, or full screen. It plays one thing at a time.
@MainActor
final class PlayerController: ObservableObject {
    @Published private(set) var current: Item?
    /// the mini player's "open": the page of what is playing
    @Published var openRequest: Item?

    weak var model: AppModel?
    weak var downloads: Downloads?
    private var view: PlayerView?
    private var token = 0
    /// the player's own window over the app's: its menus (subtitles, sound, •••) need a view controller to open
    /// from, and the window keeps it over everything else. Touches beside the player go through to the app.
    private let host = PlayerHostController()
    private var playerWindow: PlayerWindow?
    private var overlay: UIView { host.view }
    /// a sheet over the page (More): the player hides under it
    var covered = false { didSet { if covered != oldValue { place() } } }
    private var slots: [(id: UUID, rect: CGRect)] = []
    private var queue: [Item] = []          // episodes after this one
    private var channels: [Item] = []       // live: the list a swipe goes through
    private var lastSave = Date.distantPast

    private var clock: Timer?

    /// OpenSubtitles with the app's key (the repository secret, in Info.plist)
    static let openSubtitles = OpenSubtitles(
        key: Bundle.main.object(forInfoDictionaryKey: "AGHOpenSubtitlesKey") as? String ?? "",
        version: Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "1")

    init(model: AppModel) {
        self.model = model
        model.applyLook()
        model.lookChanged = { [weak self] in self?.view?.applySubtitleLook() }
        // a live channel's programme changes as the guide moves on
        clock = Timer.scheduledTimer(withTimeInterval: 30, repeats: true) { [weak self] _ in
            Task { @MainActor in self?.refreshTitles() }
        }
    }

    private func refreshTitles() {
        guard let it = current, it.kind == .live, it.catchUp == nil else { return }
        view?.setTitles(nil, liveLine(it))
    }

    /// "now: Dagsrevyen · next: Sporten 19:30"
    func liveLine(_ ch: Item) -> String {
        let nn = Guide.nowNext(model?.programmes(ch))
        if let now = nn.now { return now.title }
        return ch.group
    }

    /// once the app's window is there: the player's window goes over it, in the same scene
    func attach(to window: UIWindow) {
        guard playerWindow == nil, let scene = window.windowScene else { return }
        let w = PlayerWindow(windowScene: scene)
        w.windowLevel = window.windowLevel + 1
        w.backgroundColor = .clear
        w.rootViewController = host
        w.isHidden = false   // shown, but the app's window stays the key one (the keyboard, the menus there)
        playerWindow = w
        place()
    }

    // MARK: playing

    /// The stream as the phone's own player opens it, for AirPlay with the picture (#84): HLS, or an MP4 film (a
    /// download too). An Xtream channel has an HLS link beside its MPEG-TS one. Anything else: nil (AirPlay then
    /// carries VLC's sound only).
    static func airplayURL(_ it: Item, local: URL?) -> URL? {
        let native = #"\.(m3u8?|mp4|m4v|mov)(\?|$)"#
        if let local { return local.path.range(of: native, options: [.regularExpression, .caseInsensitive]) != nil ? local : nil }
        if it.url.range(of: native, options: [.regularExpression, .caseInsensitive]) != nil { return URL(string: it.url) }
        if it.kind == .live, it.xtream, it.url.lowercased().hasSuffix(".ts") { return URL(string: String(it.url.dropLast(3)) + ".m3u8") }
        return nil
    }

    /// queue: for an episode, the ones after it; channels: for a live channel, the list it was picked from
    func play(_ item: Item, queue: [Item] = [], channels: [Item] = []) {
        guard let model else { return }
        let local = downloads?.localURL(item.uid)
        // a download plays without its playlist (offline, or after the playlist changed)
        guard let p = model.playlist(item.pid) ?? (local != nil ? Playlist(id: item.pid, name: "", type: .m3u) : nil) else { return }
        Task {
            let it = item.isVod && local == nil ? await model.library.bestURL(item) : item
            guard var url = local ?? URL(string: it.url) else { return }
            // live TV through the app's relay, which keeps reading while the player is paused, so play carries on
            // where it paused, with the same picture (and the same Picture in Picture). An Xtream channel set to
            // Automatic is tried as MPEG-TS: HLS, after a pause, starts its picture over, which left Picture in
            // Picture grey. If the provider refuses MPEG-TS, the relay sends the player on to the HLS link.
            let hls = it.url.range(of: #"\.m3u8?(\?|$)"#, options: [.regularExpression, .caseInsensitive]) != nil
            if it.kind == .live && it.catchUp == nil && url.scheme?.hasPrefix("http") == true {
                if !hls, let relayed = await LiveRelay.shared.url(for: it.url, ua: p.ua) {
                    url = relayed
                } else if hls, it.xtream, p.format == "m3u8", it.url.lowercased().hasSuffix(".m3u8"),
                          let relayed = await LiveRelay.shared.url(for: String(it.url.dropLast(5)) + ".ts", ua: p.ua, fallback: it.url) {
                    url = relayed
                }
            }
            token += 1
            self.queue = queue
            if !channels.isEmpty { self.channels = channels }
            current = it
            model.pushRecent(it)
            var (title, sub) = Self.titles(it)
            if it.kind == .live && it.catchUp == nil {
                sub = liveLine(it)
                Task { await model.loadShortGuide(it); self.refreshTitles() }
            }
            var pi = PlayerItem(token: token, url: url, ua: p.ua, start: model.startAt(it), title: title, sub: sub,
                                audioLang: model.audioFor(it), subLang: model.subsFor(it), nextEp: queue.first.map(Self.episodeLabel) ?? "",
                                accent: PlayerItem.color(Look.shared.accentHex), live: it.kind == .live && it.catchUp == nil)
            pi.airplay = Self.airplayURL(it, local: local)
            if local == nil, let u = URL(string: it.url), u.scheme?.lowercased().hasPrefix("http") == true { pi.source = u }
            if local != nil, let saved = downloads?.savedSubtitles(item.uid), !saved.isEmpty {
                // a download's subtitles, saved next to it: added here (VLC's own search would add them a second time),
                // the one in the language wanted turned on
                let want = model.subsFor(it)
                let on = saved.first { $0.lang == want }?.url
                pi.options = [":sub-autodetect-file=0"]
                pi.subFiles = saved.map { ($0.url, $0.url == on) }
            }
            if let v = view {
                v.load(pi)
            } else {
                let v = PlayerView(item: pi)
                v.host = overlay
                v.onEvent = { [weak self] e in self?.event(e) }
                v.moreSubtitles = { [weak self] in self?.openSubtitlesMenu() ?? [] }
                v.isHidden = true
                overlay.addSubview(v)
                view = v
            }
            lastSave = .distantPast
            place()
            // a stream from the provider: downloads wait (Settings › Downloads), as most allow one or two connections
            downloads?.hold(local == nil)
        }
    }

    func stop() {
        downloads?.hold(false)
        view?.stop()
        view = nil
        current = nil
        queue = []
    }

    static func titles(_ it: Item) -> (String, String) {
        switch it.kind {
        case .episode: return (it.seriesName.isEmpty ? it.name : it.seriesName, it.name)
        case .movie: return (it.name, it.year)
        case .live where it.catchUp != nil: return (it.catchUp!.title, it.name)
        default: return (it.name, it.group)
        }
    }

    static func episodeLabel(_ e: Item) -> String { e.name }

    private func event(_ e: [String: Any]) {
        guard (e["token"] as? Int) == token, let type = e["type"] as? String, let it = current else { return }
        let pos = (e["pos"] as? Double) ?? 0, dur = (e["dur"] as? Double) ?? 0
        switch type {
        case "time":
            if Date().timeIntervalSince(lastSave) > 5 {
                lastSave = Date()
                model?.saveProgress(it, t: pos, d: dur)
            }
        case "ended":
            model?.markWatched(it, d: dur)
            // the next episode, unless Settings › Playback says not to
            if let next = queue.first, model?.autonext ?? true { play(next, queue: Array(queue.dropFirst())) } else { stop() }
        case "next":
            if dur > 0 { model?.markWatched(it, d: dur) }
            if let next = queue.first { play(next, queue: Array(queue.dropFirst())) }
        case "closed":
            if it.isVod && dur > 0 { model?.saveProgress(it, t: pos, d: dur) }
            stop()
        case "expand":
            openRequest = it
        case "picked":
            // remembered for this series, movie or channel
            if let lang = e["lang"] as? String { model?.remember(it, audio: (e["audio"] as? Bool) ?? false, lang: lang) }
        case "zap":
            let delta = (e["delta"] as? Int) ?? 1
            guard let i = channels.firstIndex(where: { $0.uid == it.uid }), !channels.isEmpty else { return }
            play(channels[(i + delta + channels.count) % channels.count])
        default:
            break
        }
    }

    // MARK: OpenSubtitles

    /// the subtitles menu's part: what OpenSubtitles has for this film or episode, looked for when the menu opens
    private func openSubtitlesMenu() -> [UIMenuElement] {
        guard let it = current, it.kind == .movie || it.kind == .episode, Self.openSubtitles.available else { return [] }
        let results = UIDeferredMenuElement { [weak self] done in
            Task { @MainActor in done(await self?.searchSubtitles(it) ?? []) }
        }
        return [UIMenu(title: "OpenSubtitles", image: UIImage(systemName: "magnifyingglass"), children: [results])]
    }

    private func searchSubtitles(_ it: Item) async -> [UIMenuElement] {
        guard let model else { return [] }
        func note(_ s: String) -> [UIMenuElement] { [UIAction(title: s, attributes: .disabled) { _ in }] }
        if model.osUser.isEmpty || model.osPassword.isEmpty { return note("Add your account in More › Languages and subtitles") }
        let langs = model.subSearchList
        var found: [OpenSubtitles.Result] = []
        do {
            for q in OpenSubtitles.queries(it, tmdb: await tmdbId(it), languages: langs) {
                found = try await Self.openSubtitles.search(q)
                if !found.isEmpty { break }
            }
        } catch {
            return note(error.localizedDescription)
        }
        if found.isEmpty { return note(langs.isEmpty ? "Nothing found" : "Nothing found in your languages") }
        return OpenSubtitles.rank(found, languages: langs).prefix(15).map { s in
            let a = UIAction(title: Languages.name(Languages.norm(s.lang))) { [weak self] _ in
                Task { await self?.fetchSubtitle(it, s) }
            }
            a.subtitle = [String(s.release.prefix(48)), s.sdh ? "SDH" : "", s.ai ? "machine-translated" : ""]
                .filter { !$0.isEmpty }.joined(separator: " · ")
            return a
        }
    }

    /// the title's TMDB id: the provider's, from the list or its details (a series' for an episode)
    private func tmdbId(_ it: Item) async -> String {
        guard let model else { return "" }
        let owner = it.kind == .episode ? model.item(it.seriesUid) : it
        guard let o = owner else { return "" }
        if !o.tmdb.isEmpty { return o.tmdb }
        guard let p = model.playlist(o.pid), let d = try? await model.library.detail(o, p) else { return "" }
        let v = d.info["tmdb_id"]?.string ?? d.info["tmdb"]?.string ?? ""
        return v.allSatisfy(\.isNumber) ? v : ""
    }

    private func fetchSubtitle(_ it: Item, _ s: OpenSubtitles.Result) async {
        guard let model else { return }
        do {
            let r = try await Self.openSubtitles.download(s.fileId, user: model.osUser, pass: model.osPassword)
            guard current?.uid == it.uid else { return }
            let f = FileManager.default.temporaryDirectory.appendingPathComponent("os-\(s.fileId).srt")
            try r.srt.write(to: f)
            view?.addSubtitle(f, lang: s.lang)
            model.remember(it, audio: false, lang: s.lang)
        } catch {
            // shown in the menu next time; the player keeps playing
        }
    }

    // MARK: where it is

    func setSlot(_ id: UUID, _ rect: CGRect?) {
        slots.removeAll { $0.id == id }
        if let rect { slots.append((id, rect)) }
        place()
    }

    private func place() {
        guard let v = view else { return }
        if let r = slots.last?.rect, r.width >= 20, r.height >= 20 {
            v.place(r, pageMode: .docked, covered: covered)
        } else if let w = overlay.window {
            // small, in the lower right corner above the tab bar
            let width = min(260, w.bounds.width * 0.56), height = width * 9 / 16
            let bottom = w.safeAreaInsets.bottom + 49 + 10
            v.place(CGRect(x: w.bounds.width - width - 10, y: w.bounds.height - bottom - height, width: width, height: height),
                    pageMode: .mini, covered: covered)
        }
    }
}

/// lets touches through to the screens below, except where the player is
final class PassthroughView: UIView {
    override func hitTest(_ point: CGPoint, with event: UIEvent?) -> UIView? {
        let hit = super.hitTest(point, with: event)
        return hit === self ? nil : hit
    }
}

/// the player's window: what isn't the player (or something it opened, like full screen or a menu) goes through
final class PlayerWindow: UIWindow {
    override func hitTest(_ point: CGPoint, with event: UIEvent?) -> UIView? {
        let hit = super.hitTest(point, with: event)
        return hit === self || hit === rootViewController?.view ? nil : hit
    }
}

/// the player window's controller: an empty, see-through layer the player is put on
final class PlayerHostController: UIViewController {
    override func loadView() {
        let v = PassthroughView()
        v.backgroundColor = .clear
        view = v
    }
    override var supportedInterfaceOrientations: UIInterfaceOrientationMask { .all }
    /// over the app (this window is on top): the app's own; full screen, the player's (light on black)
    override var preferredStatusBarStyle: UIStatusBarStyle {
        view.window?.isKeyWindow == true || Look.shared.isDark ? .lightContent : .darkContent
    }
}

/// whether a tab is the one showing: the tabs you left stay (each keeps its place), only hidden
private struct ActiveTabKey: EnvironmentKey { static let defaultValue = true }
extension EnvironmentValues {
    var activeTab: Bool {
        get { self[ActiveTabKey.self] }
        set { self[ActiveTabKey.self] = newValue }
    }
}

/// The page's player box: the player is put where this is, while it is on screen
struct PlayerSlot: View {
    @EnvironmentObject private var player: PlayerController
    @Environment(\.activeTab) private var active
    @State private var id = UUID()
    @State private var frame: CGRect?

    var body: some View {
        Color.black
            .aspectRatio(16 / 9, contentMode: .fit)
            .frame(maxWidth: .infinity)
            .background(GeometryReader { g in
                Color.clear
                    .onAppear { frame = g.frame(in: .global); report() }
                    .onChange(of: g.frame(in: .global)) { frame = $0; report() }
            })
            .onDisappear { frame = nil; report() }
            // on another tab the player goes small into the corner, as it does from a title's page
            // (the new value, as passed: the closure still sees the view as it was before the change)
            .onChange(of: active) { now in player.setSlot(id, now ? frame : nil) }
    }

    private func report() { player.setSlot(id, active ? frame : nil) }
}

/// the window the screens are in, for the player's layer
struct WindowReader: UIViewRepresentable {
    var found: (UIWindow) -> Void

    final class Probe: UIView {
        var found: ((UIWindow) -> Void)?
        override func didMoveToWindow() {
            super.didMoveToWindow()
            if let window { found?(window) }
        }
    }

    func makeUIView(context: Context) -> Probe {
        let v = Probe()
        v.isUserInteractionEnabled = false
        v.found = found
        return v
    }

    func updateUIView(_ v: Probe, context: Context) {}
}
