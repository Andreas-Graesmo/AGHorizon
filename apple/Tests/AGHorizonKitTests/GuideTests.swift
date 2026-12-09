import XCTest
@testable import AGHorizonKit

/// The guide reader against what the app's server (server-rs/src/epg.rs) reads from the same file
final class GuideTests: XCTestCase {
    func fixture(_ name: String) -> URL {
        Bundle.module.url(forResource: name, withExtension: nil, subdirectory: "Fixtures")!
    }

    func check(_ g: Guide, file: StaticString = #filePath, line: UInt = #line) {
        func list(_ id: String) -> [[String]] {
            (g.programmes[id] ?? []).map { ["\(Int64($0.start))", "\(Int64($0.end))", $0.title, $0.desc] }
        }
        XCTAssertEqual(Set(g.programmes.keys), ["42", "NRK1.no", "tv2.no", "sport&co"], file: file, line: line)
        XCTAssertEqual(list("NRK1.no"), [
            ["1796832000000", "1796835600000", "Før <nyhetene>", ""],
            ["1796835600000", "1796839200000", "Dagsrevyen", "Nyheter & vær fra æ-land &bogus; slutt."],
            ["1796842800000", "1796846400000", "Kveld & natt", ""],
        ], file: file, line: line)
        XCTAssertEqual(list("tv2.no"), [["1796844600000", "1796846400000", "Sporten", ""]], file: file, line: line)
        XCTAssertEqual(list("42"), [["1796839200000", "1796842800000", "Fra 42", ""]], file: file, line: line)
        XCTAssertEqual(list("sport&co"), [["1796839200000", "1796842800000", "Fotball", ""]], file: file, line: line)
        XCTAssertEqual(g.names["NRK1.no"], ["nrk1hd", "nrk1"], file: file, line: line)
        XCTAssertEqual(g.names["sport&co"], ["sportco"], file: file, line: line)

        // channels find their programmes by guide id (any case), else by name; "42" comes before "NRK1.no" for the
        // name both have, as in a JavaScript object
        func ch(_ name: String, _ epgId: String = "") -> Item {
            var it = Item(uid: "p:1", pid: "p", id: "1", name: name)
            it.epgId = epgId
            return it
        }
        XCTAssertEqual(g.programmes(for: ch("x", "nrk1.NO"))?.first?.title, "Før <nyhetene>", file: file, line: line)
        XCTAssertEqual(g.programmes(for: ch("NRK 1"))?.first?.title, "Fra 42", file: file, line: line)
        XCTAssertEqual(g.programmes(for: ch("Sport & Co"))?.first?.title, "Fotball", file: file, line: line)
        XCTAssertEqual(g.programmes(for: ch("TV 2 Direkte", "missing"))?.first?.title, "Sporten", file: file, line: line)
        XCTAssertNil(g.programmes(for: ch("Nothing")), file: file, line: line)
    }

    func testPlainAndGzipped() throws {
        check(try XMLTVParser.parse(file: fixture("guide.xml"), from: 1_796_000_000_000, to: 1_797_000_000_000))
        check(try XMLTVParser.parse(file: fixture("guide.xml.gz"), from: 1_796_000_000_000, to: 1_797_000_000_000))
    }

    func testInPieces() throws {
        // fed a few bytes at a time: elements split anywhere still come out whole
        let data = try Data(contentsOf: fixture("guide.xml"))
        let p = XMLTVParser(from: 1_796_000_000_000, to: 1_797_000_000_000)
        var i = 0
        while i < data.count {
            try p.push(data.subdata(in: i..<min(data.count, i + 37)))
            i += 37
        }
        check(try p.end())
    }

    func testNotAGuide() {
        XCTAssertThrowsError(try XMLTVParser.parse(Data("<html><body>nope</body></html>".utf8), from: 0, to: .infinity))
    }

    func testTimesAndText() {
        XCTAssertEqual(XMLText.time("20261023203000 +0200"), XMLText.dateUTC(2026, 9, 23, 18, 30, 0))
        XCTAssertEqual(XMLText.time("20261023203000 -0130"), XMLText.dateUTC(2026, 9, 23, 22, 0, 0))
        XCTAssertEqual(XMLText.time("202610232030"), XMLText.dateUTC(2026, 9, 23, 20, 30, 0))
        XCTAssertNil(XMLText.time("garbage"))
        XCTAssertEqual(XMLText.dateUTC(1970, 0, 1, 0, 0, 0), 0)
        XCTAssertEqual(XMLText.dateUTC(2000, 0, 1, 0, 0, 0), 946_684_800_000)
        XCTAssertEqual(XMLText.decode(" <![CDATA[a &amp; b]]> &#65;&#x42;&bogus; "), "a & b AB&bogus;")
        XCTAssertEqual(XMLText.prefixUTF16("ab📺cd", 3), "ab\u{FFFD}")
    }

    func testNowNext() {
        let list = [Programme(start: 0, end: 10, title: "a"), Programme(start: 10, end: 20, title: "b"), Programme(start: 20, end: 30, title: "c")]
        let r = Guide.nowNext(list, at: 12)
        XCTAssertEqual(r.now?.title, "b")
        XCTAssertEqual(r.next?.title, "c")
    }
}
