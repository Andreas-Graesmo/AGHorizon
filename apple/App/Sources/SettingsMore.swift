import AGHorizonKit
import SwiftUI

/// .set-row with a switch: the setting's name and what it does, the switch on the right
struct SetToggle: View {
    var title: String
    var sub = ""
    var first = false
    @Binding var isOn: Bool

    var body: some View {
        HStack(alignment: .center, spacing: 14) {
            VStack(alignment: .leading, spacing: 2) {
                Text(title).font(.ag(16, .semibold)).foregroundStyle(Theme.text)
                if !sub.isEmpty { Text(sub).font(.ag(13)).foregroundStyle(Theme.muted).fixedSize(horizontal: false, vertical: true) }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            Toggle("", isOn: $isOn).labelsHidden().tint(Theme.accent)
        }
        .padding(.vertical, 14)
        .overlay(alignment: .top) { if !first { Rectangle().fill(Theme.line).frame(height: 1) } }
    }
}

/// a settings pane's cards, scrolling under the pane's title
struct SetPane<Content: View>: View {
    @ViewBuilder var content: Content

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 16) { content }
                .padding(.horizontal, 14).padding(.top, 12).padding(.bottom, 30)
        }
    }
}

/// .set-sec: a heading between cards
struct SetSection: View {
    var title: String
    var body: some View { Text(title).font(.ag(15, .strong)).foregroundStyle(Theme.text).padding(.top, 8).padding(.leading, 2) }
}

// MARK: Appearance

/// Settings › Appearance: theme, time format, the palettes and the accent colour
struct AppearanceView: View {
    @ObservedObject private var look = Look.shared

    var body: some View {
        SetPane {
            SetCard {
                SetRow(title: "Theme", sub: "Dark, light, or follow your system.", first: true) {
                    Seg(options: [("system", "System"), ("dark", "Dark"), ("light", "Light")], value: bind("theme", look.theme))
                }
                SetRow(title: "Dashboard picture", sub: "How much of the screen the picture at the top of the dashboard fills. Large leaves the first row just peeking up.") {
                    Seg(options: [("standard", "Standard"), ("large", "Large"), ("full", "Full screen")], value: bind("heroSize", look.heroSize))
                }
                SetRow(title: "Time format", sub: "How times show: in the guide, on the Football page, in the player.") {
                    Seg(options: [("24", "24-hour (15:00)"), ("12", "12-hour (3:00 PM)")], value: bind("clock", look.clock))
                }
                SetRow(title: "Dark palette", sub: "Used when the app is dark. OLED black suits OLED screens and dark rooms.") {
                    PaletteSeg(palettes: Look.dark, value: bind("darkPalette", look.darkPalette))
                }
                SetRow(title: "Light palette", sub: "Used when the app is light. Channel logos get a dark backdrop so white logos stay visible.") {
                    PaletteSeg(palettes: Look.light, value: bind("lightPalette", look.lightPalette))
                }
                SetRow(title: "Accent colour") {
                    HStack(spacing: 10) {
                        ForEach(Look.accents.indices, id: \.self) { i in
                            let a = Look.accents[i]
                            Button { look.set("accent", a.id) } label: {
                                Circle().fill(Color(hex: a.color)).frame(width: 28, height: 28)
                                    .padding(3)
                                    .overlay(Circle().stroke(look.accent == a.id ? Theme.text : .clear, lineWidth: 2))
                            }
                            .buttonStyle(.plain)
                            .accessibilityLabel(a.id)
                            .accessibilityAddTraits(look.accent == a.id ? .isSelected : [])
                        }
                    }
                }
            }
        }
    }

    private func bind(_ key: String, _ value: String) -> Binding<String> {
        Binding(get: { value }, set: { look.set(key, $0) })
    }
}

/// a palette choice: its name with a dot in its two colours
private struct PaletteSeg: View {
    var palettes: [Look.Palette]
    @Binding var value: String

