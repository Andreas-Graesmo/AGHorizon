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
    /// each followed team's matches in the guide, worked out away from the screen (searching the whole guide for a
    /// team is slow with a big playlist, and it was done while drawing the page: nothing could be pressed meanwhile)
    @Published private(set) var views: [String: TeamMatches] = [:]
    private var key = ""
    private var teams: [Football.Team] = []
    private var job: Task<Void, Never>?
    private let source = Football.Fixtures()

    struct TeamMatches: Sendable {
        var channels: [Item]             // channels named after a match
        var main: [Football.Row]         // the matches (on now and later)
        var replays: [Football.Row]      // replays and shows
        var live: [Football.Row]         // the matches on now, not a replay or a show
    }

    /// cheap: it is worked out each time a page using it is drawn
    static func key(_ model: AppModel) -> String {
        let hidden = model.hiddenCats.map { "\($0.key)=\($0.value.count)" }.sorted().joined(separator: ",")
        return "\(model.list(.live).count)|\(hidden)|\(model.guides.values.map(\.channelCount).reduce(0, +))|\(model.short.count)"
    }

    func refresh(_ model: AppModel) async {
        let k = Self.key(model)
        guard key != k else { return }
        key = k
        let chans = model.shown(.live), guides = model.guides, short = model.short
        let now = AppModel.now
        // each channel's programmes, as AppModel.programmes finds them, looked up off the main thread too
        index = await Task.detached(priority: .userInitiated) { () -> Football.Index in
            var ix = Football.Index()
            for c in chans {
                var p = guides[c.pid]?.programmes(for: c)
                if p == nil, let l = short[c.uid], !l.isEmpty { p = l }
                ix.add(c, p, now: now)
            }
            return ix
        }.value
        recompute()
    }

    /// the teams whose matches are worked out (every team followed)
    func follow(_ list: [Football.Team]) {
        guard list.map(\.id) != teams.map(\.id) else { return }
        teams = list
        recompute()
    }

    /// the teams' matches again: when the guide, a team's fixtures or the time changed
    func recompute() {
        guard let index, !teams.isEmpty else { return }
        let teams = self.teams, fx = self.fx, now = AppModel.now
        job?.cancel()
        job = Task { [weak self] in
            let out = await Task.detached(priority: .userInitiated) { () -> [String: TeamMatches] in
                var out: [String: TeamMatches] = [:]
                for t in teams {
                    let found = Football.search({ Football.matches(t, $0) }, index, now: now)
                    let fixtures = fx[t.id] ?? []
                    let split = Football.splitTeam(Football.group(found.now + found.later), t, fixtures: fixtures, now: now)
                    let live = Football.splitTeam(Football.group(found.now), t, fixtures: fixtures, now: now).main
                        .filter { $0.p.start <= now && $0.p.end > now && $0.isLiveMatch }
                    out[t.id] = TeamMatches(channels: found.channels, main: split.main, replays: split.replays, live: live)
                }
                return out
            }.value
            guard !Task.isCancelled, let self else { return }
            self.views = out
        }
    }

    func loadFixtures(_ t: Football.Team) async {
        if let l = await source.fixtures(t) {
            fx[t.id] = l
            recompute()
        }
    }

    /// Schedule: a league's matches on a day (0 today, 1 tomorrow…), or your teams' ("mine"), sorted by kick-off
    func schedule(_ league: String, day: Int, teams: [Football.Team]) async throws -> [Football.Fixture] {
        let cal = Calendar.current
        let start = cal.date(byAdding: .day, value: day, to: cal.startOfDay(for: Date()))!
        let from = start.timeIntervalSince1970 * 1000, to = cal.date(byAdding: .day, value: 1, to: start)!.timeIntervalSince1970 * 1000
        var all: [Football.Fixture] = []
        if league == "mine" {
            for t in teams {
                if fx[t.id] == nil { await loadFixtures(t) }
                all += (fx[t.id] ?? []).filter { $0.at >= from && $0.at < to }
            }
        } else {
            let f = DateFormatter()
            f.calendar = Calendar(identifier: .gregorian)
            f.locale = Locale(identifier: "en_US_POSIX")
            f.dateFormat = "yyyy-MM-dd"
            all = try await source.day(league: league, date: f.string(from: start))
        }
        var seen = Set<String>()
        return all.filter { seen.insert("\($0.home)|\($0.away)|\($0.at)").inserted }.sorted { $0.at < $1.at }
    }

    /// the channels showing each match (by its place in the list), from the guide
    func scheduleChannels(_ evs: [Football.Fixture]) async -> [Int: [Item]] {
        guard let index else { return [:] }
        let now = AppModel.now
        return await Task.detached(priority: .userInitiated) { Football.scheduleChannels(evs, index, now: now) }.value
    }

    /// these teams' matches on now, one row each (with its team): the match itself, not a replay or a show.
    /// Only puts together what recompute() found: cheap enough to call while drawing.
    func liveRows(_ teams: [Football.Team]) -> [(row: Football.Row, team: Football.Team)] {
        var out: [(row: Football.Row, team: Football.Team)] = []
        for t in teams {
            for m in views[t.id]?.live ?? [] {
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
    @State private var scheduling = false

    /// with no teams: the league last picked in the Schedule, else the Premier League
    private var todayLeague: String {
        let l = model.store.get("tuner.fbSchedLeague")?.string ?? ""
        return l.isEmpty || l == "mine" ? "4328" : l
    }

    private var teams: [Football.Team] { model.footballTeams.compactMap(Football.team) }

    var body: some View {
        List {
            if teams.isEmpty {
                Section {
                    Text("Pick your teams").font(.ag(15, .semibold))
                    Text("Choose the teams you follow, and their matches show here: what’s on now, what’s coming up, and the channels showing them.")
                        .font(.ag(13)).foregroundStyle(Theme.muted)
                    HStack(spacing: 10) {
                        Button { choosing = true } label: { Label("Pick your teams", systemImage: "plus") }.buttonStyle(.agAccent)
                        Button { scheduling = true } label: { Label("Schedule", systemImage: "calendar") }.buttonStyle(.agGhost)
                    }
                    .padding(.vertical, 4)
                }
                .listRowBackground(Theme.panel)
                // so the page is of use from the start: today's matches of a league
                let league = todayLeague
                ScheduleDay(league: league, day: 0,
                            title: "Today · \(Football.scheduleLeagues.first { $0.id == league }?.name ?? "")",
                            empty: "No \(Football.scheduleLeagues.first { $0.id == league }?.name ?? "") matches today.")
            } else {
                Section {
                    Picker("Show", selection: $shown) {
                        ForEach(teams) { Text($0.name).tag($0.id) }
                        Text("All live now").tag("*")
                    }
                    .pickerStyle(.menu)
                    if let t = Football.team(shown) { fixtureLine(t) }
                    HStack(spacing: 10) {
                        Button { scheduling = true } label: { Label("Schedule", systemImage: "calendar") }.buttonStyle(.agGhost)
                        Button { choosing = true } label: { Label("Your teams", systemImage: "person.2") }.buttonStyle(.agGhost)
                    }
                    .padding(.vertical, 4)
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
        .sheet(isPresented: $scheduling) { ScheduleSheet() }
        .onAppear {
            if shown.isEmpty || (shown != "*" && !model.footballTeams.contains(shown)) {
                let last = model.store.get("tuner.fbTeam")?.string ?? ""
                shown = last == "*" || model.footballTeams.contains(last) ? last : (model.footballTeams.first ?? "")
            }
        }
        .onChange(of: shown) { model.store.set("tuner.fbTeam", .string($0)) }
        .task(id: FootballIndex.key(model)) { await football.refresh(model) }
        .task(id: model.footballTeams.joined(separator: ",")) {
            football.follow(teams)
            // what is on now moves on: the matches again every minute while the page is open
            while !Task.isCancelled {
                try? await Task.sleep(nanoseconds: 60_000_000_000)
                football.recompute()
            }
        }
        .task(id: shown) {
            // all live now: every team's fixtures, which tell a live match from a replay
            for t in shown == "*" ? teams : [Football.team(shown)].compactMap({ $0 }) where fx[t.id] == nil {
                await football.loadFixtures(t)
            }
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
                Text(Look.shared.dayTime(at)).foregroundStyle(Theme.muted)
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
        if let v = football.views[t.id] { teamRows(t, v, now: now) }
        else {
            Section { HStack { ProgressView(); Text("Finding \(t.name)’s matches…").foregroundStyle(Theme.muted) } }
            .listRowBackground(Theme.panel)
        }
    }

    @ViewBuilder private func teamRows(_ t: Football.Team, _ v: FootballIndex.TeamMatches, now: Double) -> some View {
        if v.main.isEmpty && v.channels.isEmpty {
            Section { Text("No match of \(t.name) in the TV guide just now.").foregroundStyle(Theme.muted) }
            .listRowBackground(Theme.panel)
        }
        if !v.main.isEmpty {
            Section("Matches") { ForEach(Array(v.main.enumerated()), id: \.offset) { _, r in row(r, now: now) } }
            .listRowBackground(Theme.panel)
        }
        if !v.channels.isEmpty {
            Section("Match channels") {
                ForEach(v.channels, id: \.uid) { ch in
                    Button { player.play(ch, channels: v.channels) } label: { ChannelRow(item: ch) }.buttonStyle(.plain)
                }
            }
            .listRowBackground(Theme.panel)
        }
        if !v.replays.isEmpty {
            Section {
                DisclosureGroup("Replays and shows (\(v.replays.count))", isExpanded: $showReplays) {
                    ForEach(Array(v.replays.enumerated()), id: \.offset) { _, r in row(r, now: now) }
                }
            }
            .listRowBackground(Theme.panel)
        }
    }

    /// your teams' matches on now, together (football.js fbAllLiveHtml): the matches themselves, not replays or shows
    @ViewBuilder private var allLive: some View {
        let now = AppModel.now
        let rows = football.liveRows(teams)
        if football.views.isEmpty {
            Section { HStack { ProgressView(); Text("Finding your teams’ matches…").foregroundStyle(Theme.muted) } }
            .listRowBackground(Theme.panel)
        } else if rows.isEmpty {
            Section { Text("None of your teams is playing right now.").foregroundStyle(Theme.muted) }
            .listRowBackground(Theme.panel)
        } else {
            Section("Live now · " + teams.map(\.name).joined(separator: ", ")) {
                ForEach(Array(rows.enumerated()), id: \.offset) { _, r in row(r.row, now: now) }
            }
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
                    .accessibilityLabel(reminders.has(rem.key) ? "Reminder set" : "Remind me")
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
        return Calendar.current.isDateInToday(d) ? clock(ms) : Look.shared.dayTime(d)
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
    /// the match whose channels are shown (a tap on its card)
    @State private var open: MatchPick?

    struct MatchPick: Identifiable {
        let id = UUID()
        var title: String
        var league: String
        var chs: [Item]
    }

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
            football.follow(model.footballTeams.compactMap(Football.team))
            await football.refresh(model)
        }
        .task(id: teams.map(\.id).joined(separator: ",")) {
            for t in teams where football.fx[t.id] == nil { await football.loadFixtures(t) }
        }
        .sheet(item: $open) { m in MatchChannels(match: m) }
    }

    private func card(_ r: Football.Row, _ team: Football.Team) -> some View {
        let now = AppModel.now
        let title = r.fx.map { "\($0.home) – \($0.away)" } ?? r.p.title
        let mins = Int((now - (r.fx?.at ?? r.p.start)) / 60_000)
        let league = r.fx?.league ?? team.name
        // a tap: the channels showing it, to pick one (one channel: it plays at once)
        return Button {
            if r.chs.count == 1, let ch = r.chs.first { player.play(ch, channels: r.chs) }
            else { open = MatchPick(title: title, league: league, chs: r.chs) }
        } label: {
            VStack(alignment: .leading, spacing: 6) {
                HStack(spacing: 6) {
                    Circle().fill(Color.red).frame(width: 7, height: 7)
                    Text(mins > 0 ? "Live · \(mins)′" : "Live").font(.ag(12, .semibold)).foregroundStyle(Theme.red)
                }
                Text(title).font(.ag(14, .semibold)).foregroundStyle(Theme.text).lineLimit(2).multilineTextAlignment(.leading)
                Text(league).font(.ag(12)).foregroundStyle(Theme.muted).lineLimit(1)
                ProgressLine(fraction: (now - r.p.start) / max(1, r.p.end - r.p.start))
                HStack(spacing: 5) {
                    Image(systemName: r.chs.count == 1 ? "play.fill" : "tv")
                    Text(r.chs.count == 1 ? r.chs[0].name : "\(r.chs.count) channels").lineLimit(1)
                    Spacer(minLength: 0)
                    if r.chs.count > 1 { Image(systemName: "chevron.right").font(.ag(11, .semibold)) }
                }
                .font(.ag(12.5, .semibold)).foregroundStyle(Theme.accent).padding(.top, 2)
            }
            .padding(12)
            .frame(width: 250, alignment: .leading)
            .background(Theme.panel, in: RoundedRectangle(cornerRadius: 12))
            .contentShape(RoundedRectangle(cornerRadius: 12))
        }
        .buttonStyle(.plain)
    }
}

/// A live match's channels (its card on the dashboard): a tap plays one, the rest of them a swipe away in the player
struct MatchChannels: View {
    @EnvironmentObject private var player: PlayerController
    @Environment(\.dismiss) private var dismiss
    var match: LiveFootballRow.MatchPick

    var body: some View {
        NavigationStack {
            List(match.chs, id: \.uid) { ch in
                Button {
                    player.play(ch, channels: match.chs)
                    dismiss()
                } label: {
                    HStack(spacing: 12) {
                        LogoBox(url: ch.logo, name: ch.name, size: 38)
                        Text(ch.name).font(.ag(15, .semibold)).foregroundStyle(Theme.text).lineLimit(2)
                        Spacer(minLength: 0)
                        Image(systemName: "play.fill").foregroundStyle(Theme.accent)
                    }
                }
                .listRowBackground(Theme.panel)
            }
            .scrollContentBackground(.hidden)
            .background(Theme.bg)
            .navigationTitle(match.title)
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .principal) {
                    VStack(spacing: 1) {
                        Text(match.title).font(.ag(15, .bold)).lineLimit(1)
                        Text("\(match.league) · \(match.chs.count) channels").font(.ag(11.5)).foregroundStyle(Theme.muted)
                    }
                }
                ToolbarItem(placement: .confirmationAction) { Button("Done") { dismiss() } }
            }
        }
        .presentationDetents([.medium, .large])
    }
}

/// Schedule (football.js fbSchedDialog): a league's matches, or your teams', today and the next 6 days, from
/// TheSportsDB; those the TV guide has get their channels, to watch from here
struct ScheduleSheet: View {
    @EnvironmentObject private var model: AppModel
    @Environment(\.dismiss) private var dismiss
    @State private var league = ""
    @State private var day = 0

    var body: some View {
        NavigationStack {
            List {
                Section {
                    Picker("League", selection: Binding(get: { league }, set: {
                        league = $0
                        model.store.set("tuner.fbSchedLeague", .string($0))
                    })) {
                        ForEach(Football.scheduleLeagues.indices, id: \.self) { i in
                            Text(Football.scheduleLeagues[i].name).tag(Football.scheduleLeagues[i].id)
                        }
                    }
                    .pickerStyle(.menu)
                    ScrollView(.horizontal, showsIndicators: false) {
                        HStack(spacing: 8) {
                            ForEach(0..<7, id: \.self) { n in Chip(dayName(n), on: n == day) { day = n } }
                        }
                        .padding(.vertical, 2)
                    }
                }
                .listRowBackground(Theme.panel)
                if !league.isEmpty {
                    ScheduleDay(league: league, day: day, title: "", withLeague: league == "mine",
                                empty: league == "mine"
                                    ? (model.footballTeams.isEmpty ? "Pick your teams in Settings › Football." : "None of your teams plays that day.")
                                    : "No matches that day.")
                    .id("\(league)|\(day)")
                }
            }
            .agForm()
            .navigationTitle("Schedule")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .confirmationAction) { Button("Done") { dismiss() } } }
            .onAppear {
                guard league.isEmpty else { return }
                let l = model.store.get("tuner.fbSchedLeague")?.string ?? ""
                league = Football.scheduleLeagues.contains { $0.id == l } ? l : (model.footballTeams.isEmpty ? "4328" : "mine")
            }
        }
    }

    private func dayName(_ n: Int) -> String {
        if n == 0 { return "Today" }
        if n == 1 { return "Tomorrow" }
        let d = Calendar.current.date(byAdding: .day, value: n, to: Date())!
        return d.formatted(.dateTime.weekday(.abbreviated).day().month(.abbreviated))
    }
}

/// one day of a league's matches: kick-off (or LIVE), the teams and the score, a reminder for one not started, and
/// the channels showing it
struct ScheduleDay: View {
    var league: String
    var day: Int
    var title: String
    var withLeague = false
    var empty: String
    @EnvironmentObject private var model: AppModel
    @EnvironmentObject private var player: PlayerController
    @EnvironmentObject private var reminders: Reminders
    @EnvironmentObject private var football: FootballIndex
    @State private var evs: [Football.Fixture]?
    @State private var chans: [Int: [Item]] = [:]
    @State private var note = "Loading the schedule…"

    var body: some View {
        Section {
            if let evs, !evs.isEmpty {
                ForEach(Array(evs.enumerated()), id: \.offset) { i, ev in row(ev, chs: chans[i] ?? []) }
            } else {
                Text(evs == nil ? note : empty).foregroundStyle(Theme.muted)
            }
        } header: {
            if !title.isEmpty { Text(title) }
        }
        .listRowBackground(Theme.panel)
        .task(id: "\(league)|\(day)") { await load() }
    }

    private func load() async {
        let teams = model.footballTeams.compactMap(Football.team)
        while !Task.isCancelled {
            do {
                let list = try await football.schedule(league, day: day, teams: teams)
                evs = list
                await football.refresh(model)   // the guide, made ready to search
                chans = await football.scheduleChannels(list)
                return
            } catch is Football.Busy {
                // TheSportsDB's free key: too many requests this minute. Asked again in a while.
                note = "TheSportsDB is busy right now. Trying again in a moment…"
                try? await Task.sleep(nanoseconds: 20_000_000_000)
            } catch {
                note = "The schedule could not be loaded (\(error.localizedDescription))."
                return
            }
        }
    }

    private func row(_ ev: Football.Fixture, chs: [Item]) -> some View {
        let now = AppModel.now
        let live = ev.score.isEmpty && ev.at <= now && now < ev.at + 2 * 3_600_000
        let rem = reminders.match(home: ev.home, away: ev.away, at: ev.at, channel: chs.first)
        return VStack(alignment: .leading, spacing: 8) {
            HStack(alignment: .firstTextBaseline, spacing: 10) {
                if live {
                    HStack(spacing: 5) { Circle().fill(Theme.red).frame(width: 7, height: 7); Text("LIVE").font(.ag(12, .bold)).foregroundStyle(Theme.red) }
                } else {
                    Text(Look.shared.time(Date(timeIntervalSince1970: ev.at / 1000))).font(.ag(13, .bold)).monospacedDigit()
                }
                VStack(alignment: .leading, spacing: 2) {
                    HStack(spacing: 8) {
                        Text("\(ev.home) – \(ev.away)").font(.ag(14, .semibold))
                        if !ev.score.isEmpty { Text(ev.score).font(.ag(13, .bold)).monospacedDigit().foregroundStyle(Theme.accent) }
                    }
                    if withLeague && !ev.league.isEmpty { Text(ev.league).font(.ag(12)).foregroundStyle(Theme.muted) }
                }
                Spacer(minLength: 4)
                if ev.at > now && ev.score.isEmpty {
                    Button { _ = reminders.toggle(rem) } label: {
                        Image(systemName: reminders.has(rem.key) ? "bell.fill" : "bell")
                            .foregroundStyle(reminders.has(rem.key) ? Theme.accent : Theme.muted)
                    }
                    .buttonStyle(.borderless)
                    .accessibilityLabel(reminders.has(rem.key) ? "Reminder set" : "Remind me")
                }
            }
            if !chs.isEmpty {
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 8) {
                        ForEach(chs.prefix(4), id: \.uid) { ch in
                            Chip(ch.name, on: false) { player.play(ch, channels: chs) }
                        }
                        if chs.count > 4 { Text("+\(chs.count - 4)").font(.ag(12)).foregroundStyle(Theme.muted) }
                    }
                }
            }
        }
        .padding(.vertical, 4)
    }
}
