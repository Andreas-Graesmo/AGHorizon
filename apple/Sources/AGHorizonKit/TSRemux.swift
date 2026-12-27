import Foundation

/// MPEG-TS segments repackaged as fragmented MP4, the picture and sound untouched (#84). Apple's players don't take
/// H.265 in MPEG-TS over HLS (a live channel then plays its sound over AirPlay, without a picture); in fragmented MP4
/// they do. CastRelay serves the stream's segments through this when the TV is an Apple TV.
///
///   let r = try TSRemux(firstSegment)    // the tracks, from a segment's parameter sets
///   r.initSegment()                       // EXT-X-MAP
///   r.fragment(segment, sequence: n)      // each segment
///
/// Video: H.265 (hvc1) and H.264 (avc1). Sound: AAC (ADTS), AC-3 and E-AC-3; another kind of sound is left out.
public final class TSRemux {
    public enum Failure: Error { case notTS, noVideo }

    public struct Track {
        public let codec: String   // hevc, h264, aac, ac3, eac3
        let video: Bool
        let id: Int
        let timescale: Int
        let entry: [UInt8]
        public let width: Int
        public let height: Int
        // video
        let paramTypes: Set<Int>
        let keyTypes: Set<Int>
        let hevc: Bool
        // sound
        let rate: Int
        let perFrame: Int
    }

    public let tracks: [Track]

    public init(_ first: Data) throws {
        guard let streams = Self.demux([UInt8](first)) else { throw Failure.notTS }
        var tracks: [Track] = []
        for s in streams where !s.pes.isEmpty {
            let id = tracks.count + 1
            let t: Track?
            switch s.kind {
            case "hevc": t = Self.hevcTrack(s.pes, id: id)
            case "h264": t = Self.h264Track(s.pes, id: id)
            default: t = Self.audioTrack(s.kind, s.pes, id: id)
            }
            if let t, !tracks.contains(where: { $0.video == t.video }) { tracks.append(t) }
        }
        guard tracks.contains(where: { $0.video }) else { throw Failure.noVideo }
        self.tracks = tracks
    }

    /// "H.265 1920×1080, AAC" for the log
    public var summary: String {
        tracks.map { t in
            let names = ["hevc": "H.265", "h264": "H.264", "aac": "AAC", "ac3": "AC-3", "eac3": "E-AC-3"]
            return (names[t.codec] ?? t.codec) + (t.video ? " \(t.width)×\(t.height)" : "")
        }.joined(separator: ", ")
    }

    // MARK: - MPEG-TS

    struct PES {
        let pts: Int
        let dts: Int
        let data: [UInt8]
    }

    struct Stream {
        let kind: String
        var pes: [PES]
    }

