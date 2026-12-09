import AGHorizonKit
import SwiftUI
import UIKit

/// The look of the web app (public/style.css): near-black chrome, navy surfaces, one accent colour, DM Sans.
/// The Midnight palette and the coral accent, its defaults.
enum Theme {
    static let accent = Color(hex: "#ff7a59")
    static let accentInk = Color(hex: "#2a0c04")
    static let bg = Color(hex: "#131826")
    static let nav = Color(hex: "#0a0d14")
    static let side = Color(hex: "#0e121e")
    static let panel = Color(hex: "#171d2d")
    static let panel2 = Color(hex: "#1d2539")
    static let panel3 = Color(hex: "#283049")
    static let line = Color(hex: "#222a40")
    static let tile = Color(hex: "#2a2b30")
    static let head = Color(hex: "#182036")
    static let text = Color(hex: "#e7eaf3")
    static let muted = Color(hex: "#8791a8")
    static let red = Color(hex: "#ff5a63")
    static let green = Color(hex: "#4fd1a1")
    /// a card's title: the text a little dimmed
    static let soft = text.opacity(0.82)

    /// the bars and lists UIKit draws: the navigation bar, the tab bar, segmented pickers
    static func setUpUIKit() {
        let nav = UINavigationBarAppearance()
        nav.configureWithOpaqueBackground()
        nav.backgroundColor = UIColor(Theme.nav)
        nav.shadowColor = .clear
        nav.titleTextAttributes = [.foregroundColor: UIColor(Theme.text), .font: AGWeight.strong.ui(15)]
        nav.largeTitleTextAttributes = [.foregroundColor: UIColor(Theme.text), .font: AGWeight.strong.ui(27)]
        let arrow = UIImage(systemName: "arrow.left", withConfiguration: UIImage.SymbolConfiguration(pointSize: 17, weight: .medium))
        nav.setBackIndicatorImage(arrow, transitionMaskImage: arrow)
        let back = UIBarButtonItemAppearance()
        back.normal.titleTextAttributes = [.foregroundColor: UIColor.clear, .font: AGWeight.regular.ui(1)]
        nav.backButtonAppearance = back
        let plain = UIBarButtonItemAppearance()
        plain.normal.titleTextAttributes = [.font: AGWeight.semibold.ui(15)]
        nav.buttonAppearance = plain
        nav.doneButtonAppearance = plain
        UINavigationBar.appearance().standardAppearance = nav
        UINavigationBar.appearance().scrollEdgeAppearance = nav
        UINavigationBar.appearance().compactAppearance = nav
        UINavigationBar.appearance().tintColor = UIColor(Theme.text)

        let tab = UITabBarAppearance()
        tab.configureWithOpaqueBackground()
        tab.backgroundColor = UIColor(Theme.nav)
        tab.shadowColor = UIColor(Theme.line)
        let item = UITabBarItemAppearance()
        item.normal.iconColor = UIColor(Theme.muted)
        item.normal.titleTextAttributes = [.foregroundColor: UIColor(Theme.muted), .font: AGWeight.semibold.ui(10.5)]
        item.selected.iconColor = UIColor(Theme.accent)
        item.selected.titleTextAttributes = [.foregroundColor: UIColor(Theme.accent), .font: AGWeight.semibold.ui(10.5)]
        tab.stackedLayoutAppearance = item
        tab.inlineLayoutAppearance = item
        tab.compactInlineLayoutAppearance = item
        UITabBar.appearance().standardAppearance = tab
        UITabBar.appearance().scrollEdgeAppearance = tab

        let seg = UISegmentedControl.appearance()
        seg.selectedSegmentTintColor = UIColor(Theme.accent)
        seg.backgroundColor = UIColor(Theme.panel2)
        seg.setTitleTextAttributes([.foregroundColor: UIColor(Theme.muted), .font: AGWeight.semibold.ui(14)], for: .normal)
        seg.setTitleTextAttributes([.foregroundColor: UIColor(Theme.accentInk), .font: AGWeight.semibold.ui(14)], for: .selected)

        UISearchBar.appearance().tintColor = UIColor(Theme.accent)
        UITextField.appearance(whenContainedInInstancesOf: [UISearchBar.self]).font = AGWeight.regular.ui(15)
        UISwitch.appearance().onTintColor = UIColor(Theme.accent)
        UIRefreshControl.appearance().tintColor = UIColor(Theme.muted)
    }
}

