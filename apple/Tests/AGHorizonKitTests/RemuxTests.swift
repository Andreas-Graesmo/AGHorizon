import XCTest
@testable import AGHorizonKit

/// TSRemux against what the reference (a script checked with ffmpeg: the same frames and sound decode from both)
/// makes of the same segments, byte for byte
final class RemuxTests: XCTestCase {
    private func fixture(_ name: String) throws -> Data {
        let url = try XCTUnwrap(Bundle.module.url(forResource: name, withExtension: nil, subdirectory: "Fixtures"))
        return try Data(contentsOf: url)
    }

    private func check(_ name: String, tracks: String) throws {
        let ts = try fixture("\(name).ts")
        let r = try TSRemux(ts)
        XCTAssertEqual(r.summary, tracks)
        XCTAssertEqual(r.initSegment(), try fixture("\(name).init.mp4"), "\(name): init")
        XCTAssertEqual(r.fragment(ts, sequence: 7), try fixture("\(name).m4s"), "\(name): fragment")
    }

    func testHEVCwithAAC() throws { try check("hevc-aac", tracks: "H.265 192×108, AAC") }
    func testH264withAC3() throws { try check("h264-ac3", tracks: "H.264 192×108, AC-3") }
    func testHEVCwithEAC3() throws { try check("hevc-eac3", tracks: "H.265 192×108, E-AC-3") }

    func testNotTS() {
        XCTAssertThrowsError(try TSRemux(Data("#EXTM3U\n".utf8)))
    }

    func testPlaylistAsFMP4() {
        let base = URL(string: "http://prov.example/live/u/p/1.m3u8")!
        let text = "#EXTM3U\n#EXT-X-VERSION:3\n#EXT-X-TARGETDURATION:4\n#EXT-X-MEDIA-SEQUENCE:41\n#EXTINF:4.0,\nseg41.ts\n#EXTINF:4.0,\n/x/seg42.ts\n"
        let out = CastRelay.rewriteFMP4(text, base: base).components(separatedBy: "\n")
        XCTAssertEqual(out[1], "#EXT-X-VERSION:7")
        XCTAssertEqual(out[4], "#EXT-X-MAP:URI=\"i\"")
        XCTAssertEqual(out[6], "f?u=" + CastRelay.encode("http://prov.example/live/u/p/seg41.ts") + "&n=42")
        XCTAssertEqual(out[8], "f?u=" + CastRelay.encode("http://prov.example/x/seg42.ts") + "&n=43")
        XCTAssertEqual(CastRelay.segments(text, base: base).map(\.path), ["/live/u/p/seg41.ts", "/x/seg42.ts"])
    }
}