    static func demux(_ b: [UInt8]) -> [Stream]? {
        guard let start = (0..<min(188, b.count)).first(where: { i in b[i] == 0x47 && (i + 188 >= b.count || b[i + 188] == 0x47) })
        else { return nil }
        var pmt = Set<Int>()
        var streams: [Int: Stream] = [:]
        var order: [Int] = []
        var pes: [Int: [UInt8]] = [:]

        func flush(_ pid: Int) {
            if let p = pes[pid], p.count > 9, p[0] == 0, p[1] == 0, p[2] == 1 {
                let flags = p[7], hl = Int(p[8])
                if flags & 0x80 != 0, p.count >= 14, 9 + hl <= p.count {
                    let pts = ts33(p, 9)
                    let dts = flags & 0x40 != 0 && p.count >= 19 ? ts33(p, 14) : pts
                    streams[pid]?.pes.append(PES(pts: pts, dts: dts, data: Array(p[(9 + hl)...])))
                }
            }
            pes[pid] = nil
        }

        var i = start
        while i + 188 <= b.count {
            defer { i += 188 }
            guard b[i] == 0x47 else { continue }
            let pusi = b[i + 1] & 0x40 != 0
            let pid = Int(b[i + 1] & 0x1f) << 8 | Int(b[i + 2])
            let afc = (b[i + 3] >> 4) & 3
            var p = i + 4
            if afc & 2 != 0 { p += 1 + Int(b[i + 4]) }
            guard afc & 1 != 0, p < i + 188 else { continue }
            if pid == 0 || pmt.contains(pid) {
                guard pusi else { continue }
                let q = p + 1 + Int(b[p])
                guard q + 3 <= i + 188 else { continue }
                let table = b[q]
                let len = Int(b[q + 1] & 0x0f) << 8 | Int(b[q + 2])
                let end = min(i + 188, q + 3 + len - 4)
                if pid == 0, table == 0 {
                    var r = q + 8
                    while r + 4 <= end {
                        if (Int(b[r]) << 8 | Int(b[r + 1])) != 0 { pmt.insert(Int(b[r + 2] & 0x1f) << 8 | Int(b[r + 3])) }
                        r += 4
                    }
                } else if table == 2, q + 12 <= end {
                    var r = q + 12 + (Int(b[q + 10] & 0x0f) << 8 | Int(b[q + 11]))
                    while r + 5 <= end {
                        let st = b[r]
                        let epid = Int(b[r + 1] & 0x1f) << 8 | Int(b[r + 2])
                        let info = Int(b[r + 3] & 0x0f) << 8 | Int(b[r + 4])
                        var kind: String? = [0x1b: "h264", 0x24: "hevc", 0x0f: "aac", 0x81: "ac3", 0x87: "eac3"][st]
                        if st == 0x06 {
                            var j = r + 5
                            while j + 2 <= min(r + 5 + info, b.count) {
                                if b[j] == 0x6a { kind = "ac3" }
                                if b[j] == 0x7a { kind = "eac3" }
                                j += 2 + Int(b[j + 1])
                            }
                        }
                        if let kind, streams[epid] == nil {
                            streams[epid] = Stream(kind: kind, pes: [])
                            order.append(epid)
                        }
                        r += 5 + info
                    }
                }
                continue
            }
            if streams[pid] != nil {
                if pusi {
                    flush(pid)
                    pes[pid] = []
                }
                pes[pid]?.append(contentsOf: b[p..<(i + 188)])
            }
        }
        for pid in Array(pes.keys) { flush(pid) }
        return order.compactMap { streams[$0] }
    }

    static func ts33(_ p: [UInt8], _ o: Int) -> Int {
        Int((p[o] >> 1) & 7) << 30 | Int(p[o + 1]) << 22 | Int(p[o + 2] >> 1) << 15 | Int(p[o + 3]) << 7 | Int(p[o + 4] >> 1)
    }

    // MARK: - bits

    struct Bits {
        let b: [UInt8]
        var i = 0
        init(_ b: [UInt8]) { self.b = b }
        mutating func bit() -> Int {
            guard i >> 3 < b.count else { i += 1; return 0 }
            let v = Int(b[i >> 3] >> (7 - UInt8(i & 7))) & 1
            i += 1
            return v
        }
        mutating func bits(_ n: Int) -> Int {
            var v = 0
            for _ in 0..<n { v = v << 1 | bit() }
            return v
        }
        mutating func ue() -> Int {
            var z = 0
            while bit() == 0, z < 32 { z += 1 }
            return (1 << z) - 1 + bits(z)
        }
        mutating func se() -> Int {
            let k = ue()
            return k & 1 != 0 ? (k + 1) / 2 : -(k / 2)
        }
    }

    static func unescape(_ b: [UInt8]) -> [UInt8] {
        var out: [UInt8] = []
        out.reserveCapacity(b.count)
        var zeros = 0
        for x in b {
            if zeros >= 2, x == 3 { zeros = 0; continue }
            out.append(x)
            zeros = x == 0 ? zeros + 1 : 0
        }
        return out
    }

    /// Annex B (start codes) to NAL units
    static func nals(_ b: [UInt8]) -> [ArraySlice<UInt8>] {
        var out: [ArraySlice<UInt8>] = []
        var i = 0, start = -1
        let n = b.count
        while i + 3 <= n {
            if b[i] == 0, b[i + 1] == 0, b[i + 2] == 1 {
                if start >= 0 {
                    var e = i
                    while e > start, b[e - 1] == 0 { e -= 1 }
                    if e > start { out.append(b[start..<e]) }
                }
                i += 3
                start = i
            } else {
                i += 1
            }
        }
        if start >= 0, start < n { out.append(b[start..<n]) }
        return out
    }

    // MARK: - boxes