/// DM Sans, as the web app sets it: the weights it uses (650 is "strong"), and a display cut for big titles
enum AGWeight {
    case regular, medium, semibold, strong, bold, heavy

    func name(_ size: CGFloat) -> String {
        switch self {
        case .regular: return "DMSansAG-Regular"
        case .medium: return "DMSansAG-Medium"
        case .semibold: return "DMSansAG-SemiBold"
        case .strong: return size >= 22 ? "DMSansAG-DisplayStrong" : "DMSansAG-Strong"
        case .bold: return size >= 22 ? "DMSansAG-DisplayBold" : "DMSansAG-Bold"
        case .heavy: return "DMSansAG-ExtraBold"
        }
    }

    func ui(_ size: CGFloat) -> UIFont {
        UIFont(name: name(size), size: size) ?? .systemFont(ofSize: size)
    }
}

extension Font {
    /// DM Sans at a size in points (the web app's px), growing with the phone's text size
    static func ag(_ size: CGFloat, _ weight: AGWeight = .regular) -> Font {
        .custom(weight.name(size), size: size, relativeTo: size >= 20 ? .title2 : size >= 15 ? .body : .footnote)
    }
}

// MARK: buttons

/// .btn: the accent, white (the dashboard's and a title's Play), or a square icon button
struct AGButtonStyle: ButtonStyle {
    enum Kind { case accent, white, square, ghost }
    var kind: Kind = .accent
    var compact = false

    func makeBody(configuration: Configuration) -> some View {
        let fg: Color, bg: Color
        switch kind {
        case .accent: fg = Theme.accentInk; bg = Theme.accent
        case .white: fg = Color(hex: "#111111"); bg = .white
        case .square: fg = Theme.text; bg = Theme.panel3.opacity(0.8)
        case .ghost: fg = Theme.text; bg = Theme.panel2
        }
        return configuration.label
            .font(.ag(compact ? 12.5 : 16, .strong))
            .foregroundStyle(fg)
            .padding(.horizontal, kind == .square ? 0 : compact ? 18 : 16)
            .padding(.vertical, kind == .square ? 0 : compact ? 7 : 9)
            .frame(width: kind == .square ? 36 : nil, height: kind == .square ? 36 : nil)
            .background(bg, in: RoundedRectangle(cornerRadius: compact || kind == .square ? 8 : 10, style: .continuous))
            .modifier(Dim(pressed: configuration.isPressed))
    }

    /// pressed, a little; turned off, by half (as .btn[disabled])
    private struct Dim: ViewModifier {
        @Environment(\.isEnabled) private var enabled
        var pressed: Bool
        func body(content: Content) -> some View { content.opacity(!enabled ? 0.5 : pressed ? 0.8 : 1) }
    }
}

extension ButtonStyle where Self == AGButtonStyle {
    static var agAccent: AGButtonStyle { AGButtonStyle(kind: .accent) }
    static var agWhite: AGButtonStyle { AGButtonStyle(kind: .white) }
    static var agSquare: AGButtonStyle { AGButtonStyle(kind: .square) }
    static var agGhost: AGButtonStyle { AGButtonStyle(kind: .ghost) }
}

/// .chip-btn: a season, a genre, a filter
struct Chip: View {
    var title: String
    var on: Bool
    var icon: String?
    var action: () -> Void

    init(_ title: String, on: Bool, icon: String? = nil, action: @escaping () -> Void) {
        self.title = title
        self.on = on
        self.icon = icon
        self.action = action
    }

