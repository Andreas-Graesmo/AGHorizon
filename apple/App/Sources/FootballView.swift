import AGHorizonKit
import SwiftUI

/// Football (football.js): your teams' matches in the TV guide and among the channels – what is on now, what is
/// coming, and apart the replays and shows – with their real fixtures from TheSportsDB, and all live football now.
struct FootballView: View {
    @EnvironmentObject private var model: AppModel
    @EnvironmentObject private var player: PlayerController
    @EnvironmentObject private var reminders: Reminders

    static let fixtures = Football.Fixtures()

    @State private var index: Football.Index?
    @State private var indexKey = ""
    @State private var shown = ""                 // a team's id, or "*" for all live now
    @State private var fx: [String: [Football.Fixture]] = [:]
    @State private var choosing = false
    @State private var showReplays = false

    private var teams: [Football.Team] { model.footballTeams.compactMap(Football.team) }

    var body: some View {
        List {
            if teams.isEmpty {
                Section {
                    Text("Pick the teams you follow: their matches are found in the TV guide and among your channels.")
                        .foregroundStyle(.secondary)
                    Button { choosing = true } label: { Label("Pick teams", systemImage: "plus") }
                }
            } else {
                Section {
                    Picker("Show", selection: $shown) {
                        ForEach(teams) { Text($0.name).tag($0.id) }
                        Text("All live now").tag("*")
                    }
                    .pickerStyle(.menu)
                    if let t = Football.team(shown) { fixtureLine(t) }
                }
                if index == nil {
                    Section { HStack { ProgressView(); Text("Looking through the TV guide…").foregroundStyle(.secondary) } }
                } else if shown == "*" {
                    allLive
                } else if let t = Football.team(shown) {
                    teamRows(t)
                }
            }
        }
        .navigationTitle("Football")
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
        .task(id: guideKey) { await build() }
        .task(id: shown) {
            guard let t = Football.team(shown), fx[t.id] == nil else { return }
            if let l = await Self.fixtures.fixtures(t) { fx[t.id] = l }
        }
    }

    /// the index is made again when the channels or the guides change
    private var guideKey: String {
        "\(model.shown(.live).count)|\(model.guides.values.map(\.channelCount).reduce(0, +))|\(model.short.count)"
    }

    private func build() async {
        guard indexKey != guideKey else { return }
        let chans = model.shown(.live)
        let progs = chans.map { model.programmes($0) }
        let now = AppModel.now
        let ix = await Task.detached(priority: .userInitiated) { () -> Football.Index in
            var ix = Football.Index()
            for (c, p) in zip(chans, progs) { ix.add(c, p, now: now) }
            return ix
        }.value
        index = ix
        indexKey = guideKey
    }

    @ViewBuilder private func fixtureLine(_ t: Football.Team) -> some View {
        let nl = Football.nextLast(fx[t.id] ?? [], now: AppModel.now)
        if let n = nl.next {
            let at = Date(timeIntervalSince1970: n.at / 1000)
            HStack {
                Text(n.at <= AppModel.now ? "Now" : "Next").bold()
                Text("\(n.home) – \(n.away)")
                Spacer()
                Text(at.formatted(.dateTime.weekday(.abbreviated).hour().minute())).foregroundStyle(.secondary)
            }
            .font(.footnote)
        }
        if let l = nl.last {
            HStack {
                Text("Last").bold()
                Text("\(l.home) – \(l.away)")
                Spacer()
                Text(l.score).bold().monospacedDigit()
            }
            .font(.footnote)
        }
    }

    @ViewBuilder private func teamRows(_ t: Football.Team) -> some View {
        let now = AppModel.now
        let found = Football.search({ Football.matches(t, $0) }, index!, now: now)
        let split = Football.splitTeam(Football.group(found.now + found.later), t, fixtures: fx[t.id] ?? [], now: now)
        if split.main.isEmpty && found.channels.isEmpty {
            Section { Text("No match of \(t.name) in the TV guide just now.").foregroundStyle(.secondary) }
        }
        if !split.main.isEmpty {
            Section("Matches") { ForEach(Array(split.main.enumerated()), id: \.offset) { _, r in row(r, now: now) } }
        }
        if !found.channels.isEmpty {
            Section("Match channels") {
                ForEach(found.channels, id: \.uid) { ch in
                    Button { player.play(ch, channels: found.channels) } label: { ChannelRow(item: ch) }.buttonStyle(.plain)
                }
            }
        }
        if !split.replays.isEmpty {
            Section {
                DisclosureGroup("Replays and shows (\(split.replays.count))", isExpanded: $showReplays) {
                    ForEach(Array(split.replays.enumerated()), id: \.offset) { _, r in row(r, now: now) }
                }
            }
        }
    }

    @ViewBuilder private var allLive: some View {
        let now = AppModel.now
        let found = Football.search({ $0.isMatch }, index!, now: now)
        let rows = Football.splitReplays(Football.group(found.now)).main.filter(\.isLiveMatch)
        if rows.isEmpty {
            Section { Text("No live football in the TV guide just now.").foregroundStyle(.secondary) }
        } else {
            Section("On now") { ForEach(Array(rows.enumerated()), id: \.offset) { _, r in row(r, now: now) } }
        }
    }

    private func row(_ r: Football.Row, now: Double) -> some View {
        let live = r.p.start <= now && now < r.p.end
        let title = r.fx.map { "\($0.home) – \($0.away)" } ?? r.p.title
        let rem = r.chs.first.map { reminders.programme($0, r.p) }
        return VStack(alignment: .leading, spacing: 6) {
            HStack(alignment: .firstTextBaseline) {
                Text(live ? "Now" : when(r.p.start)).font(.caption.weight(.semibold))
                    .foregroundStyle(live ? Theme.accent : Color.secondary)
                if r.tag == "replay" { tag("Replay") } else if r.tag == "show" { tag("Show") } else if live { tag("Live") }
                Spacer()
                if !live, let rem {
                    Button { reminders.toggle(rem) } label: {
                        Image(systemName: reminders.has(rem.key) ? "bell.fill" : "bell")
                    }
                    .buttonStyle(.borderless)
                }
            }
            Text(title).font(.subheadline.weight(.semibold))
            if let league = r.fx?.league, !league.isEmpty { Text(league).font(.caption).foregroundStyle(.secondary) }
            ScrollView(.horizontal, showsIndicators: false) {
                HStack {
                    ForEach(r.chs, id: \.uid) { ch in
                        Button(ch.name) { player.play(ch, channels: r.chs) }
                            .font(.caption).buttonStyle(.bordered).disabled(!live)
                    }
                }
            }
        }
        .padding(.vertical, 2)
    }

    private func tag(_ s: String) -> some View {
        Text(s).font(.caption2.bold()).padding(.horizontal, 5).padding(.vertical, 1)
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
                    }
                } else {
                    ForEach(Football.findTeams(query)) { toggle($0) }
                }
            }
            .searchable(text: $query, placement: .navigationBarDrawer(displayMode: .always), prompt: "Find a team")
            .navigationTitle("Your teams")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .confirmationAction) { Button("Done") { dismiss() } } }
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
        .foregroundStyle(Color.primary)
    }
}