    static func u8(_ v: Int) -> [UInt8] { [UInt8(truncatingIfNeeded: v)] }
    static func u16(_ v: Int) -> [UInt8] { [UInt8(truncatingIfNeeded: v >> 8), UInt8(truncatingIfNeeded: v)] }
    static func u32(_ v: Int) -> [UInt8] {
        [UInt8(truncatingIfNeeded: v >> 24), UInt8(truncatingIfNeeded: v >> 16), UInt8(truncatingIfNeeded: v >> 8), UInt8(truncatingIfNeeded: v)]
    }
    static func u64(_ v: Int) -> [UInt8] { u32(v >> 32) + u32(v) }
    static func zeros(_ n: Int) -> [UInt8] { [UInt8](repeating: 0, count: n) }

    static func box(_ type: String, _ parts: [UInt8]...) -> [UInt8] {
        let body = parts.flatMap { $0 }
        return u32(8 + body.count) + Array(type.utf8) + body
    }

    static func full(_ type: String, _ version: Int, _ flags: Int, _ parts: [UInt8]...) -> [UInt8] {
        let body = parts.flatMap { $0 }
        return box(type, u32(version << 24 | flags), body)
    }

    static let matrix: [UInt8] = u32(0x00010000) + u32(0) + u32(0) + u32(0) + u32(0x00010000) + u32(0) + u32(0) + u32(0) + u32(0x40000000)

    static func videoEntry(_ fourcc: String, _ w: Int, _ h: Int, _ config: [UInt8]) -> [UInt8] {
        box(fourcc, zeros(6) + u16(1) + zeros(16) + u16(w) + u16(h) + u32(0x00480000) + u32(0x00480000)
            + u32(0) + u16(1) + zeros(32) + u16(0x18) + u16(0xffff), config)
    }

    // MARK: - video tracks

    static func hevcTrack(_ aus: [PES], id: Int) -> Track? {
        var vps: [UInt8]?, sps: [UInt8]?, pps: [UInt8]?
        for au in aus {
            for n in nals(au.data) {
                let t = Int(n[n.startIndex] >> 1) & 0x3f
                if t == 32, vps == nil { vps = Array(n) }
                if t == 33, sps == nil { sps = Array(n) }
                if t == 34, pps == nil { pps = Array(n) }
            }
            if vps != nil, sps != nil, pps != nil { break }
        }
        guard let vps, let sps, let pps else { return nil }
        let s = unescape(sps)
        guard s.count >= 16 else { return nil }
        var r = Bits(Array(s[2...]))
        _ = r.bits(4)
        let maxSub = r.bits(3)
        _ = r.bits(1)
        let ptl = Array(s[3..<15])
        _ = r.bits(96)
        var subProfile: [Int] = [], subLevel: [Int] = []
        for _ in 0..<maxSub { subProfile.append(r.bit()); subLevel.append(r.bit()) }
        if maxSub > 0 { for _ in maxSub..<8 { _ = r.bits(2) } }
        for k in 0..<maxSub {
            if subProfile[k] != 0 { _ = r.bits(88) }
            if subLevel[k] != 0 { _ = r.bits(8) }
        }
        _ = r.ue()
        let chroma = r.ue()
        if chroma == 3 { _ = r.bit() }
        var w = r.ue(), h = r.ue()
        if r.bit() != 0 {
            let cl = r.ue(), cr = r.ue(), ct = r.ue(), cb = r.ue()
            let sw = chroma == 1 || chroma == 2 ? 2 : 1, sh = chroma == 1 ? 2 : 1
            w -= (cl + cr) * sw
            h -= (ct + cb) * sh
        }
        let depthLuma = r.ue() + 8, depthChroma = r.ue() + 8
        var hvcc = u8(1) + ptl + u16(0xf000) + u8(0xfc) + u8(0xfc | chroma) + u8(0xf8 | (depthLuma - 8)) + u8(0xf8 | (depthChroma - 8))
        hvcc += u16(0) + u8(((maxSub + 1) << 3) | (1 << 2) | 3) + u8(3)
        for (t, n) in [(32, vps), (33, sps), (34, pps)] {
            hvcc += u8(0x80 | t) + u16(1) + u16(n.count) + n
        }
        return Track(codec: "hevc", video: true, id: id, timescale: 90000, entry: videoEntry("hvc1", w, h, box("hvcC", hvcc)),
                     width: w, height: h, paramTypes: [32, 33, 34, 35], keyTypes: Set(16...21), hevc: true, rate: 0, perFrame: 0)
    }

