import Foundation

/// Football (football-core.js): the teams, and finding their matches in the TV guide and in channel names. Each team
/// has the names it goes by. Some are words that also mean other things ("brann", "arsenal", "norway", the three-letter
/// codes): those only count when the text is about football too. "not" lists names that contain a team's name but are
/// another team ("man city" for Manchester United's "man").
public enum Football {
    public struct Team: Hashable, @unchecked Sendable, Identifiable {
        public let id: String
        public let name: String
        public let league: String
        public let names: [String]
        public let weak: [String]
        public let codes: [String]
        public let not: [String]
        let notPad: [String]
        let weakPad: [(String, String, String)]
        let namesPad: [String]
        let codeRe: NSRegularExpression?

        init(_ id: String, _ name: String, _ league: String, _ names: [String], _ weak: [String], _ codes: [String], _ not: [String]) {
            self.id = id
            self.name = name
            self.league = league
            self.names = names
            self.weak = weak
            self.codes = codes
            self.not = not
            notPad = not.map { " \($0) " }
            weakPad = weak.map { (" \($0) ", " \($0) vs ", " vs \($0) ") }
            namesPad = names.map { " \($0) " }
            let c = codes.joined(separator: "|")
            codeRe = codes.isEmpty ? nil : try? NSRegularExpression(pattern:
                "(^|[^A-Za-z0-9])((\(c))\\s*(v|vs\\.?|-|–|@)\\s*[A-Z0-9]{2,3}|[A-Z0-9]{2,3}\\s*(v|vs\\.?|-|–|@)\\s*(\(c)))(?![A-Za-z0-9])")
        }

        public static func == (a: Team, b: Team) -> Bool { a.id == b.id }
        public func hash(into h: inout Hasher) { h.combine(id) }
    }

    public static let leagues = ["England", "Norway", "Spain", "Italy", "Germany", "France", "National teams"]

    public static func team(_ id: String) -> Team? { teams.first { $0.id == id } }

    // MARK: texts

    /// lower case, no accents, Norwegian letters spelt out, everything but letters and digits a space: "Bodø/Glimt" -> "bodo glimt"
    public static func norm(_ s: String) -> String {
        var t = s.lowercased().replacingOccurrences(of: "ø", with: "o").replacingOccurrences(of: "æ", with: "ae")
            .replacingOccurrences(of: "å", with: "a").replacingOccurrences(of: "ß", with: "ss")
        t = String(String.UnicodeScalarView(t.decomposedStringWithCanonicalMapping.unicodeScalars.filter { !(0x300...0x36F).contains($0.value) }))
        t = t.replacingOccurrences(of: "&", with: " and ")
        var out = String.UnicodeScalarView()
        var space = false
        for u in t.unicodeScalars {
            switch u.properties.generalCategory {
            case .uppercaseLetter, .lowercaseLetter, .titlecaseLetter, .modifierLetter, .otherLetter, .decimalNumber, .letterNumber, .otherNumber:
                if space && !out.isEmpty { out.append(" ") }
                space = false
                out.append(u)
            default:
                space = true
            }
        }
        return String(out)
    }

    private static func re(_ p: String, _ o: NSRegularExpression.Options = []) -> NSRegularExpression { try! NSRegularExpression(pattern: p, options: o) }
    private static func test(_ r: NSRegularExpression, _ s: String) -> Bool { r.firstMatch(in: s, range: NSRange(s.startIndex..., in: s)) != nil }

