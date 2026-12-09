import AGHorizonKit
import SwiftUI

/// Football (football.js): your teams' matches in the TV guide and among the channels – what is on now, what is
/// coming, and apart the replays and shows – with their real fixtures from TheSportsDB, and all live football now.
/// The guide and the channel names made ready to search for football (built again when they change), and each
/// team's fixtures: for the Football page and Home's "Live football"
@MainActor
final class FootballIndex: ObservableObject {
    @Published private(set) var index: Football.Index?
    @Published private(set) var fx: [String: [Football.Fixture]] = [:]
    private var key = ""
    private let source = Football.Fixtures()

    static func key(_ model: AppModel) -> String {
        "\(model.shown(.live).count)|\(model.guides.values.map(\.channelCount).reduce(0, +))|\(model.short.count)"
    }

    func refresh(_ model: AppModel) async {
        let k = Self.key(model)
        guard key != k else { return }
        key = k
        let chans = model.shown(.live)
        let progs = chans.map { model.programmes($0) }
        let now = AppModel.now
        index = await Task.detached(priority: .userInitiated) { () -> Football.Index in
            var ix = Football.Index()
            for (c, p) in zip(chans, progs) { ix.add(c, p, now: now) }
            return ix
        }.value
    }

    func loadFixtures(_ t: Football.Team) async {
        if let l = await source.fixtures(t) { fx[t.id] = l }
    }

    /// these teams' matches on now, one row each (with its team): the match itself, not a replay or a show
    func liveRows(_ teams: [Football.Team]) -> [(row: Football.Row, team: Football.Team)] {
        guard let index else { return [] }
        let now = AppModel.now
        var out: [(row: Football.Row, team: Football.Team)] = []
        for t in teams {
            let r = Football.search({ Football.matches(t, $0) }, index, now: now)
            let live = Football.splitTeam(Football.group(r.now), t, fixtures: fx[t.id] ?? [], now: now).main
                .filter { $0.p.start <= now && $0.p.end > now && $0.isLiveMatch }
            for m in live {
                let uids = Set(m.chs.map(\.uid))
                let shown = out.contains { (o: (row: Football.Row, team: Football.Team)) -> Bool in
                    o.row.p == m.p || o.row.chs.contains { uids.contains($0.uid) }
                }
                if !shown { out.append((m, t)) }
            }
        }
        return out
    }
}

struct FootballView: View {
    /// the More tab's page: the web app's top bar, the title in the page
    var root = false
    @EnvironmentObject private var model: AppModel
    @EnvironmentObject private var player: PlayerController
    @EnvironmentObject private var reminders: Reminders
    @EnvironmentObject private var football: FootballIndex

    @State private var shown = ""                 // a team's id, or "*" for all live now
    private var index: Football.Index? { football.index }
    private var fx: [String: [Football.Fixture]] { football.fx }
    @State private var choosing = false
    @State private var showReplays = false

    private var teams: [Football.Team] { model.footballTeams.compactMap(Football.team) }