    static func h264Track(_ aus: [PES], id: Int) -> Track? {
        var sps: [UInt8]?, pps: [UInt8]?
        for au in aus {
            for n in nals(au.data) {
                let t = Int(n[n.startIndex] & 0x1f)
                if t == 7, sps == nil { sps = Array(n) }
                if t == 8, pps == nil { pps = Array(n) }
            }
            if sps != nil, pps != nil { break }
        }
        guard let sps, let pps, sps.count >= 4 else { return nil }
        var r = Bits(Array(unescape(sps)[1...]))
        let profile = r.bits(8)
        _ = r.bits(16)
        _ = r.ue()
        var chroma = 1
        if [100, 110, 122, 244, 44, 83, 86, 118, 128, 138, 139, 134, 135].contains(profile) {
            chroma = r.ue()
            if chroma == 3 { _ = r.bit() }
            _ = r.ue(); _ = r.ue(); _ = r.bit()
            if r.bit() != 0 {
                for k in 0..<(chroma != 3 ? 8 : 12) where r.bit() != 0 {
                    var last = 8, next = 8
                    for _ in 0..<(k < 6 ? 16 : 64) {
                        if next != 0 { next = ((last + r.se()) % 256 + 256) % 256 }
                        last = next == 0 ? last : next
                    }
                }
            }
        }
        _ = r.ue()
        let poc = r.ue()
        if poc == 0 {
            _ = r.ue()
        } else if poc == 1 {
            _ = r.bit(); _ = r.se(); _ = r.se()
            for _ in 0..<r.ue() { _ = r.se() }
        }
        _ = r.ue(); _ = r.bit()
        let wm = r.ue() + 1, hm = r.ue() + 1, frameMbs = r.bit()
        if frameMbs == 0 { _ = r.bit() }
        _ = r.bit()
        var w = wm * 16, h = hm * 16 * (2 - frameMbs)
        if r.bit() != 0 {
            let cl = r.ue(), cr = r.ue(), ct = r.ue(), cb = r.ue()
            let sw = chroma == 1 || chroma == 2 ? 2 : 1, sh = (chroma == 1 ? 2 : 1) * (2 - frameMbs)
            w -= (cl + cr) * sw
            h -= (ct + cb) * sh
        }
        let avcc = u8(1) + Array(sps[1..<4]) + u8(0xff) + u8(0xe1) + u16(sps.count) + sps + u8(1) + u16(pps.count) + pps
        return Track(codec: "h264", video: true, id: id, timescale: 90000, entry: videoEntry("avc1", w, h, box("avcC", avcc)),
                     width: w, height: h, paramTypes: [7, 8, 9], keyTypes: [5], hevc: false, rate: 0, perFrame: 0)
    }

    // MARK: - sound

    static let aacRates = [96000, 88200, 64000, 48000, 44100, 32000, 24000, 22050, 16000, 12000, 11025, 8000, 7350]
    static let ac3Rates = [48000, 44100, 32000]
    static let ac3Words: [[Int]] = [
        [64, 69, 96], [80, 87, 120], [96, 104, 144], [112, 121, 168], [128, 139, 192], [160, 174, 240], [192, 208, 288],
        [224, 243, 336], [256, 278, 384], [320, 348, 480], [384, 417, 576], [448, 487, 672], [512, 557, 768],
        [640, 696, 960], [768, 835, 1152], [896, 975, 1344], [1024, 1114, 1536], [1152, 1253, 1728], [1280, 1393, 1920]]
    static let acmodChannels = [2, 1, 2, 3, 3, 4, 4, 5]

    /// ADTS frames: (profile, rate index, channels, the raw frame)
    static func adts(_ d: [UInt8]) -> [(Int, Int, Int, ArraySlice<UInt8>)] {
        var out: [(Int, Int, Int, ArraySlice<UInt8>)] = []
        var i = 0
        while i + 7 <= d.count {
            guard d[i] == 0xff, d[i + 1] & 0xf0 == 0xf0 else { i += 1; continue }
            let profile = Int(d[i + 2] >> 6) + 1, sri = Int(d[i + 2] >> 2) & 0xf
            let ch = Int(d[i + 2] & 1) << 2 | Int(d[i + 3] >> 6)
            let len = Int(d[i + 3] & 3) << 11 | Int(d[i + 4]) << 3 | Int(d[i + 5] >> 5)
            let hl = d[i + 1] & 1 != 0 ? 7 : 9
            guard len >= hl, i + len <= d.count else { break }
            out.append((profile, sri, ch, d[(i + hl)..<(i + len)]))
            i += len
        }
        return out
    }

