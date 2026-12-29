import Foundation

/// A Matroska film (MKV) as HLS with fragmented MP4, the picture and sound untouched (#84): what an Apple TV plays
/// over AirPlay, which it can't with the MKV itself. The film is read in byte ranges from the provider:
///
///   let m = try MKVRemux(head: firstMegabyte)      // its tracks, and where its index (cues) is
///   m.segments(cues: indexBytes, from: m.cuesAt!, fileSize: size)   // the playlist's segments, as byte ranges
///   m.prepare(firstSegmentBytes)                   // AC-3 / E-AC-3: their settings come from a frame
///   m.initSegment(), m.fragment(segmentBytes, sequence: n)
///
/// Video: H.265 and H.264. Sound: the default track of AAC, AC-3 or E-AC-3 (else the first of them).
public final class MKVRemux {
    public enum Failure: Error { case notMKV, noVideo, noSound }

    /// One segment of the playlist: bytes [start, end) of the file, and how long it plays
    public struct Segment: Equatable {
        public let start: Int
        public let end: Int
        public let seconds: Double
    }

    struct Entry {
        var number = 0
        var type = 0
        var codec = ""
        var priv: [UInt8] = []
        var width = 0
        var height = 0
        var rate = 0
        var channels = 2
        var isDefault = true
    }

    /// Every time is moved on by this (90 kHz): a picture's decode time may then come before its presentation time
    /// (B-frames) without an offset below zero. Sound moves with it.
    static let delay = 45000

    private(set) var scale = 1_000_000   // nanoseconds per tick
    private(set) var duration = 0.0      // ticks
    private(set) var segmentStart = 0
    public private(set) var cuesAt: Int?
    let video: Entry
    let sound: Entry?
    private(set) var tracks: [TSRemux.Track] = []
    /// the sound track's settings come from a frame of it (AC-3, E-AC-3): until then, nil
    private var soundTrack: TSRemux.Track?

    public init(head: Data) throws {
        let b = [UInt8](head)
        var entries: [Entry] = []
        var found = false
        for (eid, ds, de) in Self.elements(b, 0, b.count) where eid == Self.segmentID {
            found = true
            segmentStart = ds
            loop: for (cid, cs, ce) in Self.elements(b, ds, b.count) {
                switch cid {
                case Self.seekHeadID:
                    for (sid, ss, se) in Self.elements(b, cs, ce) where sid == 0x4DBB {
                        var what: Int?, pos: Int?
                        for (k, ks, ke) in Self.elements(b, ss, se) {
                            if k == 0x53AB { what = Self.uint(b, ks, ke) }
                            if k == 0x53AC { pos = Self.uint(b, ks, ke) }
                        }
                        if what == Self.cuesID, let pos { cuesAt = ds + pos }
                    }
                case Self.infoID:
                    for (k, s, e) in Self.elements(b, cs, ce) {
                        if k == 0x2AD7B1 { scale = Self.uint(b, s, e) }
                        if k == 0x4489 { duration = Self.float(b, s, e) }
                    }
                case Self.tracksID:
                    for (tid, ts, te) in Self.elements(b, cs, ce) where tid == 0xAE {
                        entries.append(Self.entry(b, ts, te))
                    }
                case Self.clusterID:
                    break loop
                default:
                    break
                }
            }
            _ = de
            break
        }
        guard found else { throw Failure.notMKV }
        guard let v = entries.first(where: { $0.type == 1 && ($0.codec == "V_MPEGH/ISO/HEVC" || $0.codec == "V_MPEG4/ISO/AVC") }),
              v.width > 0, v.height > 0, !v.priv.isEmpty else { throw Failure.noVideo }
        let sounds = entries.filter { e in e.type == 2 && ["A_AAC", "A_AC3", "A_EAC3"].contains(String(e.codec.split(separator: "/").first ?? "")) }
        guard let s = sounds.first(where: { $0.isDefault }) ?? sounds.first else { throw Failure.noSound }
        video = v
        sound = s
        let hevc = v.codec == "V_MPEGH/ISO/HEVC"
        let config = TSRemux.box(hevc ? "hvcC" : "avcC", v.priv)
        tracks = [TSRemux.Track(codec: hevc ? "hevc" : "h264", video: true, id: 1, timescale: 90000,
                                entry: TSRemux.videoEntry(hevc ? "hvc1" : "avc1", v.width, v.height, config),
                                width: v.width, height: v.height, paramTypes: [], keyTypes: [], hevc: hevc, rate: 0, perFrame: 0)]
        if s.codec.hasPrefix("A_AAC"), let t = TSRemux.aacTrack(asc: s.priv, channels: s.channels, id: 2) {
            soundTrack = t
            tracks.append(t)
        }
    }