    var body: some View {
        List {
            if teams.isEmpty {
                Section {
                    Text("Pick the teams you follow: their matches are found in the TV guide and among your channels.")
                        .foregroundStyle(Theme.muted)
                    Button { choosing = true } label: { Label("Pick teams", systemImage: "plus") }
                }
                .listRowBackground(Theme.panel)
            } else {
                Section {
                    Picker("Show", selection: $shown) {
                        ForEach(teams) { Text($0.name).tag($0.id) }
                        Text("All live now").tag("*")
                    }
                    .pickerStyle(.menu)
                    if let t = Football.team(shown) { fixtureLine(t) }
                }
                .listRowBackground(Theme.panel)
                if index == nil {
                    Section { HStack { ProgressView(); Text("Looking through the TV guide…").foregroundStyle(Theme.muted) } }
                    .listRowBackground(Theme.panel)
                } else if shown == "*" {
                    allLive
                } else if let t = Football.team(shown) {
                    teamRows(t)
                }
            }
        }
        .agForm()
        .agTitle("Football", root: root)
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .navigationBarTrailing) {
                Button { choosing = true } label: { Image(systemName: "person.2.badge.gearshape") }.accessibilityLabel("Teams")
            }
        }
        .sheet(isPresented: $choosing) { TeamPicker() }
        .onAppear {
            if shown.isEmpty || (shown != "*" && !model.footballTeams.contains(shown)) {
                let last = model.store.get("tuner.fbTeam")?.string ?? ""
                shown = last == "*" || model.footballTeams.contains(last) ? last : (model.footballTeams.first ?? "")
            }
        }
        .onChange(of: shown) { model.store.set("tuner.fbTeam", .string($0)) }
        .task(id: FootballIndex.key(model)) { await football.refresh(model) }
        .task(id: shown) {
            guard let t = Football.team(shown), fx[t.id] == nil else { return }
            await football.loadFixtures(t)
        }
    }

    @ViewBuilder private func fixtureLine(_ t: Football.Team) -> some View {
        let nl = Football.nextLast(fx[t.id] ?? [], now: AppModel.now)
        if let n = nl.next {
            let at = Date(timeIntervalSince1970: n.at / 1000)
            HStack {
                Text(n.at <= AppModel.now ? "Now" : "Next").bold()
                Text("\(n.home) – \(n.away)")
                Spacer()
                Text(at.formatted(.dateTime.weekday(.abbreviated).hour().minute())).foregroundStyle(Theme.muted)
            }
            .font(.ag(13))
        }
        if let l = nl.last {
            HStack {
                Text("Last").bold()
                Text("\(l.home) – \(l.away)")
                Spacer()
                Text(l.score).bold().monospacedDigit()
            }
            .font(.ag(13))
        }
    }

    @ViewBuilder private func teamRows(_ t: Football.Team) -> some View {
        let now = AppModel.now
        let found = Football.search({ Football.matches(t, $0) }, index!, now: now)
        let split = Football.splitTeam(Football.group(found.now + found.later), t, fixtures: fx[t.id] ?? [], now: now)
        if split.main.isEmpty && found.channels.isEmpty {
            Section { Text("No match of \(t.name) in the TV guide just now.").foregroundStyle(Theme.muted) }
            .listRowBackground(Theme.panel)
        }
        if !split.main.isEmpty {
            Section("Matches") { ForEach(Array(split.main.enumerated()), id: \.offset) { _, r in row(r, now: now) } }
            .listRowBackground(Theme.panel)
        }
        if !found.channels.isEmpty {
            Section("Match channels") {
                ForEach(found.channels, id: \.uid) { ch in
                    Button { player.play(ch, channels: found.channels) } label: { ChannelRow(item: ch) }.buttonStyle(.plain)
                }
            }
            .listRowBackground(Theme.panel)
        }
        if !split.replays.isEmpty {
            Section {
                DisclosureGroup("Replays and shows (\(split.replays.count))", isExpanded: $showReplays) {
                    ForEach(Array(split.replays.enumerated()), id: \.offset) { _, r in row(r, now: now) }
                }
            }
            .listRowBackground(Theme.panel)
        }
    }

    @ViewBuilder private var allLive: some View {
        let now = AppModel.now
        let found = Football.search({ $0.isMatch }, index!, now: now)
        let rows = Football.splitReplays(Football.group(found.now)).main.filter(\.isLiveMatch)
        if rows.isEmpty {
            Section { Text("No live football in the TV guide just now.").foregroundStyle(Theme.muted) }
            .listRowBackground(Theme.panel)
        } else {
            Section("On now") { ForEach(Array(rows.enumerated()), id: \.offset) { _, r in row(r, now: now) } }
            .listRowBackground(Theme.panel)
        }
    }

    private func row(_ r: Football.Row, now: Double) -> some View {
        let live = r.p.start <= now && now < r.p.end
        let title = r.fx.map { "\($0.home) – \($0.away)" } ?? r.p.title
        let rem = r.chs.first.map { reminders.programme($0, r.p) }
        return VStack(alignment: .leading, spacing: 6) {
            HStack(alignment: .firstTextBaseline) {
                Text(live ? "Now" : when(r.p.start)).font(.ag(12, .semibold))
                    .foregroundStyle(live ? Theme.accent : Theme.muted)
                if r.tag == "replay" { tag("Replay") } else if r.tag == "show" { tag("Show") } else if live { tag("Live") }
                Spacer()
                if !live, let rem {
                    Button { reminders.toggle(rem) } label: {
                        Image(systemName: reminders.has(rem.key) ? "bell.fill" : "bell")
                    }
                    .buttonStyle(.borderless)
                }
            }
            Text(title).font(.ag(14, .semibold))
            if let league = r.fx?.league, !league.isEmpty { Text(league).font(.ag(12)).foregroundStyle(Theme.muted) }
            ScrollView(.horizontal, showsIndicators: false) {
                HStack {
                    ForEach(r.chs, id: \.uid) { ch in
                        Button(ch.name) { player.play(ch, channels: r.chs) }
                            .font(.ag(12)).buttonStyle(.bordered).disabled(!live)
                    }
                }
            }
        }
        .padding(.vertical, 2)
    }

    private func tag(_ s: String) -> some View {
        Text(s).font(.ag(11, .bold)).padding(.horizontal, 5).padding(.vertical, 1)
            .background(Color.white.opacity(0.12), in: RoundedRectangle(cornerRadius: 4))
    }

    private func when(_ ms: Double) -> String {
        let d = Date(timeIntervalSince1970: ms / 1000)
        return Calendar.current.isDateInToday(d) ? clock(ms) : d.formatted(.dateTime.weekday(.abbreviated).hour().minute())
    }
}

/// the teams you follow: search, or by league
struct TeamPicker: View {
    @EnvironmentObject private var model: AppModel
    @Environment(\.dismiss) private var dismiss
    @State private var query = ""

