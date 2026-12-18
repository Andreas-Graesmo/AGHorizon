import XCTest
@testable import AGHorizonKit

/// JSON.parseFast (Foundation's reader, for providers' big lists) reads what JSON.parse reads.
final class JSONFastTests: XCTestCase {
    func testSameAsParse() throws {
        let text = #"""
        \#u{FEFF}[{"num":1,"name":"Film \u00e6","stream_id":"42","rating":7.5,"added":"1700000000","adult":false,"tv":true,"x":null,
          "nested":{"a":[1,2.25,-3e2,"s"],"b":{}},"big":1700000000000,"zero":0,"one":1}]
        """#
        let d = Data(text.utf8)
        XCTAssertEqual(try JSON.parseFast(d), try JSON.parse(d))
        let row = try JSON.parseFast(d)[0]
        XCTAssertEqual(row?["adult"], .bool(false))
        XCTAssertEqual(row?["one"], .number(1))
        XCTAssertEqual(row?["big"]?.string, "1700000000000")
        XCTAssertThrowsError(try JSON.parseFast(Data("<html>".utf8)))
    }
}