    var body: some View {
        Button(action: action) {
            HStack(spacing: 8) {
                if let icon { Image(systemName: icon).font(.system(size: 13, weight: .medium)) }
                Text(title).font(.ag(12.5, .strong)).lineLimit(1)
            }
            .padding(.horizontal, 14).frame(height: 28)
            .foregroundStyle(on ? Theme.accentInk : Theme.text)
            .background(on ? Theme.accent : Theme.panel3, in: SwiftUI.Capsule())
        }
        .buttonStyle(.plain)
    }
}

/// .pill: a count beside a heading
struct CountPill: View {
    var count: Int

    var body: some View {
        Text("\(count)").font(.ag(11, .bold)).foregroundStyle(Theme.muted)
            .padding(.horizontal, 8).frame(height: 16)
            .background(Theme.panel3, in: SwiftUI.Capsule())
    }
}

/// .hero-eyebrow / .dt-eyebrow: "MOVIE · RECENTLY ADDED · DEMO"
struct Eyebrow: View {
    var text: String

    var body: some View {
        Text(text.uppercased()).font(.ag(10.5, .heavy)).kerning(1).foregroundStyle(Theme.text.opacity(0.78)).lineLimit(1)
    }
}

// MARK: page parts

/// .grid-head: the bar over a grid, "All channels  10 channels", with buttons on the right
struct GridHead<Trailing: View>: View {
    var title: String
    var count: String
    @ViewBuilder var trailing: Trailing

    var body: some View {
        HStack(spacing: 10) {
            Text(title).font(.ag(14.5, .strong)).foregroundStyle(Theme.text).lineLimit(1).layoutPriority(1)
            Text(count).font(.ag(12)).foregroundStyle(Theme.muted).lineLimit(1)
            Spacer(minLength: 4)
            trailing.fixedSize()
        }
        .padding(.horizontal, 16)
        .frame(height: 46)
        .background(Theme.head)
    }
}

/// a button in a grid head: "Newest", "Refine"
struct HeadMenuLabel: View {
    var title: String
    var icon: String
    var chevron = false

    var body: some View {
        HStack(spacing: 7) {
            Image(systemName: icon).font(.system(size: 12, weight: .semibold))
            Text(title).font(.ag(12.5, .semibold)).lineLimit(1)
            if chevron { Image(systemName: "chevron.down").font(.system(size: 9, weight: .bold)) }
        }
        .foregroundStyle(Theme.text)
        .padding(.horizontal, 8).frame(height: 30)
    }
}

/// a page's title, as Favorites and Settings have it: big, with a line under it
struct PageTitle: View {
    var title: String
    var sub: String = ""
    var count: Int?

    var body: some View {
        VStack(alignment: .leading, spacing: 2) {
            HStack(alignment: .firstTextBaseline, spacing: 8) {
                Text(title).font(.ag(22, .strong)).foregroundStyle(Theme.text)
                if let count { Text("\(count)").font(.ag(13, .semibold)).foregroundStyle(Theme.accent) }
            }
            if !sub.isEmpty { Text(sub).font(.ag(15)).foregroundStyle(Theme.muted) }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}

/// .rail-head: a dashboard row's title and count
struct RailHead: View {
    var title: String
    var count: Int?

    var body: some View {
        HStack(spacing: 8) {
            Text(title).font(.ag(15.5, .semibold)).foregroundStyle(Theme.text)
            if let count { CountPill(count: count) }
            Spacer()
        }
        .padding(.horizontal, 24)
    }
}

/// .set-card: settings in a rounded panel
struct SetCard<Content: View>: View {
    @ViewBuilder var content: Content

    var body: some View {
        VStack(alignment: .leading, spacing: 0) { content }
            .padding(.horizontal, 20).padding(.vertical, 6)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(Theme.panel, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: 14, style: .continuous).stroke(Theme.line, lineWidth: 1))
    }
}

/// .set-row: a setting's name and what it does, with its control under them (as on a phone); a line above all but the
/// first in a card
struct SetRow<Control: View>: View {
    var title: String
    var sub = ""
    var first = false
    @ViewBuilder var control: Control

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            VStack(alignment: .leading, spacing: 2) {
                Text(title).font(.ag(16, .semibold)).foregroundStyle(Theme.text)
                if !sub.isEmpty { Text(sub).font(.ag(13)).foregroundStyle(Theme.muted).fixedSize(horizontal: false, vertical: true) }
            }
            control
        }
        .padding(.vertical, 14)
        .frame(maxWidth: .infinity, alignment: .leading)
        .overlay(alignment: .top) { if !first { Rectangle().fill(Theme.line).frame(height: 1) } }
    }
}