    var body: some View {
        NavigationStack {
            List {
                if query.isEmpty {
                    ForEach(Football.leagues, id: \.self) { l in
                        Section(l) { ForEach(Football.teams.filter { $0.league == l }) { toggle($0) } }
                        .listRowBackground(Theme.panel)
                    }
                } else {
                    ForEach(Football.findTeams(query)) { toggle($0) }
                }
            }
            .agForm()
            .safeAreaInset(edge: .bottom) { homeChoice }
            .searchable(text: $query, placement: .navigationBarDrawer(displayMode: .always), prompt: "Find a team")
            .navigationTitle("Your teams")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .confirmationAction) { Button("Done") { dismiss() } } }
        }
    }

    /// whose matches Home's "Live football" shows while they are on
    @ViewBuilder private var homeChoice: some View {
        let teams = model.footballTeams.compactMap(Football.team)
        if !teams.isEmpty {
            VStack(alignment: .leading, spacing: 6) {
                Text("Live football on Home").font(.ag(13, .semibold))
                Picker("", selection: Binding(get: { model.store.get("tuner.fbDash")?.string ?? "main" },
                                              set: { model.store.set("tuner.fbDash", .string($0)); model.objectWillChange.send() })) {
                    Text("Main team").tag("main")
                    Text("All your teams").tag("all")
                }
                .pickerStyle(.segmented)
                if (model.store.get("tuner.fbDash")?.string ?? "main") == "main" {
                    Picker("Main team", selection: Binding(get: { model.footballMain?.id ?? "" },
                                                           set: { model.store.set("tuner.fbMain", .string($0)); model.objectWillChange.send() })) {
                        ForEach(teams) { Text($0.name).tag($0.id) }
                    }
                    .pickerStyle(.menu)
                }
            }
            .padding()
            .background(.bar)
        }
    }

    private func toggle(_ t: Football.Team) -> some View {
        Button { model.toggleFootballTeam(t.id) } label: {
            HStack {
                Text(t.name)
                Spacer()
                if model.footballTeams.contains(t.id) { Image(systemName: "checkmark").foregroundStyle(Theme.accent) }
            }
        }
        .foregroundStyle(Theme.text)
    }
}

extension AppModel {
    /// the team the Football page opens on, and Home's "Live football" follows (unless all teams)
    var footballMain: Football.Team? {
        let teams = footballTeams.compactMap(Football.team)
        return teams.first { $0.id == store.get("tuner.fbMain")?.string } ?? teams.first
    }

    /// whose live matches Home shows
    var footballHomeTeams: [Football.Team] {
        (store.get("tuner.fbDash")?.string ?? "main") == "all" ? footballTeams.compactMap(Football.team) : [footballMain].compactMap { $0 }
    }
}

/// Home's "Live football": a card per match on now, with a button per channel showing it
struct LiveFootballRow: View {
    @EnvironmentObject private var model: AppModel
    @EnvironmentObject private var player: PlayerController
    @EnvironmentObject private var football: FootballIndex

    var body: some View {
        let teams = model.footballHomeTeams
        let rows = football.liveRows(teams)
        Group {
            if !rows.isEmpty {
                VStack(alignment: .leading, spacing: 8) {
                    Text("Live football").font(.ag(18, .bold)).padding(.horizontal)
                    ScrollView(.horizontal, showsIndicators: false) {
                        LazyHStack(alignment: .top, spacing: 12) {
                            ForEach(Array(rows.enumerated()), id: \.offset) { _, m in card(m.row, m.team) }
                        }
                        .padding(.horizontal)
                    }
                }
            }
        }
        .task(id: FootballIndex.key(model)) {
            guard !teams.isEmpty else { return }
            await football.refresh(model)
        }
        .task(id: teams.map(\.id).joined(separator: ",")) {
            for t in teams where football.fx[t.id] == nil { await football.loadFixtures(t) }
        }
    }

    private func card(_ r: Football.Row, _ team: Football.Team) -> some View {
        let now = AppModel.now
        let title = r.fx.map { "\($0.home) – \($0.away)" } ?? r.p.title
        let mins = Int((now - (r.fx?.at ?? r.p.start)) / 60_000)
        return VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 6) {
                Circle().fill(Color.red).frame(width: 7, height: 7)
                Text(mins > 0 ? "Live · \(mins)′" : "Live").font(.ag(12, .semibold)).foregroundStyle(Theme.red)
            }
            Text(title).font(.ag(14, .semibold)).lineLimit(2)
            Text(r.fx?.league ?? team.name).font(.ag(12)).foregroundStyle(Theme.muted).lineLimit(1)
            ProgressLine(fraction: (now - r.p.start) / max(1, r.p.end - r.p.start))
            ScrollView(.horizontal, showsIndicators: false) {
                HStack {
                    ForEach(r.chs, id: \.uid) { ch in
                        Button(ch.name) { player.play(ch, channels: r.chs) }.font(.ag(12)).buttonStyle(.bordered)
                    }
                }
            }
        }
        .padding(12)
        .frame(width: 250, alignment: .leading)
        .background(Theme.panel, in: RoundedRectangle(cornerRadius: 12))
    }
}
