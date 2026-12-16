import XCTest
@testable import AGHorizonKit

/// the same cases as test/trending.test.js
final class TrendingTests: XCTestCase {
    private func item(_ uid: String, _ name: String, _ year: String = "", tmdb: String = "") -> Item {
        var it = Item(uid: uid, pid: "p", id: uid, kind: .movie, name: name)
        it.year = year
        it.tmdb = tmdb
        return it
    }

    func testKeys() {
        XCTAssertEqual(Trending.key("NO - Dune: Part Two [4K] (2024)"), "duneparttwo")
        XCTAssertEqual(Trending.key("Buba u uhu [EX-YU] [2025]"), "bubauuhu")
        XCTAssertEqual(Trending.key("EN| The Office (US) HD"), "theoffice")
        XCTAssertEqual(Trending.key("Amélie"), "amélie")
    }

    func testMatching() {
        let a = [item("a1", "Dune: Part Two [4K]", "2024"), item("a2", "The Thing (1982)", "1982"), item("a3", "The Thing", "2011"),
                 item("a4", "Some Film With Id", tmdb: "777"), item("a5", "Lonely Title"), item("a6", "Twice"), item("a7", "Twice")]
        let b = [item("b1", "Dune Part Two", "2024"), item("b2", "Only In B", "2020")]
        let trend = [
            TMDBTitle(id: 1, title: "Dune: Part Two", original: "Dune: Part Two", year: "2024"),
            TMDBTitle(id: 2, title: "The Thing", original: "The Thing", year: "2011"),
            TMDBTitle(id: 777, title: "Renamed By The Provider", year: "2026"),
            TMDBTitle(id: 3, title: "Lonely Title", year: "2026"),
            TMDBTitle(id: 4, title: "Twice", year: "2026"),
            TMDBTitle(id: 5, title: "Not In Any Playlist", year: "2026"),
            TMDBTitle(id: 6, title: "Andre navn", original: "Only In B", year: "2020"),
            TMDBTitle(id: 7, title: "The Thing", year: "1999"),
        ]
        let hits = Trending.match(trend, [.init(a), .init(b)]).map { "\($0.t.id):\($0.it.uid)" }
        XCTAssertEqual(hits, ["1:a1", "2:a3", "777:a4", "3:a5", "6:b2"])
    }

    func testCinemaRecordings() {
        let list = [item("cam", "The Odyssey [CAM] [CZ] [2026]", "2026", tmdb: "9"), item("good", "The Odyssey [4K] [2026]", "2026", tmdb: "9"),
                    item("ts", "Other Film [HDTS] [2026]", "2026", tmdb: "8"), item("ts2", "Other Film [TS] [2026]", "2026")]
        let ids = { (t: TMDBTitle) in Trending.match([t], [.init(list)]).map(\.it.uid) }
        XCTAssertEqual(ids(TMDBTitle(id: 9, title: "The Odyssey", year: "2026")), ["good"])
        XCTAssertEqual(ids(TMDBTitle(id: 8, title: "Other Film", year: "2026")), [])
        XCTAssertTrue(Trending.match([TMDBTitle(id: 9, title: "x")], [.init([list[0]])]).isEmpty)
    }

    func testLengths() {
        XCTAssertFalse(Trending.lengthsMatch(3, 173))
        XCTAssertFalse(Trending.lengthsMatch(2.5, 95))
        XCTAssertTrue(Trending.lengthsMatch(94, 94))
        XCTAssertTrue(Trending.lengthsMatch(160, 173))
        XCTAssertTrue(Trending.lengthsMatch(30, 45))
        XCTAssertFalse(Trending.lengthsMatch(20, 45))
        XCTAssertFalse(Trending.lengthsMatch(240, 120))
        XCTAssertTrue(Trending.lengthsMatch(0, 120))
        XCTAssertTrue(Trending.lengthsMatch(120, 0))
        XCTAssertEqual(Trending.runtimeSecs(["duration": "01:32:10"]), 5530)
        XCTAssertEqual(Trending.runtimeSecs(["duration_secs": 60, "duration": "01:32:10"]), 60)
        XCTAssertEqual(Trending.runtimeSecs(["runtime": "95"]), 5700)
    }

    func testTitlesFromTMDB() async throws {
        struct Fake: Fetching {
            func data(_ url: String, ua: String) async throws -> Data {
                XCTAssertTrue(url.contains("api_key=k"))
                if url.contains("/trending/movie/") {
                    return Data(#"{"results":[{"id":1,"title":"Dune","original_title":"Dune","release_date":"2021-09-15","poster_path":"/p.jpg","vote_average":7.8,"vote_count":100}]}"#.utf8)
                }
                if url.contains("/trending/tv/") { return Data(#"{"results":[{"id":2,"name":"Show","first_air_date":"2020-01-01"}]}"#.utf8) }
                return Data(#"{"episode_run_time":[],"last_episode_to_air":{"runtime":44},"aggregate_credits":{"cast":[{"name":"A","character":"","roles":[{"character":"B"}],"profile_path":null}]}}"#.utf8)
            }
        }
        let t = TMDB(key: "k", base: "https://x", fetcher: Fake())
        let tr = try await t.trending()
        XCTAssertEqual(tr.movie.count, 2)   // two pages of the same answer
        XCTAssertEqual(tr.movie[0].year, "2021")
        XCTAssertEqual(tr.movie[0].poster, "https://image.tmdb.org/t/p/w342/p.jpg")
        XCTAssertEqual(tr.tv[0].title, "Show")
        let d = try await t.title(tv: true, id: "2")
        XCTAssertEqual(d.runtime, 44)
        XCTAssertEqual(d.cast.first?.role, "B")
        XCTAssertEqual(d.cast.first?.photo, "")
        XCTAssertFalse(TMDB(key: "").available)
    }
}