extension SetRow where Control == EmptyView {
    init(title: String, sub: String = "", first: Bool = false) {
        self.init(title: title, sub: sub, first: first) { EmptyView() }
    }
}

/// .seg: a choice of a few, the chosen one in the accent colour
struct Seg<Value: Hashable>: View {
    var options: [(value: Value, label: String)]
    @Binding var value: Value

    var body: some View {
        HStack(spacing: 2) {
            ForEach(options.indices, id: \.self) { i in
                let on = options[i].value == value
                Button { value = options[i].value } label: {
                    Text(options[i].label).font(.ag(15, .semibold)).lineLimit(1).minimumScaleFactor(0.8)
                        .foregroundStyle(on ? Theme.accentInk : Theme.muted)
                        .padding(.horizontal, 10).padding(.vertical, 6)
                        .background(on ? Theme.accent : Color.clear, in: RoundedRectangle(cornerRadius: 7, style: .continuous))
                }
                .buttonStyle(.plain)
            }
        }
        .padding(3)
        .background(Theme.panel2, in: RoundedRectangle(cornerRadius: 10, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 10, style: .continuous).stroke(Theme.line, lineWidth: 1))
    }
}

/// a <select>: the chosen value in a box with a small arrow, the choices in a menu
struct SelectBox<Content: View>: View {
    var value: String
    @ViewBuilder var content: Content

    var body: some View {
        Menu { content } label: {
            HStack {
                Text(value).font(.ag(15)).foregroundStyle(Theme.text).lineLimit(1)
                Spacer(minLength: 8)
                Image(systemName: "chevron.down").font(.system(size: 10, weight: .bold)).foregroundStyle(Theme.muted)
            }
            .agInput()
        }
    }
}

extension View {
    /// an <input>: the second panel colour, a thin line round it
    func agInput() -> some View {
        padding(.horizontal, 12).padding(.vertical, 9)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(Theme.panel2, in: RoundedRectangle(cornerRadius: 10, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: 10, style: .continuous).stroke(Theme.line, lineWidth: 1))
    }

    /// a page's background
    func agPage() -> some View {
        background(Theme.bg.ignoresSafeArea())
    }

    /// a Form or List drawn like the web app's cards: navy panels on the page's background
    func agForm() -> some View {
        scrollContentBackground(.hidden)
            .background(Theme.bg.ignoresSafeArea())
            .font(.ag(15))
    }

    /// the top bar of the web app on a phone: the playlist switcher, search and the profile
    func agChrome(back: Bool = false) -> some View {
        modifier(Chrome(back: back))
    }
}

/// the web app's top bar (#topbar, 42 high, the colour of the chrome) instead of the system's navigation bar, which
/// iOS 26 draws in glass: back (on a title's page), the playlist switcher, search and the profile
struct Chrome: ViewModifier {
    var back: Bool
    @Environment(\.dismiss) private var dismiss

    func body(content: Content) -> some View {
        content
            .safeAreaInset(edge: .top, spacing: 0) {
                HStack(spacing: 2) {
                    if back {
                        Button { dismiss() } label: {
                            Image(systemName: "arrow.left").font(.system(size: 17, weight: .medium))
                                .foregroundStyle(Theme.text).frame(width: 32, height: 30)
                        }
                        .accessibilityLabel("Back")
                    }
                    PlaylistSwitcher()
                    Spacer(minLength: 8)
                    SearchButton().frame(width: 32, height: 30)
                    ProfileMenu().frame(width: 34, height: 30)
                }
                .padding(.leading, back ? 4 : 10).padding(.trailing, 6)
                .frame(height: 42)
                .background(Theme.nav.ignoresSafeArea(edges: .top))
            }
            .toolbar(.hidden, for: .navigationBar)
    }
}