    /// "H.265 3840×2160, E-AC-3" for the log
    public var summary: String {
        let v = video.codec == "V_MPEGH/ISO/HEVC" ? "H.265" : "H.264"
        let names = ["A_AAC": "AAC", "A_AC3": "AC-3", "A_EAC3": "E-AC-3"]
        let s = sound.map { names[String($0.codec.split(separator: "/").first ?? "")] ?? $0.codec } ?? "no sound"
        return "\(v) \(video.width)×\(video.height), \(s)"
    }

    /// The film's length in seconds
    public var seconds: Double { duration * Double(scale) / 1e9 }

    /// division rounding down, below zero too (a sound block may start a moment before the picture)
    static func floorDiv(_ a: Int, _ b: Int) -> Int { a >= 0 ? a / b : -((-a + b - 1) / b) }

    // MARK: - EBML

    static let segmentID = 0x18538067, seekHeadID = 0x114D9B74, infoID = 0x1549A966, tracksID = 0x1654AE6B
    static let cuesID = 0x1C53BB6B, clusterID = 0x1F43B675

    /// a size: (value, its length); -1 for an unknown size
    static func vint(_ b: [UInt8], _ i: Int) -> (Int, Int)? {
        guard i < b.count else { return nil }
        let first = b[i]
        var len = 1
        var mask: UInt8 = 0x80
        while len <= 8, first & mask == 0 { mask >>= 1; len += 1 }
        guard len <= 8, i + len <= b.count else { return nil }
        var v = Int(first & (mask &- 1))
        for k in 1..<len { v = v << 8 | Int(b[i + k]) }
        if v == (1 << (7 * len)) - 1 { v = -1 }
        return (v, len)
    }

    /// an element's ID (with its marker): (id, its length)
    static func id(_ b: [UInt8], _ i: Int) -> (Int, Int)? {
        guard i < b.count else { return nil }
        let first = b[i]
        var len = 1
        var mask: UInt8 = 0x80
        while len <= 4, first & mask == 0 { mask >>= 1; len += 1 }
        guard len <= 4, i + len <= b.count else { return nil }
        var v = 0
        for k in 0..<len { v = v << 8 | Int(b[i + k]) }
        return (v, len)
    }

    /// (id, data start, data end) of the elements in [start, end); one running past end is cut there
    static func elements(_ b: [UInt8], _ start: Int, _ end: Int) -> [(Int, Int, Int)] {
        var out: [(Int, Int, Int)] = []
        var i = start
        while i < end, i + 2 <= b.count {
            guard let (eid, l1) = id(b, i), let (size, l2) = vint(b, i + l1) else { break }
            let ds = i + l1 + l2
            let de = size < 0 ? end : min(ds + size, end)
            out.append((eid, ds, de))
            if size < 0 { break }
            i = ds + size
        }
        return out
    }

    static func uint(_ b: [UInt8], _ s: Int, _ e: Int) -> Int {
        var v = 0
        for k in s..<min(e, b.count) { v = v << 8 | Int(b[k]) }
        return v
    }

    static func float(_ b: [UInt8], _ s: Int, _ e: Int) -> Double {
        var bits: UInt64 = 0
        for k in s..<min(e, b.count) { bits = bits << 8 | UInt64(b[k]) }
        return e - s == 4 ? Double(Float(bitPattern: UInt32(truncatingIfNeeded: bits))) : Double(bitPattern: bits)
    }

    static func entry(_ b: [UInt8], _ s: Int, _ e: Int) -> Entry {
        var t = Entry()
        for (k, ks, ke) in elements(b, s, e) {
            switch k {
            case 0xD7: t.number = uint(b, ks, ke)
            case 0x83: t.type = uint(b, ks, ke)
            case 0x86: t.codec = String(decoding: b[ks..<ke].filter { $0 != 0 }, as: UTF8.self)
            case 0x63A2: t.priv = Array(b[ks..<ke])
            case 0x88: t.isDefault = uint(b, ks, ke) != 0
            case 0xE0:
                for (v, vs, ve) in elements(b, ks, ke) {
                    if v == 0xB0 { t.width = uint(b, vs, ve) }
                    if v == 0xBA { t.height = uint(b, vs, ve) }
                }
            case 0xE1:
                for (a, s2, e2) in elements(b, ks, ke) {
                    if a == 0xB5 { t.rate = Int(float(b, s2, e2)) }
                    if a == 0x9F { t.channels = uint(b, s2, e2) }
                }
            default: break
            }
        }
        return t
    }