    static func ac3(_ d: [UInt8]) -> [ArraySlice<UInt8>] {
        var out: [ArraySlice<UInt8>] = []
        var i = 0
        while i + 7 <= d.count {
            guard d[i] == 0x0b, d[i + 1] == 0x77 else { i += 1; continue }
            let fscod = Int(d[i + 4] >> 6), code = Int(d[i + 4] & 0x3f)
            guard fscod != 3, code < 38 else { i += 1; continue }
            var words = ac3Words[code / 2][fscod]
            if fscod == 1, code & 1 != 0 { words += 1 }
            let len = words * 2
            guard i + len <= d.count else { break }
            out.append(d[i..<(i + len)])
            i += len
        }
        return out
    }

    static func eac3(_ d: [UInt8]) -> [ArraySlice<UInt8>] {
        var out: [ArraySlice<UInt8>] = []
        var i = 0
        while i + 6 <= d.count {
            guard d[i] == 0x0b, d[i + 1] == 0x77 else { i += 1; continue }
            let len = ((Int(d[i + 2] & 7) << 8 | Int(d[i + 3])) + 1) * 2
            guard i + len <= d.count else { break }
            out.append(d[i..<(i + len)])
            i += len
        }
        return out
    }

    /// AAC's configuration box, around its AudioSpecificConfig
    static func esds(_ asc: [UInt8]) -> [UInt8] {
        let dsi = u8(0x05) + u8(asc.count) + asc
        let dcd = u8(0x04) + u8(13 + dsi.count) + u8(0x40) + u8(0x15) + zeros(3) + u32(0) + u32(0) + dsi
        let sl = u8(0x06) + u8(1) + u8(2)
        let es = u8(0x03) + u8(3 + dcd.count + sl.count) + u16(1) + u8(0) + dcd + sl
        return full("esds", 0, 0, es)
    }

    /// AAC from its AudioSpecificConfig (a film's track), raw frames of 1024 samples
    static func aacTrack(asc: [UInt8], channels: Int, id: Int) -> Track? {
        guard asc.count >= 2 else { return nil }
        let sri = Int(asc[0] & 7) << 1 | Int(asc[1] >> 7)
        guard sri < aacRates.count else { return nil }
        let rate = aacRates[sri]
        let entry = box("mp4a", zeros(6) + u16(1) + zeros(8) + u16(channels) + u16(16) + u32(0) + u32(rate << 16), esds(asc))
        return Track(codec: "aac", video: false, id: id, timescale: rate, entry: entry, width: 0, height: 0,
                     paramTypes: [], keyTypes: [], hevc: false, rate: rate, perFrame: 1024)
    }

