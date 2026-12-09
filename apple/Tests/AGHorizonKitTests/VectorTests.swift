import XCTest
@testable import AGHorizonKit

/// The port against values made by the web app's own code (Tests/make-vectors.js): sync between the app and the
/// other devices only works when these are the same, byte for byte.
final class VectorTests: XCTestCase {
    static let vectors: JSON = {
        let url = Bundle.module.url(forResource: "sync-vectors", withExtension: "json", subdirectory: "Fixtures")!
        return try! JSON.parse(Data(contentsOf: url))
    }()
    var v: JSON { Self.vectors }

    func testHashesAndNames() {
        for pair in v["hashes"]!.array! { XCTAssertEqual(TextTools.hash(pair[0]!.string!), pair[1]!.string, pair[0]!.string!) }
        for pair in v["norms"]!.array! { XCTAssertEqual(TextTools.normName(pair[0]!.string!), pair[1]!.string, pair[0]!.string!) }
    }

    func testSyncCode() throws {
        let secret = [UInt8](hex: v["secretHex"]!.string!)
        XCTAssertEqual(SyncCode.code(from: secret), v["code"]!.string)
        XCTAssertEqual(SyncCode.secret(from: v["code"]!.string!), secret)
        // forgiving about case, spaces, and I/L/O; a wrong character is caught
        let typed = v["code"]!.string!.lowercased().replacingOccurrences(of: "-", with: " ").replacingOccurrences(of: "0", with: "o")
        XCTAssertEqual(SyncCode.secret(from: typed), secret)
        var wrong = Array(v["code"]!.string!)
        wrong[0] = wrong[0] == "2" ? "3" : "2"
        XCTAssertNil(SyncCode.secret(from: String(wrong)))
        XCTAssertNil(SyncCode.secret(from: "ABC"))
        let fresh = SyncCode.newSecret()
        XCTAssertEqual(fresh.count, 16)
        XCTAssertEqual(SyncCode.secret(from: SyncCode.code(from: fresh)), fresh)
    }

    func testKeysAndOpeningWhatTheWebAppSealed() throws {
        let keys = SyncKeys(secret: [UInt8](hex: v["secretHex"]!.string!))
        XCTAssertEqual(keys.vaultId, v["vaultId"]!.string)
        XCTAssertEqual(keys.token, v["token"]!.string)
        let aad = v["aad"]!.string!
        let sealed = Data(base64Encoded: v["sealedB64"]!.string!)!
        XCTAssertEqual(try keys.open(sealed, aad: aad), v["plain"])
        XCTAssertThrowsError(try keys.open(sealed, aad: aad + "x"), "another row's data must not open")
        // and back: what this app seals opens again (the web app opens it the same way)
        let again = try keys.seal(v["plain"]!, aad: aad)
        XCTAssertNotEqual(again, sealed, "a new IV every time")
        XCTAssertEqual(try keys.open(again, aad: aad), v["plain"])
    }

    /// sync_get's rows as the cloud sends them: PostgreSQL's base64 has a line break every 76 characters
    func testCloudRowsWithWrappedBase64() throws {
        let keys = SyncKeys(secret: [UInt8](hex: v["secretHex"]!.string!))
        let sealed = try keys.seal(v["plain"]!, aad: "\(keys.vaultId)|dev123")
        let flat = sealed.base64EncodedString()
        let wrapped = stride(from: 0, to: flat.count, by: 76).map { i -> String in
            let a = flat.index(flat.startIndex, offsetBy: i)
            return String(flat[a..<(flat.index(a, offsetBy: 76, limitedBy: flat.endIndex) ?? flat.endIndex)])
        }.joined(separator: "\n")
        XCTAssertTrue(wrapped.contains("\n"))
        let rows = CloudSync.rows(.array([.object(["device_id": .string("dev123"), "updated_at": .string("2026-12-09T10:00:00+00:00"),
                                                   "blob": .string(wrapped)])]))
        XCTAssertEqual(rows.count, 1)
        XCTAssertEqual(rows.first?.blob, sealed)
        XCTAssertEqual(try keys.open(rows[0].blob, aad: "\(keys.vaultId)|dev123"), v["plain"])
    }

    func testGzip() throws {
        let text = Data(String(repeating: "AG Horizon æøå ", count: 500).utf8)
        let z = try Gzip.compress(text)
        XCTAssertEqual(Array(z.prefix(3)), [0x1F, 0x8B, 0x08])
        XCTAssertLessThan(z.count, text.count / 10)
        XCTAssertEqual(try Gzip.decompress(z), text)
        XCTAssertEqual(Gzip.crc32(Data("123456789".utf8)), 0xCBF43926)
    }

    func testServers() {
        for pair in v["servers"]!.array! { XCTAssertEqual(Xtream.normServer(pair[0]!.string!), pair[1]!.string, pair[0]!.string!) }
        for pair in v["links"]!.array! {
            let got = Xtream.parseLink(pair[0]!.string!)
            if pair[1] == .null { XCTAssertNil(got, pair[0]!.string!); continue }
            XCTAssertEqual(got?.server, pair[1]!["server"]?.string)
            XCTAssertEqual(got?.username, pair[1]!["username"]?.string)
            XCTAssertEqual(got?.password, pair[1]!["password"]?.string)
        }
    }