/// with the navigation bar hidden, a swipe from the edge still goes back
extension UINavigationController: UIGestureRecognizerDelegate {
    override open func viewDidLoad() {
        super.viewDidLoad()
        interactivePopGestureRecognizer?.delegate = self
    }

    public func gestureRecognizerShouldBegin(_ g: UIGestureRecognizer) -> Bool {
        viewControllers.count > 1
    }
}

/// #nav on a phone: the tab bar (Dashboard, Live TV, Series, Movies, More), flat in the chrome's colour
struct AGTabBar: View {
    @EnvironmentObject private var router: Router

    static let tabs: [(tab: AppTab, title: String, icon: String)] = [
        (.home, "Dashboard", "square.grid.2x2.fill"), (.live, "Live TV", "antenna.radiowaves.left.and.right"),
        (.series, "Series", "tv"), (.movies, "Movies", "film"), (.more, "More", "ellipsis"),
    ]

    var body: some View {
        HStack(spacing: 0) {
            ForEach(Self.tabs, id: \.title) { t in
                let on = router.tab == t.tab
                Button { router.pick(t.tab) } label: {
                    VStack(spacing: 4) {
                        Image(systemName: t.icon).font(.system(size: 19, weight: .regular)).frame(height: 22)
                        Text(t.title).font(.ag(10.5, .semibold)).kerning(0.1).lineLimit(1)
                    }
                    .foregroundStyle(on ? Theme.accent : Theme.muted)
                    .frame(maxWidth: .infinity, minHeight: 54)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityAddTraits(on ? .isSelected : [])
            }
        }
        .background(Theme.nav.ignoresSafeArea(edges: .bottom))
        .overlay(alignment: .top) { Rectangle().fill(Theme.line).frame(height: 1) }
    }
}

// MARK: the top bar

/// which playlist the tabs show: one, or all of them ("" – the Swift app's own setting, not synced)
enum ActivePlaylist {
    static let key = "agh.activePlaylist"
}

extension AppModel {
    /// a tab's items: the hidden categories left out, and only the playlist picked in the top bar
    func inView(_ mode: Mode, _ active: String) -> [Item] {
        let all = shown(mode)
        guard !active.isEmpty, playlists.contains(where: { $0.id == active }) else { return all }
        return all.filter { $0.pid == active }
    }
}

extension Playlist.Kind {
    var label: String {
        switch self {
        case .xtream: return "Xtream"
        case .m3u: return "M3U"
        case .file: return "M3U file"
        }
    }

    var icon: String {
        switch self {
        case .xtream: return "server.rack"
        case .m3u: return "cloud.fill"
        case .file: return "doc.fill"
        }
    }
}

/// .pl-switch: the playlist the app shows, and the others to pick
struct PlaylistSwitcher: View {
    @EnvironmentObject private var model: AppModel
    @EnvironmentObject private var router: Router
    @AppStorage(ActivePlaylist.key) private var active = ""

    private var current: Playlist? { model.playlists.first { $0.id == active } ?? (model.playlists.count == 1 ? model.playlists[0] : nil) }

    var body: some View {
        Menu {
            if model.playlists.count > 1 {
                Button { active = "" } label: { pick("All playlists", on: active.isEmpty || current == nil) }
            }
            ForEach(model.playlists) { p in
                Button { active = p.id } label: { pick(p.name, on: current?.id == p.id && !active.isEmpty || model.playlists.count == 1) }
            }
            Divider()
            Button { router.go(.playlists) } label: { Label("Manage playlists", systemImage: "list.bullet") }
        } label: {
            label
        }
    }

    private func pick(_ name: String, on: Bool) -> some View {
        if on { return AnyView(Label(name, systemImage: "checkmark")) }
        return AnyView(Text(name))
    }

