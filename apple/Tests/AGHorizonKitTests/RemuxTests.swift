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

/// MKVRemux against the reference's output for the same films (ffmpeg decodes the same frames and sound from both)
final class MKVRemuxTests: XCTestCase {
    private func fixture(_ name: String) throws -> Data {
        let url = try XCTUnwrap(Bundle.module.url(forResource: name, withExtension: nil, subdirectory: "Fixtures"))
        return try Data(contentsOf: url)
    }

    private func check(_ name: String, summary: String, cuesAt: Int, segments: [MKVRemux.Segment]) throws {
        let film = try fixture("\(name).mkv")
        let m = try MKVRemux(head: film.prefix(1 << 20))
        XCTAssertEqual(m.cuesAt, cuesAt)
        let segs = m.segments(cues: film[cuesAt...], from: cuesAt, fileSize: film.count)
        XCTAssertEqual(segs.map(\.start), segments.map(\.start))
        XCTAssertEqual(segs.map(\.end), segments.map(\.end))
        for (a, b) in zip(segs, segments) { XCTAssertEqual(a.seconds, b.seconds, accuracy: 0.001) }
        XCTAssertTrue(m.prepare(film[segs[0].start..<segs[0].end]))
        XCTAssertEqual(m.summary, summary)
        XCTAssertEqual(m.initSegment(), try fixture("\(name).init.mp4"), "\(name): init")
        XCTAssertEqual(m.fragment(film[segs[1].start..<segs[1].end], sequence: 2), try fixture("\(name).m4s"), "\(name): fragment")
    }

    func testHEVCwithEAC3() throws {
        try check("film-hevc-eac3", summary: "H.265 192×108, E-AC-3", cuesAt: 227424,
                  segments: [.init(start: 3106, end: 149641, seconds: 4), .init(start: 149641, end: 227551, seconds: 2)])
    }

    func testH264withAAC() throws {
        try check("film-h264-aac", summary: "H.264 192×108, AAC", cuesAt: 149483,
                  segments: [.init(start: 751, end: 99562, seconds: 4), .init(start: 99562, end: 149604, seconds: 2.023)])
    }

    func testLacing() {
        // a block of track 2 at +10 with EBML lacing: frames of 3, 5 and 2 bytes
        var b: [UInt8] = [0x82, 0x00, 0x0a, 0x86, 0x02, 0x83, 0xc1]   // track 2, time 10, keyframe + EBML lacing, 3 frames
        // sizes: 3, then 5 - 3 = +2 as a signed 1-byte size (2 + 63 = 65 -> 0xc1)
        b += [1, 2, 3, 4, 5, 6, 7, 8, 9, 10]
        let x = MKVRemux.block(b, 0, b.count, 100, nil)
        XCTAssertEqual(x?.track, 2)
        XCTAssertEqual(x?.time, 110)
        XCTAssertEqual(x?.frames.map { Array($0) }, [[1, 2, 3], [4, 5, 6, 7, 8], [9, 10]])
        // Xiph: 2 frames, the first 300 bytes (255 + 45)
        var y: [UInt8] = [0x81, 0x00, 0x00, 0x82, 0x01, 0xff, 0x2d]
        y += [UInt8](repeating: 7, count: 300) + [8, 8]
        XCTAssertEqual(MKVRemux.block(y, 0, y.count, 0, nil)?.frames.map(\.count), [300, 2])
    }

    func testPlaylist() {
        let p = MKVRemux.playlist([.init(start: 0, end: 10, seconds: 4), .init(start: 10, end: 20, seconds: 2.5)])
        XCTAssertTrue(p.contains("#EXT-X-TARGETDURATION:4\n"))
        XCTAssertTrue(p.contains("#EXT-X-MAP:URI=\"i\"\n#EXTINF:4.000,\nk?n=0\n#EXTINF:2.500,\nk?n=1\n#EXT-X-ENDLIST"))
    }
}