    func testM3U() throws {
        let url = Bundle.module.url(forResource: "sample", withExtension: "m3u", subdirectory: "Fixtures")!
        let text = try String(contentsOf: url, encoding: .utf8)
        var p = Playlist(id: "pl1", name: "Test", type: .m3u)
        p.epgUrl = ""
        let got = M3U.parse(text, p)
        let want = v["m3u"]!
        XCTAssertEqual(got.epgUrl, want["epgUrl"]?.string)
        func same(_ a: [Item], _ b: [JSON], _ fields: [String], file: StaticString = #filePath, line: UInt = #line) {
            XCTAssertEqual(a.count, b.count, file: file, line: line)
            for (x, y) in zip(a, b) {
                let mine = try! JSON.parse(JSONEncoder().encode(x))
                for f in fields {
                    XCTAssertEqual(mine[f] ?? .string(""), y[f] ?? .string(""), "\(y["name"]?.string ?? ""): \(f)", file: file, line: line)
                }
            }
        }
        let base = ["uid", "pid", "id", "num", "name", "logo", "group", "epgId", "url"]
        same(got.channels, want["channels"]!.array!, base)
        same(got.movies, want["movies"]!.array!, base + ["kind", "ext", "year"])
        same(got.series, want["series"]!.array!, ["uid", "pid", "id", "kind", "num", "name", "logo", "group"])
        for (s, w) in zip(got.series, want["series"]!.array!) {
            XCTAssertEqual(Set(s.seasons!.keys.map(String.init)), Set(w["seasons"]!.object!.keys))
            for (n, eps) in s.seasons! {
                same(eps, w["seasons"]![String(n)]!.array!, base + ["kind", "ext", "season", "title", "seriesUid", "seriesName", "seriesLogo"])
            }
        }
    }
}

final class RecordTests: XCTestCase {
    var r: JSON { VectorTests.vectors["records"]! }

    func recs(_ j: JSON) -> [String: SyncRecord] {
        try! JSONDecoder().decode([String: SyncRecord].self, from: j.data())
    }
    func json<T: Encodable>(_ x: T) -> JSON { try! JSON.parse(JSONEncoder().encode(x)) }

    var pkOf: [String: String] { r["pkOf"]!.object!.mapValues { $0.string! } }

    func start() -> SyncDB {
        var d = SyncDB()
        d.recs = recs(["r|PK1|e4": ["v": ["name": "Ep 4", "kind": "episode", "sr": "s77"], "ts": 20], "r|PK2|m3": ["v": ["name": "Elsewhere"], "ts": 80],
                       "p|PK1|m5": ["v": ["t": 9, "d": 99, "w": 1], "ts": 90], "f|PK1|c3": ["v": ["name": "Sport"], "ts": 95],
                       "p~kids|PK1|m6": ["v": ["t": 1], "ts": 5]])
        d.cleared = 15
        return d
    }

    func merged() -> SyncDB {
        var d = start()
        XCTAssertTrue(SyncRecords.mergePayload(&d, ["recs": r["exported"]!, "cleared": 12, "clearedBy": ["~kids": 7]]))
        return d
    }

    func testExport() {
        let st = SyncLocal(json: r["st"]!)
        XCTAssertEqual(json(SyncRecords.export(st, pkOf: pkOf)), r["exported"])
        XCTAssertEqual(json(SyncRecords.export(st, pkOf: pkOf, profileTag: SyncRecords.profileTag("kids"))), r["exportedKids"])
        XCTAssertEqual(SyncRecords.profileTag("main"), "")
    }

    func testMerge() {
        var d = merged()
        XCTAssertEqual(json(d), r["merged"])
        XCTAssertFalse(SyncRecords.mergePayload(&d, ["recs": r["exported"]!]), "the same again changes nothing")
        // a removal at the same moment wins
        XCTAssertTrue(SyncRecords.merge(&d, ["p|PK1|m5": SyncRecord(deletedAt: 90)]))
        XCTAssertTrue(d.recs["p|PK1|m5"]!.deleted)
    }

    func testApply() {
        let d = merged()
        let st = SyncLocal(json: r["st"]!)
        XCTAssertEqual(SyncRecords.apply(d, st, pidOf: ["PK1": "newid"], pkOf: ["newid": "PK1"]).json, r["applied"])
        XCTAssertEqual(SyncRecords.apply(d, SyncLocal(), pidOf: ["PK1": "newid"], pkOf: ["newid": "PK1"], profileTag: "~kids").json,
                       r["appliedKids"])
    }

    func testRemovals() {
        var d = merged()
        XCTAssertTrue(SyncRecords.markRemoved(&d, known: Array(d.recs.keys), current: ["p|PK1|m1": SyncRecord(v: nil, ts: 0)],
                                              pks: ["PK1"], now: 1000))
        XCTAssertEqual(json(d), r["removed"])
        d = merged()
        XCTAssertTrue(SyncRecords.markShowsRemoved(&d, gone: [["uid": "k3x9:s77", "ts": 70]], pkOf: pkOf, now: 2000))
        XCTAssertEqual(json(d), r["showGone"])
        d = merged()
        d.recs["p|PK1|old"] = SyncRecord(deletedAt: 1)
        SyncRecords.prune(&d, now: 1 + 91 * 86_400_000)
        XCTAssertEqual(json(d), r["pruned"])
    }
}

extension Array where Element == UInt8 {
    init(hex: String) {
        var out: [UInt8] = []
        var i = hex.startIndex
        while i < hex.endIndex {
            let j = hex.index(i, offsetBy: 2)
            out.append(UInt8(hex[i..<j], radix: 16)!)
            i = j
        }
        self = out
    }
}
