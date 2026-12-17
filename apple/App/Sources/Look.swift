import AGHorizonKit
import SwiftUI
import UIKit

/// Settings › Appearance (ui.js applyTheme, style.css): dark, light or the system's, a palette for each, and the
/// accent colour; kept under the web app's names. Theme's colours come from here. A change redraws the app.
final class Look: ObservableObject {
    static let shared = Look()

    /// [id, colour, ink, deep]: the accent, the text on it, and the deeper shade the light palettes use instead (with
    /// white text on it), as ui.js ACCENTS: the bright colours are too pale for text and icons on a light background.
    /// The player keeps the bright one (accentHex): it sits on the picture.
    static let accents: [(id: String, color: String, ink: String, deep: String)] = [
        ("blue", "#6ea1ff", "#06142b", "#175ad3"), ("violet", "#a78bfa", "#150a33", "#6940e2"), ("green", "#3ecf8e", "#04170f", "#276e4e"),
        ("pink", "#ff6b9d", "#2a0615", "#be154e"), ("amber", "#ffb347", "#1a1204", "#89570f"), ("teal", "#2dd4bf", "#03201c", "#226d63"),
        ("coral", "#ff7a59", "#2a0c04", "#b53414"), ("slate", "#94a3b8", "#0f1520", "#566377"),
    ]

    /// a palette's colours (style.css :root[data-palette])
    struct Palette {
        var id: String, name: String
        var bg: String, nav: String, side: String, panel: String, panel2: String, panel3: String, line: String
        var tile: String, head: String, text: String, muted: String
        var red = "#ff5a63", green = "#4fd1a1"
    }

    static let dark: [Palette] = [
        Palette(id: "midnight", name: "Midnight", bg: "#131826", nav: "#0a0d14", side: "#0e121e", panel: "#171d2d", panel2: "#1d2539",
                panel3: "#283049", line: "#222a40", tile: "#2a2b30", head: "#182036", text: "#e7eaf3", muted: "#909aaf"),
        Palette(id: "graphite", name: "Graphite", bg: "#18191c", nav: "#0f1012", side: "#131416", panel: "#1e1f23", panel2: "#25262b",
                panel3: "#303137", line: "#2a2b30", tile: "#2a2b30", head: "#1c1d21", text: "#e8e8ea", muted: "#999ba3"),
        Palette(id: "oled", name: "OLED black", bg: "#000000", nav: "#000000", side: "#050506", panel: "#0d0d0f", panel2: "#141417",
                panel3: "#222227", line: "#1a1a1e", tile: "#151518", head: "#0a0a0c", text: "#ececf0", muted: "#888a93"),
    ]

    static let light: [Palette] = [
        Palette(id: "soft", name: "Soft", bg: "#e6e9ef", nav: "#dde1e8", side: "#e1e5eb", panel: "#eef0f4", panel2: "#e2e6ec",
                panel3: "#d3d8e1", line: "#cfd5de", tile: "#d6dbe3", head: "#dde2e9", text: "#1f2430", muted: "#545d6f",
                red: "#c1252c", green: "#10734a"),
        Palette(id: "paper", name: "Paper", bg: "#ebe6de", nav: "#e2dcd2", side: "#e6e1d8", panel: "#f3efe8", panel2: "#e6e0d6",
                panel3: "#d8d0c3", line: "#d5cdbf", tile: "#dcd5c9", head: "#e2dbd0", text: "#2a251e", muted: "#5f574c",
                red: "#bd252b", green: "#0f6f48"),
        Palette(id: "bright", name: "Bright", bg: "#f1f3f8", nav: "#ffffff", side: "#fafbfd", panel: "#ffffff", panel2: "#eef1f7",
                panel3: "#e0e5ef", line: "#dde2ec", tile: "#e4e7ee", head: "#e8edf8", text: "#1a1f2b", muted: "#5a657c",
                red: "#d02830", green: "#117c50"),
    ]

