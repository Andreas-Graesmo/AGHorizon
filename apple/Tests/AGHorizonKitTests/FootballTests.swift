import XCTest
@testable import AGHorizonKit

/// cases from test/football.test.js
final class FootballTests: XCTestCase {
    private func team(_ id: String) -> Football.Team { Football.team(id)! }

    func testSameTeamsAsTheWebApp() throws {
        // the table is copied from public/js/football-core.js: the same teams, in the same order
        let js = URL(fileURLWithPath: #filePath).deletingLastPathComponent().appendingPathComponent("../../../public/js/football-core.js")
        let src = try String(contentsOf: js, encoding: .utf8)
        let re = try NSRegularExpression(pattern: #"^\s*\['([a-z0-9-]+)', ['"]"#, options: .anchorsMatchLines)
        let ids = re.matches(in: src, range: NSRange(src.startIndex..., in: src)).map { String(src[Range($0.range(at: 1), in: src)!]) }
        XCTAssertEqual(ids, Football.teams.map(\.id))
    }

    func testSameTheSportsDBIdsAsTheWebApp() throws {
        // copied from public/js/football.js's FB_TSDB_IDS
        let js = URL(fileURLWithPath: #filePath).deletingLastPathComponent().appendingPathComponent("../../../public/js/football.js")
        let src = try String(contentsOf: js, encoding: .utf8)
        let line = try XCTUnwrap(src.components(separatedBy: .newlines).first { $0.hasPrefix("const FB_TSDB_IDS = ") })
        let re = try NSRegularExpression(pattern: #"'?([a-z0-9-]+)'?: '([0-9]+)'"#)
        var web: [String: String] = [:]
        for m in re.matches(in: line, range: NSRange(line.startIndex..., in: line)) {
            web[String(line[Range(m.range(at: 1), in: line)!])] = String(line[Range(m.range(at: 2), in: line)!])
        }
        XCTAssertFalse(web.isEmpty)
        XCTAssertEqual(web, Football.tsdbIds)
    }

    func testManchesterUnited() {
        let mu = team("man-utd")
        for s in ["Premier League: Manchester United v Liverpool", "Man Utd - Arsenal", "Man. Utd vs Chelsea", "Man United – Everton",
                  "EPL 03: MUN vs LIV 21:00", "LIV - MUN", "MUFC TV", "Live: ManU v Spurs", "Manchester Utd mot Brighton", "Red Devils v Leeds (Premier League)"] {
            XCTAssertTrue(Football.matches(mu, s), s)
        }
        for s in ["Manchester City v Liverpool", "Man City - Arsenal", "Leeds United v Everton", "West Ham United v Fulham", "Newcastle United - Spurs",
                  "Munich: the city", "MUNICH v LIV", "Manu Ginobili: a career", "Red Devils (documentary)", "The Sun v the Moon", "Carlisle United v Barrow"] {
            XCTAssertFalse(Football.matches(mu, s), s)
        }
    }

    func testWeakWords() {
        XCTAssertTrue(Football.matches(team("brann"), "Brann - Molde"))
        XCTAssertTrue(Football.matches(team("brann"), "Eliteserien: Brann mot Rosenborg"))
        XCTAssertFalse(Football.matches(team("brann"), "Brann i Bergen sentrum"))
        XCTAssertFalse(Football.matches(team("viking"), "Vikings: Valhalla"))
        XCTAssertTrue(Football.matches(team("bodo-glimt"), "Bodø/Glimt - Viking"))
        XCTAssertFalse(Football.matches(team("nt-norway"), "Norway from above"))
        XCTAssertTrue(Football.matches(team("nt-norway"), "VM-kvalik: Norge - Italia"))
        XCTAssertFalse(Football.matches(team("real-madrid"), "Atlético Madrid v Sevilla"))
        XCTAssertFalse(Football.matches(team("milan"), "Inter Milan v Roma"))
    }

    func testFindTeams() {
        XCTAssertEqual(Football.findTeams("mufc").first?.id, "man-utd")
        XCTAssertEqual(Football.findTeams("glimt").first?.id, "bodo-glimt")
        XCTAssertEqual(Football.findTeams("Bodø").first?.id, "bodo-glimt")
        XCTAssertEqual(Football.findTeams("vålerenga").first?.id, "valerenga")
        XCTAssertTrue(Football.findTeams("").isEmpty)
        XCTAssertEqual(Football.norm("Bodø/Glimt"), "bodo glimt")
    }

    func testGuideSearch() {
        let now = 1_795_878_000_000.0, h = 3_600_000.0
        func ch(_ n: String) -> Item { Item(uid: "p:\(n)", pid: "p", id: n, name: n) }
        let chs = [ch("Sky Sports Main Event"), ch("Sky Sports Main Event HD"), ch("EPL 03: Man Utd vs Liverpool 20:00"), ch("NRK1")]
        let guide: [String: [Programme]] = [
            "Sky Sports Main Event": [Programme(start: now - h, end: now + h, title: "Premier League: Man Utd v Liverpool"),
                                      Programme(start: now + 3 * h, end: now + 5 * h, title: "Arsenal v Chelsea")],
            "Sky Sports Main Event HD": [Programme(start: now - h, end: now + h, title: "Premier League: Man Utd v Liverpool")],
            "NRK1": [Programme(start: now - 3 * h, end: now - 2 * h, title: "Man Utd v Spurs", desc: "old"), Programme(start: now + h, end: now + 2 * h, title: "Nyheter")],
        ]
        var ix = Football.Index()
        for c in chs { ix.add(c, guide[c.name], now: now) }
        let mu = team("man-utd")
        let r = Football.search({ Football.matches(mu, $0) }, ix, now: now)
        XCTAssertEqual(r.now.count, 2)
        XCTAssertEqual(r.later.count, 0)
        XCTAssertEqual(r.channels.map(\.name), ["EPL 03: Man Utd vs Liverpool 20:00"])
        let rows = Football.group(r.now)
        XCTAssertEqual(rows.count, 1)
        XCTAssertEqual(rows[0].chs.count, 2)
        XCTAssertEqual(Football.search(Football.text("arsenal chelsea"), ix, now: now, all: true).later.count, 1)
    }

    func testScheduleChannels() {
        let now = 1_795_878_000_000.0, h = 3_600_000.0
        func ch(_ n: String) -> Item { Item(uid: "p:\(n)", pid: "p", id: n, name: n) }
        let chs = [ch("Sky Sports Main Event"), ch("Movistar LaLiga"), ch("V Film Family")]
        let guide: [String: [Programme]] = [
            "Sky Sports Main Event": [Programme(start: now - h, end: now + h, title: "Premier League: Man Utd v Liverpool")],
            "Movistar LaLiga": [Programme(start: now + 2 * h, end: now + 4 * h, title: "LaLiga: Real Sociedad v Celta Vigo")],
            "V Film Family": [Programme(start: now - h, end: now + h, title: "Trolls - sv.tal (2016)")],
        ]
        var ix = Football.Index()
        for c in chs { ix.add(c, guide[c.name], now: now) }
        func fx(_ a: String, _ b: String, _ at: Double) -> Football.Fixture { Football.Fixture(home: a, away: b, league: "", at: at, score: "") }
        let evs = [fx("Manchester United", "Liverpool", now - h), fx("Real Sociedad", "Celta Vigo", now + 2 * h),
                   fx("Brentford", "Fulham", now), fx("Arsenal", "Chelsea", now + 5 * 24 * h)]
        let found = Football.scheduleChannels(evs, ix, now: now)
        XCTAssertEqual(found[0]?.map(\.name), ["Sky Sports Main Event"])
        XCTAssertEqual(found[1]?.map(\.name), ["Movistar LaLiga"])
        XCTAssertNil(found[2])
        XCTAssertNil(found[3])   // past what the guide reaches
    }

    func testReplays() {
        let h = 3_600_000.0, t0 = 1_795_867_200_000.0
        func row(_ start: Double, _ mins: Double, _ title: String, _ desc: String = "") -> Football.Row {
            Football.Row(p: Programme(start: t0 + start * h, end: t0 + start * h + mins * 60_000, title: title, desc: desc),
                         chs: [Item(uid: "p:x", pid: "p", id: "x", name: "x")])
        }
        let s = Football.splitReplays([
            row(0, 150, "Premier League: Man Utd v Liverpool", "Live coverage"), row(5, 150, "Man Utd v Liverpool"),
            row(8, 45, "Man Utd v Liverpool: Highlights"), row(9, 60, "Premier League: Arsenal v Man Utd"),
            row(20, 135, "Man City v Man Utd"), row(22, 120, "Man Utd v Spurs (R)"), row(23, 120, "Brann - Molde: reprise"),
        ])
        XCTAssertEqual(s.main.map(\.p.title), ["Premier League: Man Utd v Liverpool", "Man City v Man Utd"])
        XCTAssertEqual(s.replays.count, 5)
        let s2 = Football.splitReplays([row(3, 120, "Leeds v Man Utd"), row(1, 120, "Leeds United v Manchester United")])
        XCTAssertEqual(s2.main.map(\.p.title), ["Leeds United v Manchester United"])
    }

    func testKickoff() {
        XCTAssertEqual(Football.kickoff(["strTimestamp": "2026-11-28T15:00:00+01:00"]), 1_795_878_000_000 - 3_600_000)
        XCTAssertEqual(Football.kickoff(["dateEvent": "2026-11-28", "strTime": "15:00:00"]), 1_795_878_000_000)
        XCTAssertEqual(Football.fixture(["strHomeTeam": "A", "strAwayTeam": "B", "intHomeScore": "2", "intAwayScore": 1]).score, "2-1")
    }
}