    private var label: some View {
        let name = model.playlists.isEmpty ? "No playlist" : current?.name ?? "All playlists"
        let sub = model.playlists.isEmpty ? "Add one" : current?.type.label ?? "\(model.playlists.count) playlists"
        let state = current.flatMap { model.status[$0.id] }
        return HStack(spacing: 9) {
            ZStack(alignment: .bottomTrailing) {
                Image(systemName: current?.type.icon ?? "square.stack.3d.up.fill")
                    .font(.system(size: 13))
                    .foregroundStyle(Color(hex: "#8c99b4"))
                    .frame(width: 22, height: 22)
                if let state {
                    Circle().fill(dotColor(state)).frame(width: 7, height: 7)
                        .overlay(Circle().stroke(Theme.panel, lineWidth: 1))
                        .offset(x: -5, y: 0)
                }
            }
            VStack(alignment: .leading, spacing: 0) {
                Text(name).font(.ag(12.5, .strong)).foregroundStyle(Theme.text).lineLimit(1)
                Text(sub).font(.ag(10.5)).foregroundStyle(Theme.muted).lineLimit(1)
            }
            .frame(minWidth: 60, maxWidth: 140, alignment: .leading)
            Image(systemName: "chevron.down").font(.system(size: 10, weight: .semibold)).foregroundStyle(Theme.muted)
        }
        .padding(.leading, 9).padding(.trailing, 8)
        .frame(height: 32)
        .background(Theme.panel, in: RoundedRectangle(cornerRadius: 8))
        .overlay(RoundedRectangle(cornerRadius: 8).stroke(Theme.line, lineWidth: 1))
    }

    private func dotColor(_ s: LoadState) -> Color {
        switch s {
        case .ok: return Theme.green
        case .failed: return Theme.red
        case .loading: return Color(hex: "#f2b84b")
        }
    }
}

struct SearchButton: View {
    @EnvironmentObject private var router: Router

    var body: some View {
        Button { router.go(.search) } label: {
            Image(systemName: "magnifyingglass").font(.system(size: 16, weight: .medium)).foregroundStyle(Theme.text)
        }
        .accessibilityLabel("Search")
    }
}

/// the profile's round letter: switch profile, or manage them
struct ProfileMenu: View {
    @EnvironmentObject private var model: AppModel
    @EnvironmentObject private var router: Router

    var body: some View {
        Menu {
            ForEach(model.profiles, id: \.id) { p in
                Button { model.switchProfile(p.id) } label: {
                    if p.id == model.profileId { Label(p.name, systemImage: "checkmark") } else { Text(p.name) }
                }
            }
            Divider()
            Button { router.go(.settings, pane: .profiles) } label: { Label("Manage profiles", systemImage: "person.2") }
        } label: {
            ProfileAvatar(profile: model.currentProfile, size: 24)
        }
        .accessibilityLabel("Profile")
    }
}

// MARK: More

/// the pages that don't fit in the tab bar: the More sheet's tiles, and what the More tab shows
enum MorePage: String, Hashable, CaseIterable {
    case playlists, search, favorites, recent, guide, topRated, football, multiview, downloads, reminders, settings

    var title: String {
        switch self {
        case .playlists: return "Playlists"
        case .search: return "Search"
        case .favorites: return "Favorites"
        case .recent: return "Recently viewed"
        case .guide: return "TV guide"
        case .topRated: return "Top rated"
        case .football: return "Football"
        case .multiview: return "Multi view"
        case .downloads: return "Downloads"
        case .reminders: return "Reminders"
        case .settings: return "Settings"
        }
    }

