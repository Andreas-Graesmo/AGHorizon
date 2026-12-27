#if canImport(Network)
import XCTest
@testable import AGHorizonKit

final class CastTests: XCTestCase {
    func testMessageRoundTrip() {
        let m = CastMessage(source: "sender-agh", dest: "receiver-0", ns: "urn:x-cast:com.google.cast.receiver",
                            payload: #"{"type":"GET_STATUS","requestId":1}"#)
        let wire = m.encoded()
        let n = wire.prefix(4).reduce(0) { $0 << 8 | Int($1) }
        XCTAssertEqual(n, wire.count - 4)
        XCTAssertEqual(CastMessage.decode(wire.dropFirst(4)), m)
    }

    func testDecodeSkipsBinary() {
        // field 7 (payload_binary) and a long string: skipped, and the rest read
        var b = Data([0x08, 0x00, 0x22, 0x01, 0x61])   // version 0, namespace "a"
        b.append(contentsOf: [0x3a, 0x02, 0xff, 0x00])   // payload_binary
        let m = CastMessage.decode(b)
        XCTAssertEqual(m?.ns, "a")
        XCTAssertNil(CastMessage.decode(Data([0x22, 0x05, 0x61])))   // cut short
    }

    func testStatus() {
        var st = CastStatus()
        var app: (transport: String, session: String)?
        var media: Int?
        var joined: String?
        CastSession.apply(["type": "RECEIVER_STATUS", "status": ["applications": [["appId": "CC1AD845", "transportId": "t1", "sessionId": "s1"]], "volume": ["level": 0.5, "muted": false]]],
                          ns: CastSession.nsReceiver, from: "receiver-0", to: &st, app: &app, mediaSession: &media, joined: &joined)
        XCTAssertEqual(app?.transport, "t1")
        XCTAssertEqual(st.volume, 0.5)
        CastSession.apply(["type": "MEDIA_STATUS", "status": [["mediaSessionId": 3, "playerState": "PLAYING", "currentTime": 12.5, "media": ["duration": 100.0]]]],
                          ns: CastSession.nsMedia, from: "t1", to: &st, app: &app, mediaSession: &media, joined: &joined)
        XCTAssertEqual(media, 3)
        XCTAssertEqual(st.state, "PLAYING")
        XCTAssertEqual(st.duration, 100)
        XCTAssertGreaterThanOrEqual(st.now, 12.5)
        // our player closed on the TV
        CastSession.apply(["type": "RECEIVER_STATUS", "status": ["applications": []]],
                          ns: CastSession.nsReceiver, from: "receiver-0", to: &st, app: &app, mediaSession: &media, joined: &joined)
        XCTAssertNil(app)
        XCTAssertEqual(st.state, "IDLE")
        XCTAssertEqual(st.idleReason, "CANCELLED")
    }

    func testContentType() {
        XCTAssertEqual(CastSession.contentType(URL(string: "http://x/live/1.m3u8?t=2")!), "application/x-mpegURL")
        XCTAssertEqual(CastSession.contentType(URL(string: "http://x/movie/9.mkv")!), "video/x-matroska")
        XCTAssertNil(CastSession.contentType(URL(string: "http://x/live/1.ts")!))
    }

    func testPlaylistRewrite() {
        let base = URL(string: "http://prov.example/live/u/p/1.m3u8")!
        let master = "#EXTM3U\n#EXT-X-STREAM-INF:BANDWIDTH=1\nhi/index.m3u8\n#EXT-X-MEDIA:TYPE=AUDIO,URI=\"a/aud.m3u8\"\n"
        let out = CastRelay.rewrite(master, base: base).components(separatedBy: "\n")
        XCTAssertEqual(out[2], "p.m3u8?u=" + CastRelay.encode("http://prov.example/live/u/p/hi/index.m3u8"))
        XCTAssertTrue(out[3].contains("URI=\"p.m3u8?u=" + CastRelay.encode("http://prov.example/live/u/p/a/aud.m3u8") + "\""))
        let media = "#EXTM3U\r\n#EXT-X-KEY:METHOD=AES-128,URI=\"https://k.example/key\"\r\n#EXTINF:4,\r\n/seg/1.ts?x=1\r\n"
        let m = CastRelay.rewrite(media, base: base).components(separatedBy: "\n")
        XCTAssertTrue(m[1].contains("URI=\"s?u=" + CastRelay.encode("https://k.example/key") + "\""))
        XCTAssertEqual(m[3], "s?u=" + CastRelay.encode("http://prov.example/seg/1.ts?x=1"))
    }

    func testTSFormats() {
        func packet(pid: Int, _ section: [UInt8]) -> [UInt8] {
            var p: [UInt8] = [0x47, 0x40 | UInt8(pid >> 8), UInt8(pid & 0xff), 0x10, 0x00] + section
            p += [UInt8](repeating: 0xff, count: 188 - p.count)
            return p
        }
        // PAT: program 1 -> PMT on PID 0x100
        let pat: [UInt8] = [0x00, 0xb0, 0x0d, 0x00, 0x01, 0xc1, 0x00, 0x00, 0x00, 0x01, 0xe1, 0x00, 0, 0, 0, 0]
        // PMT: PCR PID, no program info; H.265 video on 0x101, AAC on 0x102, AC-3 (DVB descriptor) on 0x103
        let es: [UInt8] = [0x24, 0xe1, 0x01, 0xf0, 0x00, 0x0f, 0xe1, 0x02, 0xf0, 0x00, 0x06, 0xe1, 0x03, 0xf0, 0x02, 0x6a, 0x00]
        let len = 9 + es.count + 4
        let pmt: [UInt8] = [0x02, 0xb0, UInt8(len), 0x00, 0x01, 0xc1, 0x00, 0x00, 0xe1, 0x01, 0xf0, 0x00] + es + [0, 0, 0, 0]
        let ts = Data(packet(pid: 0, pat) + packet(pid: 0x100, pmt))
        XCTAssertEqual(CastRelay.tsFormats(ts), "H.265 video, AAC + AC-3 sound")
        XCTAssertNil(CastRelay.tsFormats(Data(packet(pid: 0, pat))))   // no map yet
        XCTAssertNil(CastRelay.tsFormats(Data("not a stream".utf8)))
    }

    func testSRTtoVTT() {
        let srt = "\u{feff}1\r\n00:00:01,500 --> 00:00:03,000\r\nHello\r\n\r\n2\r\n00:00:04,000 --> 00:00:05,250\r\n42\r\nthere\r\n"
        let v = CastRelay.vtt(fromSRT: srt).components(separatedBy: "\n")
        XCTAssertEqual(v[0], "WEBVTT")
        XCTAssertEqual(v[2], "00:00:01.500 --> 00:00:03.000")
        XCTAssertEqual(v[3], "Hello")
        XCTAssertTrue(v.contains("00:00:04.000 --> 00:00:05.250"))
        XCTAssertTrue(v.contains("42"))   // a line of text that is a number stays
        XCTAssertFalse(v.contains("2"))
    }

    func testRelayServesPlaylistAndRefusesOthers() async throws {
        let relay = CastRelay()
        // the provider: a data-less server isn't needed for the 404s
        guard let u = await relay.url(for: URL(string: "http://127.0.0.1:9/x.m3u8")!, ua: "UA", host: "127.0.0.1") else {
            return XCTFail("no address")
        }
        XCTAssertTrue(u.absoluteString.contains("/p.m3u8?u="))
        var wrong = URLComponents(url: u, resolvingAgainstBaseURL: false)!
        wrong.path = "/c/0000/p.m3u8"
        let (_, r1) = try await URLSession.shared.data(from: wrong.url!)
        XCTAssertEqual((r1 as? HTTPURLResponse)?.statusCode, 404)
        // the provider unreachable: 502, with CORS for a Chromecast
        let (_, r2) = try await URLSession.shared.data(from: u)
        let h = r2 as? HTTPURLResponse
        XCTAssertEqual(h?.statusCode, 502)
        XCTAssertEqual(h?.value(forHTTPHeaderField: "Access-Control-Allow-Origin"), "*")
        // a subtitle beside it
        let t = try XCTUnwrap(relay.text("WEBVTT\n", number: 1))
        let (body, r4) = try await URLSession.shared.data(from: t)
        XCTAssertEqual((r4 as? HTTPURLResponse)?.value(forHTTPHeaderField: "Content-Type"), "text/vtt; charset=utf-8")
        XCTAssertEqual(String(decoding: body, as: UTF8.self), "WEBVTT\n")
        relay.stop()
        let (_, r3) = try await URLSession.shared.data(from: u)
        XCTAssertEqual((r3 as? HTTPURLResponse)?.statusCode, 404)
    }
}
#endif