    private var store: Store?

    /// "system", "dark" or "light"
    @Published private(set) var theme = "dark"
    @Published private(set) var darkPalette = "midnight"
    @Published private(set) var lightPalette = "soft"
    @Published private(set) var accent = "coral"
    /// "24" or "12"
    @Published private(set) var clock = "24"
    /// the dashboard's picture: "standard", "large" (the first row just peeking up) or "full" (all of the screen)
    @Published private(set) var heroSize = "standard"
    /// the system is dark (for "system")
    @Published var systemDark = true
    /// goes up on each change: the app is drawn again with it
    @Published private(set) var version = 0

    private(set) var palette = Look.dark[0]
    private(set) var accentColor = Color(hex: "#ff7a59")
    private(set) var accentInk = Color(hex: "#2a0c04")
    /// the accent as "#rrggbb", for the player
    var accentHex: String { (Self.accents.first { $0.id == accent } ?? Self.accents[6]).color }

    func load(_ s: Store) {
        store = s
        theme = s.get("tuner.theme")?.string ?? "dark"
        darkPalette = s.get("tuner.darkPalette")?.string ?? "midnight"
        lightPalette = s.get("tuner.lightPalette")?.string ?? "soft"
        accent = s.get("tuner.accent")?.string ?? "coral"
        clock = s.get("tuner.clock")?.string == "12" ? "12" : "24"
        heroSize = s.get("tuner.heroSize")?.string ?? "standard"
        systemDark = UIScreen.main.traitCollection.userInterfaceStyle != .light
        resolve()
    }

    /// dark now: the theme, or the system's
    var isDark: Bool { theme == "system" ? systemDark : theme != "light" }
    var scheme: ColorScheme? { theme == "system" ? nil : theme == "light" ? .light : .dark }
    var clock24: Bool { clock != "12" }

    func set(_ key: String, _ value: String) {
        store?.set("tuner." + key, .string(value))
        switch key {
        case "theme":
            theme = value
            systemDark = UIScreen.main.traitCollection.userInterfaceStyle != .light
        case "darkPalette": darkPalette = value
        case "lightPalette": lightPalette = value
        case "accent": accent = value
        case "clock": clock = value
        case "heroSize": heroSize = value; return
        default: return
        }
        resolve()
    }

    /// the system went dark or light
    func system(dark: Bool) {
        guard dark != systemDark else { return }
        systemDark = dark
        if theme == "system" { resolve() }
    }

    private func resolve() {
        palette = isDark ? (Self.dark.first { $0.id == darkPalette } ?? Self.dark[0])
                         : (Self.light.first { $0.id == lightPalette } ?? Self.light[0])
        let a = Self.accents.first { $0.id == accent } ?? Self.accents[6]
        accentColor = Color(hex: isDark ? a.color : a.deep)
        accentInk = Color(hex: isDark ? a.ink : "#ffffff")
        Theme.setUpUIKit()
        version += 1
        // the status bar: dark text on the light palettes (the player's window, on top, decides it)
        for case let scene as UIWindowScene in UIApplication.shared.connectedScenes {
            for w in scene.windows { w.rootViewController?.setNeedsStatusBarAppearanceUpdate() }
        }
    }

    /// a time of day as Settings › Appearance has it: 15:00 or 3:00 PM
    func time(_ d: Date) -> String {
        let f = DateFormatter()
        f.locale = Locale(identifier: clock24 ? "en_GB" : "en_US")
        f.dateFormat = clock24 ? "HH:mm" : "h:mm a"
        return f.string(from: d)
    }

    /// "Wed 15:00"
    func dayTime(_ d: Date) -> String { d.formatted(.dateTime.weekday(.abbreviated)) + " " + time(d) }

    /// "9 Dec 15:00"
    func dateTime(_ d: Date) -> String { d.formatted(.dateTime.month(.abbreviated).day()) + " " + time(d) }
}