    static func audioTrack(_ kind: String, _ pes: [PES], id: Int) -> Track? {
        let data = pes[0].data
        let rate: Int, per: Int, chans: Int, fourcc: String, config: [UInt8]
        switch kind {
        case "aac":
            guard let f = adts(data).first, f.1 < aacRates.count else { return nil }
            rate = aacRates[f.1]
            per = 1024
            chans = f.2 == 0 ? 2 : f.2
            config = esds(u16(f.0 << 11 | f.1 << 7 | f.2 << 3))
            fourcc = "mp4a"
        case "ac3":
            guard let f = ac3(data).first.map({ Array($0) }) else { return nil }
            let fscod = Int(f[4] >> 6), code = Int(f[4] & 0x3f)
            var r = Bits(Array(f[5...]))
            let bsid = r.bits(5), bsmod = r.bits(3), acmod = r.bits(3)
            if acmod & 1 != 0, acmod != 1 { _ = r.bits(2) }
            if acmod & 4 != 0 { _ = r.bits(2) }
            if acmod == 2 { _ = r.bits(2) }
            let lfe = r.bit()
            rate = ac3Rates[fscod]
            per = 1536
            chans = acmodChannels[acmod] + lfe
            let v = fscod << 22 | bsid << 17 | bsmod << 14 | acmod << 11 | lfe << 10 | (code >> 1) << 5
            config = box("dac3", Array(u32(v)[1...]))
            fourcc = "ac-3"
        case "eac3":
            guard let f = eac3(data).first.map({ Array($0) }) else { return nil }
            var r = Bits(Array(f[2...]))
            _ = r.bits(2); _ = r.bits(3); _ = r.bits(11)
            let fscod = r.bits(2)
            let blocks: Int
            if fscod == 3 {
                let fscod2 = r.bits(2)
                guard fscod2 < 3 else { return nil }
                rate = [24000, 22050, 16000][fscod2]
                blocks = 6
            } else {
                blocks = [1, 2, 3, 6][r.bits(2)]
                rate = ac3Rates[fscod]
            }
            let acmod = r.bits(3), lfe = r.bit(), bsid = r.bits(5)
            per = 256 * blocks
            chans = acmodChannels[acmod] + lfe
            let dataRate = (f.count * 8 * rate / per) / 1000
            let sub = (fscod == 3 ? 0 : fscod) << 22 | bsid << 17 | acmod << 9 | lfe << 8
            config = box("dec3", u16(dataRate << 3) + Array(u32(sub)[1...]))
            fourcc = "ec-3"
        default:
            return nil
        }
        let entry = box(fourcc, zeros(6) + u16(1) + zeros(8) + u16(chans) + u16(16) + u32(0) + u32(rate << 16), config)
        return Track(codec: kind, video: false, id: id, timescale: rate, entry: entry, width: 0, height: 0,
                     paramTypes: [], keyTypes: [], hevc: false, rate: rate, perFrame: per)
    }

    // MARK: - samples

    struct Sample {
        var dts: Int
        var cto: Int
        var data: [UInt8]
        var key: Bool
        var duration = 0
    }

    func samples(_ t: Track, _ pes: [PES]) -> [Sample] {
        var out: [Sample] = []
        if t.video {
            for au in pes {
                var key = false
                var body: [UInt8] = []
                for n in Self.nals(au.data) {
                    let type = t.hevc ? Int(n[n.startIndex] >> 1) & 0x3f : Int(n[n.startIndex] & 0x1f)
                    if t.keyTypes.contains(type) { key = true }
                    if t.paramTypes.contains(type) { continue }
                    body += Self.u32(n.count)
                    body += n
                }
                if !body.isEmpty { out.append(Sample(dts: au.dts, cto: au.pts - au.dts, data: body, key: key)) }
            }
        } else {
            for p in pes {
                let base = p.pts * t.rate / 90000
                let frames: [ArraySlice<UInt8>]
                switch t.codec {
                case "aac": frames = Self.adts(p.data).map { $0.3 }
                case "ac3": frames = Self.ac3(p.data)
                default:
                    // E-AC-3: an independent frame with the dependent frames after it is one sample
                    var joined: [ArraySlice<UInt8>] = []
                    for f in Self.eac3(p.data) {
                        if f[f.startIndex + 2] >> 6 == 1, let last = joined.last {
                            joined[joined.count - 1] = ArraySlice(Array(last) + Array(f))
                        } else {
                            joined.append(f)
                        }
                    }
                    frames = joined
                }
                for (k, f) in frames.enumerated() {
                    out.append(Sample(dts: base + k * t.perFrame, cto: 0, data: Array(f), key: true))
                }
            }
        }
        Self.setDurations(&out, last: t.video ? 3600 : t.perFrame)
        return out
    }

    /// each sample lasts until the next; the last as long as the one before it
    static func setDurations(_ out: inout [Sample], last: Int) {
        for k in out.indices {
            if k + 1 < out.count {
                out[k].duration = out[k + 1].dts - out[k].dts
            } else {
                out[k].duration = k > 0 ? out[k - 1].duration : last
            }
        }
    }

    // MARK: - out

    public func initSegment() -> Data { Self.initSegment(tracks) }

