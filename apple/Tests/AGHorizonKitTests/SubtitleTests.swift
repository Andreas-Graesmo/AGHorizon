import XCTest
@testable import AGHorizonKit

final class SubtitleTests: XCTestCase {
    func testLanguageCodes() {
        XCTAssertEqual(Languages.norm("nob"), "no")
        XCTAssertEqual(Languages.norm("NB"), "no")
        XCTAssertEqual(Languages.norm("eng"), "en")
        XCTAssertEqual(Languages.norm("und"), "")
        XCTAssertEqual(Languages.norm("pt-BR"), "pt-br")
        XCTAssertEqual(Languages.name("no"), "Norwegian")
    }

    func testQueriesAndRanking() {
        var ep = Item(uid: "p:e1", pid: "p", id: "e1", kind: .episode, name: "Show - S01E02 Pilot")
        ep.season = 1
        ep.num = 2
        ep.seriesName = "Show [4K] (2020)"
        let q = OpenSubtitles.queries(ep, tmdb: "77", languages: ["no", "en"])
        XCTAssertEqual(q.first?["parent_tmdb_id"], "77")
        XCTAssertEqual(q.last?["query"], "Show")
        XCTAssertEqual(q.last?["languages"], "no,en")
        XCTAssertEqual(OpenSubtitles.cleanTitle("Film - S02E03 Something"), "Film")

        let r = { (id: Int, lang: String, ai: Bool, dl: Int) in
            OpenSubtitles.Result(fileId: id, lang: lang, release: "", downloads: dl, sdh: false, trusted: false, ai: ai)
        }
        let ranked = OpenSubtitles.rank([r(1, "en", false, 900), r(2, "no", true, 50), r(3, "no", false, 10), r(4, "sv", false, 9999)],
                                        languages: ["no", "en"])
        XCTAssertEqual(ranked.map(\.fileId), [3, 2, 1, 4])
    }
}