    /// the text is about football: a competition, or the word itself
    static let context = re(#" (fotball|football|soccer|fc|premier league|epl|eliteserien|obos ligaen|la ?liga|serie a|bundesliga|ligue 1|champions league|ucl|europa league|conference league|fa cup|carabao cup|league cup|efl|nm cup|norgesmesterskapet|landskamp|vm|em|world cup|euro \d{4}|nations league|kvalik|qualifier|qualifiers|derby|matchday|kampdag) "#)
    /// another sport: a word that also means other things doesn't count there, even in a pairing
    static let otherSport = re(#" (nba|wnba|nfl|nhl|mlb|ncaa|basketball|basket|basketbol|ice hockey|hockey|ishockey|baseball|american football|super bowl|rugby|cricket|ipl|tennis|golf|handball|håndball|handboll|volleyball|darts|snooker|motogp|formula 1|f1|nascar|ufc|boxing|boksing|celtics|lakers|knicks|raptors|mavericks|grizzlies|pelicans|nuggets|clippers|76ers|bucks|cavaliers|pistons|pacers|timberwolves|trail blazers) "#)
    static let liveWords = re(#" (live|direkte|pre season|preseason|friendly|friendlies|treningskamp|privatkamp|tour) "#)
    static let replayWords = re(#" (classic|classics|replay|re live|relive|rewind|highlights|full match|archive|delayed|repeat|reprise|repris|opptak|19\d\d) "#)
    static let saysReplay = re(#" (lfc tv|lfctv|mutv|club tv|chelsea tv|barca tv|real madrid tv|bvb tv|inter tv|milan tv|juventus tv|replay|replays|re run|rerun|repeat|repeated|classic|classics|re live|relive|rewind|highlights|extended highlights|full match|match of the day|goals|delayed|archive|reprise|repris|opptak|sammendrag|hoydepunkter|hoydepunktene|hele kampen|snimak|snimka|snimke|snimci|repriza|reprize|sazetak) "#)
    static let saysLive = re(#" (live|direkte|live coverage|kick off|kickoff) "#)
    static let markedReplay = re(#"\((r|rpt|repeat|repris)\)"#, .caseInsensitive)
    static let markedLive = re(#"\((l|live)\)"#, .caseInsensitive)
    static let versus = re(#"\s+(v|vs\.?|mot|x|-|–|—|@)\s+"#, .caseInsensitive)

    /// a text made ready to search once: raw as it was, t lower case with " vs " between the names of a match
    public struct Doc: Sendable {
        public let raw: String
        public let t: String
        public init(_ raw: String) {
            self.raw = raw
            let v = Football.versus.stringByReplacingMatches(in: raw, range: NSRange(raw.startIndex..., in: raw), withTemplate: " vs ")
            t = " \(Football.norm(v)) "
        }
        public var isMatch: Bool { t.contains(" vs ") }
        /// on a team's own channel a match counts when it says it is live and not that it is a replay
        var liveMatch: Bool { isMatch && Football.test(Football.liveWords, t) && !Football.test(Football.replayWords, t) }
    }

    /// is the text (a programme's title and description, or a channel's name) about this team?
    public static func matches(_ team: Team, _ doc: Doc) -> Bool {
        var t = doc.t
        for n in team.notPad where t.contains(n) { t = t.replacingOccurrences(of: n, with: " · ") }
        for n in team.namesPad where t.contains(n) { return true }
        for (w, a, b) in team.weakPad where t.contains(w) && (t.contains(a) || t.contains(b) || test(context, t)) && !test(otherSport, t) {
            return true
        }
        guard let r = team.codeRe, team.codes.contains(where: { doc.raw.contains($0) }) else { return false }
        return test(r, doc.raw)
    }

    public static func matches(_ team: Team, _ raw: String) -> Bool { matches(team, Doc(raw)) }

    /// the teams a search could mean, best first
    public static func findTeams(_ q: String) -> [Team] {
        let s = norm(q)
        guard !s.isEmpty else { return [] }
        func score(_ t: Team) -> Int {
            let all = [norm(t.name)] + t.names + t.weak + t.codes.map { $0.lowercased() }
            if all.contains(s) { return 3 }
            if all.contains(where: { $0.hasPrefix(s) }) { return 2 }
            if all.contains(where: { $0.contains(s) }) { return 1 }
            return 0
        }
        return teams.map { ($0, score($0)) }.filter { $0.1 > 0 }.enumerated()
            .sorted { $0.element.1 != $1.element.1 ? $0.element.1 > $1.element.1 : $0.offset < $1.offset }.map(\.element.0)
    }

    /// a plain text search: every word in the title, description or channel name
    public static func text(_ q: String) -> (Doc) -> Bool {
        let words = norm(q).split(separator: " ").map(String.init)
        return { d in words.allSatisfy { d.t.contains($0) } }
    }

    // MARK: the guide

    public struct Hit: Sendable {
        public var ch: Item
        public var p: Programme
    }

    /// the guide and the channel names, made ready to search
    public struct Index: Sendable {
        var chans: [(ch: Item, doc: Doc)] = []
        var progs: [(ch: Item, p: Programme, doc: Doc)] = []
        var sport: [Int] = []   // in progs: those that look like a match (a pairing, or a competition named)
        public init() {}

        public mutating func add(_ ch: Item, _ guide: [Programme]?, now: Double) {
            chans.append((ch, Doc(ch.name)))
            for p in guide ?? [] where p.end > now {
                let d = Doc("\(p.title) \(String(p.desc.prefix(140)))")
                progs.append((ch, p, d))
                if d.isMatch || Football.test(Football.context, d.t) { sport.append(progs.count - 1) }
            }
        }

        public var isEmpty: Bool { chans.isEmpty }
    }

    public struct Found: Sendable {
        public var now: [Hit] = []
        public var later: [Hit] = []
        public var channels: [Item] = []    // channels named after a match (event channels, often without a guide)
    }

    /// the programmes that haven't ended, and the event channels. On a team's own channel (MUTV) only a live match
    /// counts: the rest there are old matches and club shows.
    public static func search(_ test: (Doc) -> Bool, _ index: Index, now: Double, all: Bool = false) -> Found {
        var out = Found()
        var own = Set<String>()
        for c in index.chans where test(c.doc) {
            if c.doc.isMatch { out.channels.append(c.ch) } else { own.insert(c.ch.uid) }
        }
        let list = all ? Array(index.progs.indices) : index.sport
        for i in list {
            let h = index.progs[i]
            guard h.p.end > now, test(h.doc), !(own.contains(h.ch.uid) && !h.doc.liveMatch) else { continue }
            if h.p.start <= now { out.now.append(Hit(ch: h.ch, p: h.p)) } else { out.later.append(Hit(ch: h.ch, p: h.p)) }
        }
        out.later.sort { $0.p.start < $1.p.start }
        return out
    }

    /// one programme on several channels (HD and SD): one row, with each channel to pick
    public struct Row: Sendable {
        public var p: Programme
        public var chs: [Item]
        public var fx: Fixture?
        public var texts: [String] = []
        /// "live" a live match, "replay" a match shown again, "show" a programme about football, "" not known
        public var tag: String?
        public var isLiveMatch: Bool { tag != "replay" && tag != "show" }
    }

    public static func group(_ hits: [Hit]) -> [Row] {
        var order: [String] = []
        var rows: [String: Row] = [:]
        for h in hits {
            let k = "\(Int64(h.p.start))|\(norm(h.p.title))"
            if rows[k] == nil { order.append(k); rows[k] = Row(p: h.p, chs: []) }
            if !rows[k]!.chs.contains(where: { $0.uid == h.ch.uid }) { rows[k]!.chs.append(h.ch) }
        }
        return order.compactMap { rows[$0] }
    }

    private static func said(_ p: Programme) -> (replay: Bool, live: Bool) {
        let d = Doc("\(p.title) \(String(p.desc.prefix(140)))")
        let replay = test(saysReplay, d.t) || test(markedReplay, d.raw)
        return (replay, !replay && (test(saysLive, d.t) || test(markedLive, d.raw)))
    }

    private static let liveMin: Double = 100 * 60_000

    /// replays apart: said so, a short slot, or the same match on again at another time
    public static func splitReplays(_ rows: [Row]) -> (main: [Row], replays: [Row]) {
        let info = rows.map { r -> (r: Row, replay: Bool, live: Bool, key: String) in
            let s = said(r.p)
            let title = Doc(r.p.title)
            let ts = teams.filter { matches($0, title) }.map(\.id).sorted()
            return (r, s.replay, s.live, ts.count >= 2 ? ts.joined(separator: "|") : norm(r.p.title))
        }
        var first: [String: Double] = [:]
        var liveOn = Set<String>()
        for x in info where !x.replay {
            if x.live { liveOn.insert(x.key) }
            if first[x.key] == nil || x.r.p.start < first[x.key]! { first[x.key] = x.r.p.start }
        }
        var main: [Row] = [], replays: [Row] = []
        for x in info {
            let short = x.r.p.end - x.r.p.start < liveMin
            let again = liveOn.contains(x.key) ? !x.live : x.r.p.start > (first[x.key] ?? x.r.p.start)
            if x.replay || (!x.live && (short || again)) { replays.append(x.r) } else { main.append(x.r) }
        }
        return tagRows(main, replays)
    }

    private static func tagRows(_ main: [Row], _ replays: [Row]) -> (main: [Row], replays: [Row]) {
        func tag(_ r: Row, _ isMain: Bool) -> Row {
            guard r.tag == nil else { return r }
            var x = r
            let s = said(r.p)
            let match = Doc(r.p.title).isMatch
            x.tag = !match ? "show" : s.replay || !isMain ? "replay" : s.live ? "live" : ""
            return x
        }
        return (main.map { tag($0, true) }, replays.map { tag($0, false) })
    }

    /// For one team: its match is one stretch of time (the airings that overlap, between the same teams, on the most
    /// channels), plus any other airing that says it is live; the rest are replays and shows. With the team's real
    /// matches (TheSportsDB) an airing at a kick-off is that match.
    public static func splitTeam(_ rows: [Row], _ team: Team, fixtures: [Fixture] = [], now: Double) -> (main: [Row], replays: [Row]) {
        let kickoffs = fixtures.filter { $0.at > 0 }
        if !kickoffs.isEmpty { return splitByFixtures(rows, team, kickoffs, now: now) }
        let r = splitTeamGuide(rows, team)
        return tagRows(r.main, r.replays)
    }

    private static func splitTeamGuide(_ rows: [Row], _ team: Team) -> (main: [Row], replays: [Row]) {
        struct X { var i: Int; var r: Row; var replay: Bool; var live: Bool; var match: Bool; var short: Bool; var key: String }
        let info = rows.enumerated().map { i, r -> X in
            let s = said(r.p)
            let title = Doc(r.p.title)
            var ts = teams.filter { matches($0, title) }.map(\.id)
            if !ts.contains(team.id) { ts.append(team.id) }
            return X(i: i, r: r, replay: s.replay, live: s.live, match: title.isMatch, short: r.p.end - r.p.start < liveMin, key: ts.sorted().joined(separator: "|"))
        }
        let cands = info.filter { !$0.replay && $0.match && ($0.live || !$0.short) }.sorted { $0.r.p.start < $1.r.p.start }
        var best: [X] = [], bestScore = -1
        var i = 0
        while i < cands.count {
            var end = cands[i].r.p.end, j = i
            while j < cands.count && cands[j].r.p.start < end { end = max(end, cands[j].r.p.end); j += 1 }
            var byKey: [(key: String, xs: [X], score: Int)] = []
            for x in cands[i..<j] {
                if let k = byKey.firstIndex(where: { $0.key == x.key }) {
                    byKey[k].xs.append(x)
                    byKey[k].score += x.r.chs.count
                } else {
                    byKey.append((x.key, [x], x.r.chs.count))
                }
            }
            for k in byKey where k.score > bestScore { bestScore = k.score; best = k.xs }
            i = j
        }
        var main = Set(best.map(\.i))
        for x in cands where x.live { main.insert(x.i) }
        // one row per match: its airings together, from the first one's start
        var merged: [(key: String, end: Double, row: Row)] = []
        for x in info.filter({ main.contains($0.i) }).sorted(by: { $0.r.p.start < $1.r.p.start }) {
            if let k = merged.firstIndex(where: { $0.key == x.key && x.r.p.start < $0.end }) {
                for c in x.r.chs where !merged[k].row.chs.contains(where: { $0.uid == c.uid }) { merged[k].row.chs.append(c) }
                merged[k].end = max(merged[k].end, x.r.p.end)
            } else {
                merged.append((x.key, x.r.p.end, Row(p: x.r.p, chs: x.r.chs)))
            }
        }
        return (merged.map(\.row), info.filter { !main.contains($0.i) }.map(\.r))
    }

    static func atKickoff(_ p: Programme, _ at: Double) -> Bool {
        p.start <= at + 20 * 60_000 && p.start >= at - 3 * 3_600_000 && p.end >= at + 60 * 60_000
    }

    private static func splitByFixtures(_ rows: [Row], _ team: Team, _ kickoffs: [Fixture], now: Double) -> (main: [Row], replays: [Row]) {
        var main: [Row] = [], replays: [Row] = []
        var mergedAt: [Int: Int] = [:]   // kick-off's index -> row in main
        let sides = kickoffs.map { f in Set(teams.filter { matches($0, "\(f.home) v \(f.away)") }.map(\.id)) }
        for r in rows.sorted(by: { $0.p.start < $1.p.start }) {
            let s = said(r.p)
            let title = Doc(r.p.title)
            let ours = !title.isMatch || matches(team, title)
            let named = teams.filter { matches($0, title) }
            let fi = !s.replay && ours ? kickoffs.indices.first { k in
                atKickoff(r.p, kickoffs[k].at) && named.allSatisfy { $0.id == team.id || sides[k].contains($0.id) }
            } : nil
            if let fi {
                if let m = mergedAt[fi] {
                    for c in r.chs where !main[m].chs.contains(where: { $0.uid == c.uid }) { main[m].chs.append(c) }
                    main[m].texts.append(r.p.desc)
                } else {
                    var row = Row(p: r.p, chs: r.chs, fx: kickoffs[fi], texts: [r.p.desc], tag: "live")
                    row.fx = kickoffs[fi]
                    mergedAt[fi] = main.count
                    main.append(row)
                }
                continue
            }
            if s.live && ours && !kickoffs.contains(where: { abs($0.at - r.p.start) < 36 * 3_600_000 }) {
                var x = r
                x.tag = "live"
                main.append(x)
                continue
            }
            var x = r
            x.tag = title.isMatch ? "replay" : "show"
            if r.p.start <= now && r.p.end > now { main.append(x) } else { replays.append(x) }
        }
        return (main, replays)
    }

    /// the most English of a match's descriptions, or "" when none reads as English
    public static func englishText(_ texts: [String]) -> String {
        let en = Set("the and of from at in with live coverage match between their this as on for to is a an all action".split(separator: " ").map(String.init))
        var best = "", score = 1
        for t in texts {
            let n = t.lowercased().split(whereSeparator: { !("a"..."z").contains($0) && $0 != "'" }).filter { en.contains(String($0)) }.count
            if n > score { best = t; score = n }
        }
        return best
    }

    // MARK: fixtures (TheSportsDB)

    public struct Fixture: Hashable, Sendable, Codable {
        public var home: String
        public var away: String
        public var league: String
        public var at: Double        // kick-off, ms; 0 unknown
        public var score: String     // "2-1" once played
    }

    /// the next match and the last result, for under a team's name
    public static func nextLast(_ fixtures: [Fixture], now: Double) -> (next: Fixture?, last: Fixture?) {
        let all = fixtures.filter { $0.at > 0 }
        let next = all.filter { $0.at + 2 * 3_600_000 > now && $0.score.isEmpty }.min { $0.at < $1.at }
        let last = all.filter { !$0.score.isEmpty && $0.at < now }.max { $0.at < $1.at }
        return (next, last)
    }

    // MARK: the schedule

    /// The Schedule's leagues (football.js FB_SCHED_LEAGUES): TheSportsDB's league ids; "mine" is your teams' matches
    public static let scheduleLeagues: [(id: String, name: String)] = [
        ("mine", "Your teams"), ("4328", "Premier League"), ("4329", "Championship"), ("4358", "Eliteserien"),
        ("4335", "La Liga"), ("4332", "Serie A"), ("4331", "Bundesliga"), ("4334", "Ligue 1"), ("4480", "Champions League"),
        ("4481", "Europa League"), ("5071", "Conference League"), ("4482", "FA Cup"),
    ]

    /// words in a club's name that say nothing on their own ("Real", "City"…)
    static let generic: Set<String> = ["real", "club", "city", "united", "town", "sporting", "athletic", "atletico", "fc", "cf", "ac", "sc",
                                       "deportivo", "calcio", "olympique", "borussia", "stade", "racing", "union", "rovers", "wanderers",
                                       "albion", "hotspur"]

    /// a side of a match in the guide: one of our teams by all its names, else its own name's telling words
    public static func sideTest(_ name: String) -> (Doc) -> Bool {
        if let t = teams.first(where: { matches($0, name) }) { return { matches(t, $0) } }
        let n = norm(name)
        let words = n.split(separator: " ").map(String.init).filter { $0.count >= 4 && !generic.contains($0) }
        let all = " \(n) "
        return { d in d.t.contains(all) || words.contains { d.t.contains(" \($0) ") } }
    }

    /// The channels showing each match at its kick-off, both sides named, from the guide's football programmes: by the
    /// match's place in the list. Only what the guide reaches (the next two days).
    public static func scheduleChannels(_ evs: [Fixture], _ index: Index, now: Double) -> [Int: [Item]] {
        let want = evs.enumerated().filter { $0.element.at > 0 && $0.element.at <= now + 48 * 3_600_000 && $0.element.at + 3 * 3_600_000 >= now }
            .map { (i: $0.offset, at: $0.element.at, a: sideTest($0.element.home), b: sideTest($0.element.away)) }
        guard !want.isEmpty else { return [:] }
        var out: [Int: [Item]] = [:]
        for k in index.sport {
            let h = index.progs[k]
            guard h.p.end > now else { continue }
            for x in want where atKickoff(h.p, x.at) && x.a(h.doc) && x.b(h.doc) {
                if !(out[x.i] ?? []).contains(where: { $0.uid == h.ch.uid }) { out[x.i, default: []].append(h.ch) }
            }
        }
        return out
    }

    /// TheSportsDB's name for a team, where it differs from ours
    static let tsdbNames = ["brighton": "Brighton and Hove Albion", "athletic": "Athletic Bilbao", "inter": "Inter Milan", "psg": "Paris SG",
                            "atletico": "Atletico Madrid"]
    /// TheSportsDB's id of each team (football.js's FB_TSDB_IDS), so it isn't looked up by name first
    static let tsdbIds: [String: String] = [
        "arsenal": "133604",
        "aston-villa": "133601",
        "bournemouth": "134301",
        "brentford": "134355",
        "brighton": "133619",
        "burnley": "133623",
        "chelsea": "133610",
        "crystal-palace": "133632",
        "everton": "133615",
        "fulham": "133600",
        "ipswich": "133622",
        "leeds": "133635",
        "leicester": "133626",
        "liverpool": "133602",
        "man-city": "133613",
        "man-utd": "133612",
        "newcastle": "134777",
        "nottingham-forest": "133720",
        "southampton": "134778",
        "sunderland": "133603",
        "tottenham": "133616",
        "west-ham": "133636",
        "wolves": "133599",
        "aalesund": "133998",
        "bodo-glimt": "135497",
        "brann": "134571",
        "bryne": "134750",
        "fredrikstad": "134749",
        "hamkam": "134753",
        "haugesund": "134572",
        "kfum": "135723",
        "kristiansund": "134754",
        "lillestrom": "134569",
        "molde": "133958",
        "odd": "134573",
        "rosenborg": "133990",
        "sandefjord": "135715",
        "sarpsborg": "134566",
        "start": "134568",
        "stromsgodset": "134564",
        "tromso": "133997",
        "valerenga": "134574",
        "viking": "134570",
        "athletic": "133727",
        "atletico": "133729",
        "barcelona": "133739",
        "real-betis": "133722",
        "real-madrid": "133738",
        "real-sociedad": "133724",
        "sevilla": "133735",
        "valencia": "133725",
        "villarreal": "133740",
        "atalanta": "134782",
        "inter": "133681",
        "juventus": "133676",
        "lazio": "133668",
        "milan": "133667",
        "napoli": "133670",
        "roma": "133682",
        "bayern": "133664",
        "dortmund": "133650",
        "frankfurt": "133814",
        "gladbach": "134779",
        "leipzig": "134695",
        "leverkusen": "133666",
        "stuttgart": "133660",
        "lille": "133711",
        "lyon": "133713",
        "marseille": "133707",
        "monaco": "133823",
        "nice": "133712",
        "psg": "133714",
        "nt-norway": "136516",
        "nt-england": "133914",
        "nt-scotland": "136450",
        "nt-wales": "135982",
        "nt-sweden": "133916",
        "nt-denmark": "133906",
        "nt-germany": "133907",
        "nt-france": "133913",
        "nt-spain": "133909",
        "nt-italy": "133910",
        "nt-netherlands": "133905",
        "nt-portugal": "133908",
        "nt-belgium": "134515",
        "nt-croatia": "133912",
        "nt-brazil": "134496",
        "nt-argentina": "134509",
        "nt-usa": "134514"
    ]

    /// kick-off, ms: "2026-11-28T15:00:00+00:00", "2026-11-28T15:00:00" (UTC), else the date and time apart
    static func kickoff(_ e: JSON) -> Double {
        let ts = e["strTimestamp"]?.string ?? ""
        let st = e["strTime"]?.string ?? ""
        let alt = "\(e["dateEvent"]?.string ?? "")T\(st.isEmpty ? "00:00:00" : st)"
        let r = re(#"^([0-9]{4})-([0-9]{2})-([0-9]{2})[T ]([0-9]{2}):([0-9]{2})(?::([0-9]{2}))?(?:\.[0-9]+)?\s*(Z|[+-][0-9]{2}:?[0-9]{2})?$"#)
        for s in [ts, alt] {
            guard let m = r.firstMatch(in: s, range: NSRange(s.startIndex..., in: s)) else { continue }
            func g(_ i: Int) -> String { Range(m.range(at: i), in: s).map { String(s[$0]) } ?? "" }
            var c = DateComponents()
            c.year = Int(g(1)); c.month = Int(g(2)); c.day = Int(g(3)); c.hour = Int(g(4)); c.minute = Int(g(5)); c.second = Int(g(6)) ?? 0
            var cal = Calendar(identifier: .gregorian)
            cal.timeZone = TimeZone(identifier: "UTC")!
            guard let d = cal.date(from: c) else { continue }
            var t = d.timeIntervalSince1970 * 1000
            let z = g(7).replacingOccurrences(of: ":", with: "")
            if !z.isEmpty && z != "Z", z.count >= 5 {
                let sign: Double = z.hasPrefix("-") ? -1 : 1
                let hh = Double(z.dropFirst().prefix(2)) ?? 0, mm = Double(z.dropFirst(3).prefix(2)) ?? 0
                t -= sign * (hh * 60 + mm) * 60_000
            }
            return t
        }
        return 0
    }

    static func fixture(_ e: JSON) -> Fixture {
        func s(_ k: String) -> String { e[k].flatMap { $0 == .null ? nil : $0.string } ?? "" }
        let h = s("intHomeScore"), a = s("intAwayScore")
        return Fixture(home: s("strHomeTeam"), away: s("strAwayTeam"), league: s("strLeague"), at: kickoff(e),
                       score: !h.isEmpty && !a.isEmpty ? "\(h)-\(a)" : "")
    }

    /// TheSportsDB asks to wait a moment
    public struct Busy: Error {}

    /// a team's matches from TheSportsDB (the free key): the next ones and the last results
    public actor Fixtures {
        private let base: String
        private let key: String
        private var ids: [String: String] = [:]              // our team id -> TheSportsDB's
        private var kept: [String: (at: Date, list: [Fixture])] = [:]
        private var missing: [String: Date] = [:]

        public init(base: String = "https://www.thesportsdb.com/api/v1/json", key: String = "123") {
            self.base = base
            self.key = key
        }

        private func get(_ path: String) async throws -> JSON {
            guard let u = URL(string: "\(base)/\(key)/\(path)") else { throw URLError(.badURL) }
            let (d, r) = try await URLSession.shared.data(from: u)
            guard let h = r as? HTTPURLResponse, (200..<300).contains(h.statusCode) else { throw URLError(.badServerResponse) }
            return try JSONDecoder().decode(JSON.self, from: d)
        }

        /// kept 6 hours; a team TheSportsDB doesn't know is asked again a day later
        public func fixtures(_ team: Team) async -> [Fixture]? {
            if let k = kept[team.id], Date().timeIntervalSince(k.at) < 6 * 3600 { return k.list }
            if let m = missing[team.id], Date().timeIntervalSince(m) < 86400 { return nil }
            if ids[team.id] == nil { ids[team.id] = Football.tsdbIds[team.id] }
            do {
                if ids[team.id] == nil {
                    let names = [Football.tsdbNames[team.id], team.name, foldName(team.name)].compactMap { $0 }
                        .reduce(into: [String]()) { if !$0.contains($1) { $0.append($1) } }
                    for n in names {
                        let q = n.addingPercentEncoding(withAllowedCharacters: .alphanumerics) ?? n
                        let j = try await get("searchteams.php?t=\(q)")
                        let found: [JSON] = j["teams"]?.array ?? []
                        let all = found.filter { (t: JSON) -> Bool in t["strSport"]?.string == "Soccer" && t["strGender"]?.string != "Female" }
                        let lk = n.lowercased()
                        let same = all.first { (t: JSON) -> Bool in
                            var names: [String] = [t["strTeam"]?.string ?? ""]
                            let alt: String = t["strTeamAlternate"]?.string ?? ""
                            names += alt.split(separator: ",").map { String($0) }
                            return names.contains { $0.trimmingCharacters(in: .whitespaces).lowercased() == lk }
                        }
                        if let t = same ?? all.first, let id = t["idTeam"]?.string { ids[team.id] = id; break }
                    }
                }
                guard let id = ids[team.id] else { missing[team.id] = Date(); return nil }
                async let n = get("eventsnext.php?id=\(id)")
                async let l = get("eventslast.php?id=\(id)")
                let list = (try await n)["events"]?.array?.map(Football.fixture) ?? []
                let last = (try await l)["results"]?.array?.map(Football.fixture) ?? []
                kept[team.id] = (Date(), list + last)
                return list + last
            } catch {
                return kept[team.id]?.list   // TheSportsDB busy or away: what it gave last time
            }
        }

        /// A league's matches on a day ("2026-12-11", TheSportsDB's UTC day): kept an hour, a day long past a day.
        /// Throws `Busy` when TheSportsDB asks to wait (its free key allows only so many requests a minute).
        public func day(league: String, date: String) async throws -> [Fixture] {
            let k = "\(league)|\(date)"
            if let d = days[k], Date().timeIntervalSince(d.at) < d.ttl { return d.list }
            do {
                guard let u = URL(string: "\(base)/\(key)/eventsday.php?d=\(date)&l=\(league)") else { throw URLError(.badURL) }
                let (data, r) = try await URLSession.shared.data(from: u)
                let status = (r as? HTTPURLResponse)?.statusCode ?? 0
                if status == 429 { throw Busy() }
                guard (200..<300).contains(status) else { throw URLError(.badServerResponse) }
                let list = (try JSONDecoder().decode(JSON.self, from: data))["events"]?.array?.map(Football.fixture) ?? []
                let past = (list.map(\.at).max() ?? 0) + 2 * 86_400_000 < Date().timeIntervalSince1970 * 1000 && !list.isEmpty
                days[k] = (Date(), past ? 86400 : 3600, list)
                if days.count > 100, let old = days.min(by: { $0.value.at < $1.value.at })?.key { days[old] = nil }
                return list
            } catch {
                if let d = days[k] { return d.list }   // as it was last time, rather than nothing
                throw error
            }
        }

        private var days: [String: (at: Date, ttl: TimeInterval, list: [Fixture])] = [:]

        private func foldName(_ s: String) -> String {
            String(String.UnicodeScalarView(s.decomposedStringWithCanonicalMapping.unicodeScalars.filter { !(0x300...0x36F).contains($0.value) }))
                .replacingOccurrences(of: "ø", with: "o").replacingOccurrences(of: "Ø", with: "O")
                .replacingOccurrences(of: "æ", with: "ae").replacingOccurrences(of: "å", with: "a")
        }
    }

    // MARK: the teams

    public static let teams: [Team] = {
        // one statement a team: an array literal this long is too much for the type checker
        var l: [Team] = []
        func t(_ id: String, _ name: String, _ league: String, _ names: [String], _ weak: [String], _ codes: [String], _ not: [String]) {
            l.append(Team(id, name, league, names, weak, codes, not))
        }
        t("arsenal", "Arsenal", "England", ["arsenal fc", "the gunners"], ["arsenal"], ["ARS", "AFC"], [])
        t("aston-villa", "Aston Villa", "England", ["aston villa", "avfc"], ["villa"], ["AVL"], [])
        t("bournemouth", "Bournemouth", "England", ["bournemouth", "afc bournemouth", "the cherries"], [], ["BOU"], [])
        t("brentford", "Brentford", "England", ["brentford"], [], ["BRE"], [])
        t("brighton", "Brighton & Hove Albion", "England", ["brighton and hove albion", "brighton hove albion", "brighton", "bhafc"], ["seagulls"], ["BHA", "BRI"], [])
        t("burnley", "Burnley", "England", ["burnley"], [], ["BUR"], [])
        t("chelsea", "Chelsea", "England", ["chelsea fc", "cfc"], ["chelsea"], ["CHE"], [])
        t("crystal-palace", "Crystal Palace", "England", ["crystal palace", "cpfc"], ["palace"], ["CRY"], [])
        t("everton", "Everton", "England", ["everton", "efc", "the toffees"], [], ["EVE"], [])
        t("fulham", "Fulham", "England", ["fulham", "ffc"], [], ["FUL"], [])
        t("ipswich", "Ipswich Town", "England", ["ipswich town", "ipswich", "itfc"], [], ["IPS"], [])
        t("leeds", "Leeds United", "England", ["leeds united", "leeds utd", "lufc"], ["leeds"], ["LEE"], [])
        t("leicester", "Leicester City", "England", ["leicester city", "leicester", "lcfc", "the foxes"], [], ["LEI"], [])
        t("liverpool", "Liverpool", "England", ["liverpool fc", "lfctv", "lfc"], ["liverpool", "the reds"], ["LIV"], [])
        t("man-city", "Manchester City", "England", ["manchester city", "man city", "mcfc", "man c"], ["citizens"], ["MCI"], ["manchester united", "man united", "man utd"])
        t("man-utd", "Manchester United", "England", ["manchester united", "manchester utd", "man united", "man utd", "man u", "mufc", "mutv"], ["manu", "red devils"], ["MUN"], ["manchester city", "man city", "leeds united", "west ham united", "newcastle united", "sheffield united"])
        t("newcastle", "Newcastle United", "England", ["newcastle united", "newcastle utd", "newcastle", "nufc", "the magpies"], [], ["NEW"], [])
        t("nottingham-forest", "Nottingham Forest", "England", ["nottingham forest", "nottm forest", "notts forest", "nffc"], ["forest"], ["NFO"], [])
        t("southampton", "Southampton", "England", ["southampton", "saints fc"], ["saints"], ["SOU"], [])
        t("sunderland", "Sunderland", "England", ["sunderland", "safc", "black cats"], [], ["SUN"], [])
        t("tottenham", "Tottenham Hotspur", "England", ["tottenham hotspur", "tottenham", "thfc"], ["spurs"], ["TOT"], ["san antonio spurs", "sa spurs"])
        t("west-ham", "West Ham United", "England", ["west ham united", "west ham", "whufc", "the hammers"], ["hammers"], ["WHU"], [])
        t("wolves", "Wolverhampton Wanderers", "England", ["wolverhampton wanderers", "wolverhampton", "wwfc"], ["wolves"], ["WOL"], [])
        t("aalesund", "Aalesund", "Norway", ["aalesund", "aafk", "aalesunds fk"], ["alesund"], [], [])
        t("bodo-glimt", "Bodø/Glimt", "Norway", ["bodo glimt", "fk bodo glimt", "glimt"], ["bodo"], [], [])
        t("brann", "Brann", "Norway", ["sk brann"], ["brann"], [], [])
        t("bryne", "Bryne", "Norway", ["bryne fk"], ["bryne"], [], [])
        t("fredrikstad", "Fredrikstad", "Norway", ["fredrikstad fk", "fredrikstad", "fffk"], [], ["FFF"], [])
        t("hamkam", "HamKam", "Norway", ["hamkam", "ham kam", "hamarkameratene"], [], [], [])
        t("haugesund", "Haugesund", "Norway", ["fk haugesund", "haugesund"], [], ["FKH"], [])
        t("kfum", "KFUM Oslo", "Norway", ["kfum oslo", "kfum"], [], [], [])
        t("kristiansund", "Kristiansund", "Norway", ["kristiansund bk", "kristiansund", "kbk"], [], [], [])
        t("lillestrom", "Lillestrøm", "Norway", ["lillestrom", "lsk"], [], [], [])
        t("molde", "Molde", "Norway", ["molde fk", "mfk"], ["molde"], [], [])
        t("odd", "Odd", "Norway", ["odds bk", "odd bk", "odd ballklubb"], ["odd"], [], [])
        t("rosenborg", "Rosenborg", "Norway", ["rosenborg", "rbk"], [], [], [])
        t("sandefjord", "Sandefjord", "Norway", ["sandefjord fotball", "sandefjord"], [], ["SIF"], [])
        t("sarpsborg", "Sarpsborg 08", "Norway", ["sarpsborg 08", "sarpsborg"], [], ["S08"], [])
        t("start", "Start", "Norway", ["ik start"], ["start"], [], [])
        t("stromsgodset", "Strømsgodset", "Norway", ["stromsgodset", "godset", "sif"], [], [], [])
        t("tromso", "Tromsø", "Norway", ["tromso il", "til"], ["tromso"], [], [])
        t("valerenga", "Vålerenga", "Norway", ["valerenga", "vif"], [], [], [])
        t("viking", "Viking", "Norway", ["viking fk"], ["viking"], [], [])
        t("athletic", "Athletic Club", "Spain", ["athletic club", "athletic bilbao"], ["bilbao"], ["ATH"], [])
        t("atletico", "Atlético Madrid", "Spain", ["atletico madrid", "atletico de madrid", "atleti"], ["atletico"], ["ATM"], [])
        t("barcelona", "Barcelona", "Spain", ["fc barcelona", "barcelona", "barca"], [], ["FCB", "BAR"], [])
        t("real-betis", "Real Betis", "Spain", ["real betis", "betis"], [], ["BET"], [])
        t("real-madrid", "Real Madrid", "Spain", ["real madrid", "real madrid cf"], [], ["RMA"], ["atletico madrid", "atletico de madrid"])
        t("real-sociedad", "Real Sociedad", "Spain", ["real sociedad", "la real"], ["sociedad"], ["RSO"], [])
        t("sevilla", "Sevilla", "Spain", ["sevilla fc", "sevilla"], [], ["SEV"], [])
        t("valencia", "Valencia", "Spain", ["valencia cf"], ["valencia"], ["VAL"], [])
        t("villarreal", "Villarreal", "Spain", ["villarreal"], [], ["VIL"], [])
        t("atalanta", "Atalanta", "Italy", ["atalanta"], [], ["ATA"], [])
        t("inter", "Inter", "Italy", ["inter milan", "internazionale", "fc internazionale"], ["inter"], ["INT"], [])
        t("juventus", "Juventus", "Italy", ["juventus", "juve"], [], ["JUV"], [])
        t("lazio", "Lazio", "Italy", ["ss lazio", "lazio"], [], ["LAZ"], [])
        t("milan", "AC Milan", "Italy", ["ac milan"], ["milan"], ["ACM", "MIL"], ["inter milan"])
        t("napoli", "Napoli", "Italy", ["ssc napoli", "napoli"], [], ["NAP"], [])
        t("roma", "Roma", "Italy", ["as roma"], ["roma"], ["ROM"], [])
        t("bayern", "Bayern Munich", "Germany", ["bayern munich", "bayern munchen", "fc bayern", "bayern"], [], ["FCB", "BAY"], [])
        t("dortmund", "Borussia Dortmund", "Germany", ["borussia dortmund", "dortmund", "bvb"], [], ["DOR"], [])
        t("frankfurt", "Eintracht Frankfurt", "Germany", ["eintracht frankfurt"], ["frankfurt"], ["SGE"], [])
        t("gladbach", "Borussia M'gladbach", "Germany", ["borussia monchengladbach", "monchengladbach", "gladbach"], [], ["BMG"], [])
        t("leipzig", "RB Leipzig", "Germany", ["rb leipzig", "rasenballsport leipzig"], ["leipzig"], ["RBL"], [])
        t("leverkusen", "Bayer Leverkusen", "Germany", ["bayer leverkusen", "leverkusen", "bayer 04"], [], ["B04", "LEV"], [])
        t("stuttgart", "VfB Stuttgart", "Germany", ["vfb stuttgart"], ["stuttgart"], ["VFB"], [])
        t("lille", "Lille", "France", ["losc lille", "losc"], ["lille"], [], [])
        t("lyon", "Lyon", "France", ["olympique lyonnais", "olympique lyon", "lyon"], [], ["OL"], [])
        t("marseille", "Marseille", "France", ["olympique de marseille", "olympique marseille", "marseille"], [], ["OM"], [])
        t("monaco", "Monaco", "France", ["as monaco"], ["monaco"], [], [])
        t("nice", "Nice", "France", ["ogc nice"], ["nice"], [], [])
        t("psg", "Paris Saint-Germain", "France", ["paris saint germain", "paris sg", "psg"], [], [], [])
        t("nt-norway", "Norway", "National teams", ["norges landslag", "norway national team"], ["norway", "norge"], ["NOR"], [])
        t("nt-england", "England", "National teams", ["three lions"], ["england"], ["ENG"], [])
        t("nt-scotland", "Scotland", "National teams", [], ["scotland"], ["SCO"], [])
        t("nt-wales", "Wales", "National teams", [], ["wales"], ["WAL"], [])
        t("nt-sweden", "Sweden", "National teams", [], ["sweden", "sverige"], ["SWE"], [])
        t("nt-denmark", "Denmark", "National teams", [], ["denmark", "danmark"], ["DEN"], [])
        t("nt-germany", "Germany", "National teams", [], ["germany", "tyskland"], ["GER"], [])
        t("nt-france", "France", "National teams", [], ["france", "frankrike"], ["FRA"], [])
        t("nt-spain", "Spain", "National teams", [], ["spain", "spania"], ["ESP"], [])
        t("nt-italy", "Italy", "National teams", [], ["italy", "italia"], ["ITA"], [])
        t("nt-netherlands", "Netherlands", "National teams", [], ["netherlands", "nederland", "holland"], ["NED"], [])
        t("nt-portugal", "Portugal", "National teams", [], ["portugal"], ["POR"], [])
        t("nt-belgium", "Belgium", "National teams", [], ["belgium", "belgia"], ["BEL"], [])
        t("nt-croatia", "Croatia", "National teams", [], ["croatia", "kroatia"], ["CRO"], [])
        t("nt-brazil", "Brazil", "National teams", [], ["brazil", "brasil"], ["BRA"], [])
        t("nt-argentina", "Argentina", "National teams", [], ["argentina"], ["ARG"], [])
        t("nt-usa", "USA", "National teams", ["usmnt"], ["united states"], ["USA"], [])
        return l
    }()
}