    static func initSegment(_ tracks: [Track]) -> Data {
        typealias S = TSRemux
        let ftyp = S.box("ftyp", Array("iso6".utf8) + S.u32(0) + Array("iso6mp41".utf8))
        let mvhd = S.full("mvhd", 0, 0, S.u32(0) + S.u32(0) + S.u32(1000) + S.u32(0) + S.u32(0x00010000) + S.u16(0x0100)
                          + S.zeros(10) + S.matrix + S.zeros(24) + S.u32(tracks.count + 1))
        var traks: [UInt8] = []
        for t in tracks {
            let tkhd = S.full("tkhd", 0, 3, S.u32(0) + S.u32(0) + S.u32(t.id) + S.u32(0) + S.u32(0) + S.zeros(8) + S.u16(0) + S.u16(0)
                              + S.u16(t.video ? 0 : 0x0100) + S.u16(0) + S.matrix + S.u32(t.width << 16) + S.u32(t.height << 16))
            let mdhd = S.full("mdhd", 0, 0, S.u32(0) + S.u32(0) + S.u32(t.timescale) + S.u32(0) + S.u16(0x55c4) + S.u16(0))
            let hdlr = S.full("hdlr", 0, 0, S.u32(0) + Array((t.video ? "vide" : "soun").utf8) + S.zeros(12)
                              + Array((t.video ? "VideoHandler" : "SoundHandler").utf8) + [0])
            let xmhd = t.video ? S.full("vmhd", 0, 1, S.zeros(8)) : S.full("smhd", 0, 0, S.u32(0))
            let dinf = S.box("dinf", S.full("dref", 0, 0, S.u32(1), S.full("url ", 0, 1)))
            let stbl = S.box("stbl", S.full("stsd", 0, 0, S.u32(1), t.entry), S.full("stts", 0, 0, S.u32(0)),
                             S.full("stsc", 0, 0, S.u32(0)), S.full("stsz", 0, 0, S.u32(0) + S.u32(0)), S.full("stco", 0, 0, S.u32(0)))
            traks += S.box("trak", tkhd, S.box("mdia", mdhd, hdlr, S.box("minf", xmhd, dinf, stbl)))
        }
        let mvex = S.box("mvex", tracks.flatMap { S.full("trex", 0, 0, S.u32($0.id) + S.u32(1) + S.u32(0) + S.u32(0) + S.u32(0)) })
        return Data(ftyp + S.box("moov", mvhd, traks, mvex))
    }

    /// One segment as a fragment (moof + mdat); nil when it holds nothing of the tracks
    public func fragment(_ segment: Data, sequence: Int) -> Data? {
        typealias S = TSRemux
        guard let streams = S.demux([UInt8](segment)) else { return nil }
        var per: [(Track, [Sample])] = []
        for t in tracks {
            let pes = streams.first { $0.kind == t.codec }?.pes ?? []
            let s = samples(t, pes)
            if !s.isEmpty { per.append((t, s)) }
        }
        return S.fragment(per, sequence: sequence)
    }

    /// moof + mdat for the samples of each track, their durations set
    static func fragment(_ per: [(Track, [Sample])], sequence: Int) -> Data? {
        typealias S = TSRemux
        guard !per.isEmpty else { return nil }
        func moof(_ offsets: [Int]) -> [UInt8] {
            var trafs: [UInt8] = []
            for ((t, s), off) in zip(per, offsets) {
                var rows: [UInt8] = []
                rows.reserveCapacity(s.count * 16)
                for x in s {
                    rows += S.u32(x.duration) + S.u32(x.data.count) + S.u32(x.key ? 0x02000000 : 0x01010000) + S.u32(x.cto)
                }
                let trun = S.full("trun", 1, 0x000f01, S.u32(s.count) + S.u32(off) + rows)
                let tfhd = S.full("tfhd", 0, 0x020000, S.u32(t.id))
                let tfdt = S.full("tfdt", 1, 0, S.u64(s[0].dts))
                trafs += S.box("traf", tfhd, tfdt, trun)
            }
            return S.box("moof", S.full("mfhd", 0, 0, S.u32(sequence)), trafs)
        }
        let size = moof([Int](repeating: 0, count: per.count)).count
        var offsets: [Int] = []
        var o = size + 8
        for (_, s) in per {
            offsets.append(o)
            o += s.reduce(0) { $0 + $1.data.count }
        }
        var out = moof(offsets)
        let body = o - size - 8
        out += S.u32(8 + body) + Array("mdat".utf8)
        out.reserveCapacity(out.count + body)
        for (_, s) in per { for x in s { out += x.data } }
        return Data(out)
    }
}