    // MARK: - the playlist

    /// The cue points of the picture's track in `cues` (the file's bytes from `from`): (time in ticks, position)
    func cuePoints(_ cues: [UInt8], from: Int) -> [(Int, Int)] {
        var out: [(Int, Int)] = []
        for (cid, ds, de) in Self.elements(cues, 0, cues.count) where cid == Self.cuesID {
            for (pid, ps, pe) in Self.elements(cues, ds, de) where pid == 0xBB {
                var t: Int?, pos: Int?, track: Int?
                for (k, s, e) in Self.elements(cues, ps, pe) {
                    if k == 0xB3 { t = Self.uint(cues, s, e) }
                    if k == 0xB7 {
                        for (c, cs, ce) in Self.elements(cues, s, e) {
                            if c == 0xF7 { track = Self.uint(cues, cs, ce) }
                            if c == 0xF1 { pos = Self.uint(cues, cs, ce) }
                        }
                    }
                }
                if let t, let pos, track == nil || track == video.number { out.append((t, segmentStart + pos)) }
            }
        }
        _ = from
        return out
    }

    /// The playlist's segments: runs of cue points of at least `target` seconds, as byte ranges of the file
    public func segments(cues: Data, from: Int, fileSize: Int, target: Double = 4) -> [Segment] {
        let points = cuePoints([UInt8](cues), from: from)
        let s = Double(scale) / 1e9
        var out: [Segment] = []
        var i = 0
        while i < points.count {
            var j = i + 1
            while j < points.count, Double(points[j].0 - points[i].0) * s < target { j += 1 }
            let stop = j < points.count ? points[j].1 : fileSize
            let end = j < points.count ? Double(points[j].0) : duration
            out.append(Segment(start: points[i].1, end: stop, seconds: (end - Double(points[i].0)) * s))
            i = j
        }
        return out
    }

    /// An HLS playlist (version 7, VOD) of the segments: i the init segment, k?n=<index> each segment
    public static func playlist(_ segments: [Segment]) -> String {
        let target = Int((segments.map(\.seconds).max() ?? 4).rounded(.up))
        var out = ["#EXTM3U", "#EXT-X-VERSION:7", "#EXT-X-TARGETDURATION:\(max(1, target))", "#EXT-X-PLAYLIST-TYPE:VOD",
                   "#EXT-X-INDEPENDENT-SEGMENTS", "#EXT-X-MAP:URI=\"i\""]
        for (n, s) in segments.enumerated() {
            out.append(String(format: "#EXTINF:%.3f,", s.seconds))
            out.append("k?n=\(n)")
        }
        out.append("#EXT-X-ENDLIST")
        return out.joined(separator: "\n") + "\n"
    }

    // MARK: - blocks

    struct Block {
        let track: Int
        let time: Int
        let key: Bool
        let frames: [ArraySlice<UInt8>]
    }

    static func blocks(_ b: [UInt8]) -> [Block] {
        var out: [Block] = []
        for (cid, ds, de) in elements(b, 0, b.count) where cid == clusterID {
            var base = 0
            for (k, s, e) in elements(b, ds, de) {
                switch k {
                case 0xE7: base = uint(b, s, e)
                case 0xA3: if let x = block(b, s, e, base, nil) { out.append(x) }
                case 0xA0:
                    var key = true
                    var blk: (Int, Int)?
                    for (g, gs, ge) in elements(b, s, e) {
                        if g == 0xA1 { blk = (gs, ge) }
                        if g == 0xFB { key = false }
                    }
                    if let blk, let x = block(b, blk.0, blk.1, base, key) { out.append(x) }
                default: break
                }
            }
        }
        return out
    }