    var icon: String {
        switch self {
        case .playlists: return "list.bullet"
        case .search: return "magnifyingglass"
        case .favorites: return "heart"
        case .recent: return "clock.arrow.circlepath"
        case .guide: return "list.bullet.indent"
        case .topRated: return "star"
        case .football: return "soccerball"
        case .multiview: return "square.grid.2x2"
        case .downloads: return "arrow.down.to.line"
        case .reminders: return "bell"
        case .settings: return "gearshape"
        }
    }
}

/// .more-sheet: a panel over the tab bar with the other pages as tiles
struct MoreSheet: View {
    @EnvironmentObject private var router: Router
    @EnvironmentObject private var downloads: Downloads

    private var pages: [MorePage] {
        MorePage.allCases.filter { $0 != .downloads || !downloads.entries.isEmpty }
    }

    var body: some View {
        ZStack(alignment: .bottom) {
            Color.black.opacity(0.45).ignoresSafeArea()
                .onTapGesture { withAnimation(.easeOut(duration: 0.18)) { router.moreOpen = false } }
            LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 6), count: 3), spacing: 6) {
                ForEach(pages, id: \.self) { p in
                    let on = router.tab == .more && router.morePage == p
                    Button { router.go(p) } label: {
                        VStack(spacing: 8) {
                            Image(systemName: p.icon).font(.system(size: 19, weight: .regular))
                            Text(p.title).font(.ag(12.5, .semibold)).lineLimit(1).minimumScaleFactor(0.8)
                        }
                        .foregroundStyle(on ? Theme.accent : Theme.text)
                        .frame(maxWidth: .infinity).frame(height: 72)
                        .background(on ? Theme.accent.opacity(0.16) : Theme.panel2, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
                    }
                    .buttonStyle(.plain)
                }
            }
            .padding(.horizontal, 12).padding(.vertical, 14)
            .background(Theme.panel, in: UnevenTop(radius: 16))
            .shadow(color: .black.opacity(0.4), radius: 20, y: -6)
            .transition(.move(edge: .bottom))
        }
    }
}

/// a rectangle with its top corners rounded (iOS 16 has no UnevenRoundedRectangle)
struct UnevenTop: Shape {
    var radius: CGFloat

    func path(in r: CGRect) -> Path {
        Path(UIBezierPath(roundedRect: r, byRoundingCorners: [.topLeft, .topRight],
                          cornerRadii: CGSize(width: radius, height: radius)).cgPath)
    }
}

// MARK: cards

/// .card: a poster (2:3) or a channel's logo on a tile, with its title under it
struct CardImage: View {
    var url: String
    var name: String
    var live = false
    /// how far into it you are: a bar along the bottom
    var progress: Double = 0

    var body: some View {
        Theme.tile
            .aspectRatio(live ? 5 / 4 : 2 / 3, contentMode: .fit)
            .overlay {
                if let u = URL(string: url), !url.isEmpty {
                    AsyncImage(url: u) { phase in
                        if let image = phase.image {
                            if live {
                                image.resizable().aspectRatio(contentMode: .fit).padding(.horizontal, 14).padding(.vertical, 7)
                            } else {
                                image.resizable().aspectRatio(contentMode: .fill)
                            }
                        } else {
                            initials
                        }
                    }
                } else {
                    initials
                }
            }
            .overlay(alignment: .bottom) { if progress > 0.01 { CardBar(fraction: progress) } }
            .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
            .overlay {
                if live { RoundedRectangle(cornerRadius: 10, style: .continuous).stroke(Theme.line.opacity(0.7), lineWidth: 1) }
            }
    }

    private var initials: some View {
        Text(TextTools.initials(name)).font(.ag(live ? 20 : 26, .bold)).foregroundStyle(Theme.muted)
    }
}

/// the title (and a line under it) of a card, centred like the web app's
struct CardTitle: View {
    var title: String
    var sub = ""
    var lines = 2

    var body: some View {
        VStack(spacing: 1) {
            Text(title).font(.ag(12, .medium)).foregroundStyle(Theme.soft).lineLimit(lines).multilineTextAlignment(.center)
            if !sub.isEmpty { Text(sub).font(.ag(11)).foregroundStyle(Theme.muted).lineLimit(1) }
        }
        .frame(maxWidth: .infinity)
        .padding(.top, 9)
    }
}