    var body: some View {
        HStack(spacing: 2) {
            ForEach(palettes, id: \.id) { p in
                let on = p.id == value
                Button { value = p.id } label: {
                    HStack(spacing: 6) {
                        Circle()
                            .fill(LinearGradient(colors: [Color(hex: p.bg), Color(hex: p.bg), Color(hex: p.panel3), Color(hex: p.panel3)],
                                                 startPoint: .topLeading, endPoint: .bottomTrailing))
                            .overlay(Circle().stroke(Color.gray.opacity(0.5), lineWidth: 1))
                            .frame(width: 13, height: 13)
                        Text(p.name).font(.ag(15, .semibold)).lineLimit(1).minimumScaleFactor(0.8)
                    }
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

// MARK: Dashboard

/// Settings › Dashboard: auto sort, and each row on or off (moved up or down when auto sort is off)
struct DashboardSettingsView: View {
    @EnvironmentObject private var model: AppModel

    var body: some View {
        let auto = model.dashAuto
        let rows = model.dashOrder
        SetPane {
            SetCard {
                SetToggle(title: "Auto sort",
                          sub: "What you watched last moves up: watch a series, and Recently watched series comes first. Your favorites always stay at the top. Switch off to set the order yourself.",
                          first: true, isOn: Binding(get: { auto }, set: { model.dashAuto = $0 }))
            }
            SetCard {
                ForEach(Array(rows.enumerated()), id: \.element.id) { i, r in
                    row(r, i: i, count: rows.count, auto: auto)
                }
            }
        }
    }

    private func row(_ r: AppModel.DashRow, i: Int, count: Int, auto: Bool) -> some View {
        let info = AppModel.dashRows.first { $0.id == r.id }
        return HStack(spacing: 10) {
            VStack(alignment: .leading, spacing: 2) {
                Text(info?.name ?? r.id).font(.ag(16, .semibold)).foregroundStyle(Theme.text)
                if let about = info?.about, !about.isEmpty {
                    Text(about).font(.ag(13)).foregroundStyle(Theme.muted).fixedSize(horizontal: false, vertical: true)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            if !auto {
                HStack(spacing: 4) {
                    arrow("chevron.up", "Move up", enabled: i > 0) { move(r.id, by: -1) }
                    arrow("chevron.down", "Move down", enabled: i < count - 1) { move(r.id, by: 1) }
                }
            }
            Toggle("", isOn: Binding(get: { r.on }, set: { on in
                model.setDashRows(model.dashRowsSet.map { $0.id == r.id ? AppModel.DashRow(id: $0.id, on: on) : $0 })
            }))
            .labelsHidden().tint(Theme.accent)
            .accessibilityLabel("Show \(info?.name ?? r.id)")
        }
        .padding(.vertical, 14)
        .overlay(alignment: .top) { if i > 0 { Rectangle().fill(Theme.line).frame(height: 1) } }
    }

    private func arrow(_ icon: String, _ label: String, enabled: Bool, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: icon).font(.system(size: 13, weight: .semibold))
                .foregroundStyle(Theme.text)
                .frame(width: 32, height: 32)
                .background(Theme.panel3, in: RoundedRectangle(cornerRadius: 8, style: .continuous))
        }
        .buttonStyle(.plain)
        .disabled(!enabled).opacity(enabled ? 1 : 0.35)
        .accessibilityLabel(label)
    }

    private func move(_ id: String, by d: Int) {
        var rows = model.dashRowsSet
        guard let i = rows.firstIndex(where: { $0.id == id }), rows.indices.contains(i + d) else { return }
        rows.swapAt(i, i + d)
        withAnimation(.easeOut(duration: 0.15)) { model.setDashRows(rows) }
    }
}

// MARK: Football

/// Settings › Football: the main team, whose matches Home shows, and the teams you follow
struct FootballSettingsView: View {
    @EnvironmentObject private var model: AppModel

    var body: some View {
        let teams = model.footballTeams.compactMap(Football.team)
        let chosen = Set(model.footballTeams)
        SetPane {
            SetCard {
                SetRow(title: "Main team", sub: "The Football page opens on it.", first: true) {
                    if teams.isEmpty {
                        Text("Pick your teams below first.").font(.ag(14)).foregroundStyle(Theme.muted)
                    } else {
                        SelectBox(value: model.footballMain?.name ?? "") {
                            Picker("", selection: Binding(get: { model.footballMain?.id ?? "" },
                                                          set: { model.store.set("tuner.fbMain", .string($0)); model.objectWillChange.send() })) {
                                ForEach(teams) { Text($0.name).tag($0.id) }
                            }
                        }
                    }
                }
                SetRow(title: "Live football on the dashboard",
                       sub: "Whose matches the dashboard’s “Live football” row shows while they are on. Show, hide or move the row in Settings › Dashboard.") {
                    Seg(options: [("main", "Main team"), ("all", "All your teams")],
                        value: Binding(get: { model.store.get("tuner.fbDash")?.string ?? "main" },
                                       set: { model.store.set("tuner.fbDash", .string($0)); model.objectWillChange.send() }))
                }
            }
            SetSection(title: "Your teams")
            SetCard {
                VStack(alignment: .leading, spacing: 10) {
                    Text("Pick as many as you like. On the Football page, choose which one shows; “All live now” shows every one that is playing.")
                        .font(.ag(13)).foregroundStyle(Theme.muted).fixedSize(horizontal: false, vertical: true)
                    ForEach(Football.leagues, id: \.self) { league in
                        Text(league).font(.ag(13, .strong)).foregroundStyle(Theme.muted).padding(.top, 6)
                        FlowLayout(spacing: 8) {
                            ForEach(Football.teams.filter { $0.league == league }) { t in
                                let on = chosen.contains(t.id)
                                Chip(on ? "✓ " + t.name : t.name, on: on) { model.toggleFootballTeam(t.id) }
                            }
                        }
                    }
                }
                .padding(.vertical, 14)
            }
        }
    }
}

// MARK: Downloads

/// Settings › Downloads: where they are kept, and waiting while you watch
struct DownloadsSettingsView: View {
    @EnvironmentObject private var downloads: Downloads
    @State private var pause = Downloads.pauseWhileWatching

    var body: some View {
        SetPane {
            SetCard {
                SetRow(title: "Where downloads are saved",
                       sub: "On this phone, in the Files app under On My iPhone › AG Horizon › Downloads. \(formatBytes(downloads.free)) free.",
                       first: true)
                SetToggle(title: "Pause downloads while I watch",
                          sub: "Most providers allow only one or two connections at a time. Downloads wait while a stream plays and continue afterwards. Downloaded titles don’t count.",
                          isOn: Binding(get: { pause }, set: { pause = $0; Downloads.pauseWhileWatching = $0 }))
            }
        }
    }
}