    static func block(_ b: [UInt8], _ s: Int, _ e: Int, _ base: Int, _ key: Bool?) -> Block? {
        guard let (track, l) = vint(b, s) else { return nil }
        var i = s + l
        guard i + 3 <= e else { return nil }
        let rel = Int(Int16(bitPattern: UInt16(b[i]) << 8 | UInt16(b[i + 1])))
        let flags = b[i + 2]
        i += 3
        let lacing = Int(flags >> 1) & 3
        var frames: [ArraySlice<UInt8>] = []
        if lacing == 0 {
            frames = [b[i..<e]]
        } else {
            guard i < e else { return nil }
            let n = Int(b[i]) + 1
            i += 1
            var sizes: [Int] = []
            if lacing == 1 {   // Xiph
                for _ in 0..<(n - 1) {
                    var v = 0
                    while i < e {
                        let x = Int(b[i])
                        i += 1
                        v += x
                        if x != 255 { break }
                    }
                    sizes.append(v)
                }
            } else if lacing == 3 {   // EBML
                guard let (first, l1) = vint(b, i) else { return nil }
                i += l1
                var v = first
                sizes.append(v)
                for _ in 0..<max(0, n - 2) {
                    guard let (d, l2) = vint(b, i) else { return nil }
                    i += l2
                    v += d - ((1 << (7 * l2 - 1)) - 1)
                    sizes.append(v)
                }
            }
            if lacing == 2 {
                sizes = [Int](repeating: (e - i) / n, count: n)
            } else {
                sizes.append(e - i - sizes.reduce(0, +))
            }
            for z in sizes {
                guard z >= 0, i + z <= e else { return nil }
                frames.append(b[i..<(i + z)])
                i += z
            }
        }
        return Block(track: track, time: base + rel, key: key ?? (flags & 0x80 != 0), frames: frames)
    }

    // MARK: - out

    /// The sound's settings, from the first frame of it in `segment` (AC-3, E-AC-3); true when they are known
    @discardableResult
    public func prepare(_ segment: Data) -> Bool {
        if soundTrack != nil { return true }
        guard let s = sound else { return false }
        for x in Self.blocks([UInt8](segment)) where x.track == s.number {
            guard let f = x.frames.first else { continue }
            let kind = s.codec.hasPrefix("A_EAC3") ? "eac3" : "ac3"
            if let t = TSRemux.audioTrack(kind, [TSRemux.PES(pts: 0, dts: 0, data: Array(f))], id: 2) {
                soundTrack = t
                tracks.append(t)
                return true
            }
        }
        return false
    }

    public func initSegment() -> Data { TSRemux.initSegment(tracks) }

    /// One segment's bytes (whole clusters) as a fragment
    public func fragment(_ segment: Data, sequence: Int) -> Data? {
        let blocks = Self.blocks([UInt8](segment))
        var per: [(TSRemux.Track, [TSRemux.Sample])] = []
        for t in tracks {
            let number = t.video ? video.number : (sound?.number ?? -1)
            let mine = blocks.filter { $0.track == number }
            guard !mine.isEmpty else { continue }
            var out: [TSRemux.Sample] = []
            if t.video {
                // Matroska keeps presentation times: decode times are the same times in order
                let pts = mine.map { Self.floorDiv($0.time * scale * 9, 100_000) }
                let dts = pts.sorted()
                for (k, x) in mine.enumerated() {
                    out.append(TSRemux.Sample(dts: dts[k], cto: pts[k] + Self.delay - dts[k], data: x.frames.flatMap { $0 }, key: x.key))
                }
                TSRemux.setDurations(&out, last: 3750)
            } else {
                for x in mine {
                    let t0 = Self.floorDiv(x.time * scale / 1000 * t.timescale, 1_000_000) + Self.delay * t.timescale / 90000
                    var frames = x.frames
                    if t.codec == "eac3" {
                        var joined: [ArraySlice<UInt8>] = []
                        for f in frames {
                            let parts = TSRemux.eac3(Array(f))
                            for g in parts.isEmpty ? [f] : parts {
                                if g[g.startIndex + 2] >> 6 == 1, let last = joined.last {
                                    joined[joined.count - 1] = ArraySlice(Array(last) + Array(g))
                                } else {
                                    joined.append(g)
                                }
                            }
                        }
                        frames = joined
                    }
                    for (k, f) in frames.enumerated() {
                        out.append(TSRemux.Sample(dts: t0 + k * t.perFrame, cto: 0, data: Array(f), key: true))
                    }
                }
                TSRemux.setDurations(&out, last: t.perFrame)
            }
            per.append((t, out))
        }
        return TSRemux.fragment(per, sequence: sequence)
    }
}
