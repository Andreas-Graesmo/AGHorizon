import Foundation
#if canImport(Compression)
import Compression
#endif

/// An XMLTV guide (server-rs/src/epg.rs, which the web app asks): its programmes by guide channel id, and the
/// channels' display names, so a channel without a guide id is found by its name. Read in pieces, as bytes, so a
/// guide of a few hundred megabytes doesn't need its whole text in memory.
public struct Guide: Sendable {
    public internal(set) var programmes: [String: [Programme]] = [:]   // guide id -> by start time
    public internal(set) var names: [String: [String]] = [:]           // guide id -> normalised display names
    public internal(set) var parsedAt: Double = 0
    var order: [String] = []                                           // programmes' ids, first seen first
    private var lower: [String: String] = [:]                          // lower-cased id -> id
    private var byName: [String: String] = [:]                         // normalised name -> id

    public init() {}

    /// the ids in a JavaScript object's order: integer-like ones first, ascending, then the rest as added. When two
    /// guide channels have the same name, the first in this order wins, as in the web app.
    static func jsOrder(_ keys: [String]) -> [String] {
        func index(_ k: String) -> UInt32? {
            if k == "0" { return 0 }
            guard !k.isEmpty, !k.hasPrefix("0"), k.utf8.allSatisfy({ $0 >= 48 && $0 <= 57 }), let n = UInt64(k), n < UInt64(UInt32.max) else { return nil }
            return UInt32(n)
        }
        let ints = keys.compactMap { k in index(k).map { (k, $0) } }.sorted { $0.1 < $1.1 }.map(\.0)
        return ints + keys.filter { index($0) == nil }
    }

    mutating func finish() {
        for id in Self.jsOrder(order) {
            if lower[id.lowercased()] == nil { lower[id.lowercased()] = id }
            for n in names[id] ?? [] where byName[n] == nil { byName[n] = id }
        }
    }

    /// a channel's programmes: by its guide id (as written, then in any case), else by its name (core.js programmesFor)
    public func programmes(for ch: Item) -> [Programme]? {
        if !ch.epgId.isEmpty {
            if let l = programmes[ch.epgId], !l.isEmpty { return l }
            if let id = lower[ch.epgId.lowercased()], let l = programmes[id], !l.isEmpty { return l }
        }
        if let id = byName[TextTools.normName(ch.name)], let l = programmes[id], !l.isEmpty { return l }
        return nil
    }

    /// what is on now and next (core.js nowNext)
    public static func nowNext(_ list: [Programme]?, at t: Double = Date().timeIntervalSince1970 * 1000) -> (now: Programme?, next: Programme?) {
        var now: Programme?
        for p in list ?? [] {
            if p.start <= t && t < p.end { now = p } else if p.start >= t { return (now, p) }
        }
        return (now, nil)
    }

    public var channelCount: Int { programmes.count }
}

/// Reads XMLTV: only whole <channel> and <programme> elements, programmes between `from` and `to` (ms)
public final class XMLTVParser {
    private let from: Double, to: Double
    private var rest: [UInt8] = []
    private var isTV = false
    private var guide = Guide()

    public init(from: Double, to: Double) {
        self.from = from
        self.to = to
    }

    public func push(_ data: Data) throws {
        rest.append(contentsOf: data)
        if !isTV {
            isTV = Self.hasTV(rest)
            if !isTV && rest.count > 2_000_000 { throw LoadError("That URL did not return an XMLTV guide") }
        }
        let p = Bytes.lastIndex(of: Bytes.programmeEnd, in: rest).map { $0 + Bytes.programmeEnd.count }
        let c = Bytes.lastIndex(of: Bytes.channelEnd, in: rest).map { $0 + Bytes.channelEnd.count }
        guard let cut = [p, c].compactMap({ $0 }).max() else { return }
        rest.withUnsafeBufferPointer { parse($0[0..<cut]) }
        rest.removeFirst(cut)
    }

    public func end() throws -> Guide {
        if !isTV && !Self.hasTV(rest) { throw LoadError("That URL did not return an XMLTV guide") }
        rest.withUnsafeBufferPointer { parse($0[0..<$0.count]) }
        rest = []
        for (k, v) in guide.programmes { guide.programmes[k] = v.enumerated().sorted { $0.element.start != $1.element.start ? $0.element.start < $1.element.start : $0.offset < $1.offset }.map(\.element) }
        guide.parsedAt = Date().timeIntervalSince1970 * 1000
        guide.finish()
        return guide
    }

    /// <tv, in any case
    private static func hasTV(_ b: [UInt8]) -> Bool {
        var i = 0
        while i + 3 < b.count {
            if b[i] == 0x3C && (b[i + 1] | 0x20) == 0x74 && (b[i + 2] | 0x20) == 0x76 && !Bytes.isWord(b[i + 3]) { return true }
            i += 1
        }
        return false
    }

    private func parse(_ b: Slice<UnsafeBufferPointer<UInt8>>) {
        var i = b.startIndex
        while let lt = Bytes.index(of: 0x3C, in: b, from: i) {
            if Bytes.starts(b, lt, Bytes.channelOpen) {
                i = channel(b, lt) ?? lt + 1
            } else if Bytes.starts(b, lt, Bytes.programmeOpen) {
                i = programme(b, lt) ?? lt + 1
            } else {
                i = lt + 1
            }
        }
    }

    /// <channel id="…">…<display-name>…</display-name>…</channel>; the index after it
    private func channel(_ b: Slice<UnsafeBufferPointer<UInt8>>, _ lt: Int) -> Int? {
        let nameEnd = lt + Bytes.channelOpen.count
        guard nameEnd < b.endIndex, !Bytes.isWord(b[nameEnd]),
              let gt = Bytes.index(of: 0x3E, in: b, from: nameEnd),
              let close = Bytes.index(of: Bytes.channelEnd, in: b, from: gt + 1) else { return nil }
        guard let id = Bytes.attribute(b[nameEnd..<gt], "id") else { return close + Bytes.channelEnd.count }
        var names: [String] = []
        var j = gt + 1
        while let s = Bytes.index(of: Bytes.displayNameOpen, in: b[..<close], from: j) {
            let after = s + Bytes.displayNameOpen.count
            guard after < close, !Bytes.isWord(b[after]), let g = Bytes.index(of: 0x3E, in: b[..<close], from: after),
                  let e = Bytes.index(of: Bytes.displayNameEnd, in: b[..<close], from: g + 1) else { break }
            let n = TextTools.normName(XMLText.decode(Bytes.string(b[(g + 1)..<e])))
            if !n.isEmpty { names.append(n) }
            j = e + Bytes.displayNameEnd.count
        }
        let key = XMLText.decode(id)
        guide.names[key] = names
        return close + Bytes.channelEnd.count
    }

    private func programme(_ b: Slice<UnsafeBufferPointer<UInt8>>, _ lt: Int) -> Int? {
        let nameEnd = lt + Bytes.programmeOpen.count
        guard nameEnd < b.endIndex, !Bytes.isWord(b[nameEnd]),
              let gt = Bytes.index(of: 0x3E, in: b, from: nameEnd),
              let close = Bytes.index(of: Bytes.programmeEnd, in: b, from: gt + 1) else { return nil }
        let next = close + Bytes.programmeEnd.count
        let attrs = b[nameEnd..<gt]
        guard let start = XMLText.time(Bytes.attribute(attrs, "start") ?? ""), let stop = XMLText.time(Bytes.attribute(attrs, "stop") ?? ""),
              !(stop < from || start > to) else { return next }
        let ch = XMLText.decode(Bytes.attribute(attrs, "channel") ?? "")
        guard !ch.isEmpty else { return next }
        let body = b[(gt + 1)..<close]
        let title = Bytes.element(body, Bytes.titleOpen, Bytes.titleEnd).map(XMLText.decode) ?? ""
        let desc = Bytes.element(body, Bytes.descOpen, Bytes.descEnd).map { XMLText.prefixUTF16(XMLText.decode($0), 400) } ?? ""
        if guide.programmes[ch] == nil { guide.order.append(ch) }
        guide.programmes[ch, default: []].append(Programme(start: start, end: stop, title: title, desc: desc))
        return next
    }

    /// a whole guide file, plain or gzipped, read in pieces of 1 MB
    public static func parse(file url: URL, from: Double, to: Double) throws -> Guide {
        let h = try FileHandle(forReadingFrom: url)
        defer { try? h.close() }
        let parser = XMLTVParser(from: from, to: to)
        let head = h.readData(ofLength: 2)
        try h.seek(toOffset: 0)
        if head.count == 2 && head[head.startIndex] == 0x1F && head[head.startIndex + 1] == 0x8B {
            try Inflate.gzip(reading: { h.readData(ofLength: 1 << 20) }, into: { try parser.push($0) })
        } else {
            while true {
                let piece = h.readData(ofLength: 1 << 20)
                if piece.isEmpty { break }
                try parser.push(piece)
            }
        }
        return try parser.end()
    }

    public static func parse(_ data: Data, from: Double, to: Double) throws -> Guide {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("guide-\(UUID().uuidString)")
        try data.write(to: url)
        defer { try? FileManager.default.removeItem(at: url) }
        return try parse(file: url, from: from, to: to)
    }
}

/// XMLTV's text: entities, CDATA, times
public enum XMLText {
    /// CDATA, character references and the five named entities, then trimmed (BOM too, as JavaScript's trim)
    public static func decode(_ s: String) -> String {
        guard !s.isEmpty else { return "" }
        var t = s
        if t.contains("<![CDATA[") {
            t = t.replacingOccurrences(of: #"<!\[CDATA\[([\s\S]*?)\]\]>"#, with: "$1", options: .regularExpression)
        }
        if t.contains("&") {
            var out = ""
            var i = t.startIndex
            while let amp = t[i...].firstIndex(of: "&") {
                out += t[i..<amp]
                if let semi = t[amp...].prefix(12).firstIndex(of: ";"), let ch = entity(t[t.index(after: amp)..<semi]) {
                    out += ch
                    i = t.index(after: semi)
                } else {
                    out.append("&")
                    i = t.index(after: amp)
                }
            }
            out += t[i...]
            t = out
        }
        return t.trimmingCharacters(in: CharacterSet.whitespacesAndNewlines.union(CharacterSet(charactersIn: "\u{FEFF}")))
    }

    private static func entity(_ e: Substring) -> String? {
        if e.hasPrefix("#") {
            let num = e.dropFirst()
            let v: UInt32?
            if num.hasPrefix("x") || num.hasPrefix("X") {
                v = num.count > 1 && num.dropFirst().allSatisfy(\.isHexDigit) ? UInt32(num.dropFirst(), radix: 16) : nil
            } else {
                v = !num.isEmpty && num.allSatisfy(\.isASCII) && num.allSatisfy(\.isNumber) ? UInt32(num) : nil
            }
            return v.flatMap { Unicode.Scalar($0) }.map { String(Character($0)) }
        }
        guard !e.isEmpty, e.allSatisfy({ $0.isASCII && $0.isLetter }) else { return nil }
        switch e.lowercased() {
        case "amp": return "&"
        case "lt": return "<"
        case "gt": return ">"
        case "quot": return "\""
        case "apos": return "'"
        default: return nil
        }
    }

    /// "20261023203000 +0200" -> ms since 1970
    public static func time(_ s: String) -> Double? {
        let u = Array(s.utf8)
        func digits(_ at: Int, _ n: Int) -> Int? {
            guard at + n <= u.count else { return nil }
            var v = 0
            for k in at..<(at + n) {
                guard u[k] >= 48 && u[k] <= 57 else { return nil }
                v = v * 10 + Int(u[k] - 48)
            }
            return v
        }
        guard let y = digits(0, 4), let mo = digits(4, 2), let d = digits(6, 2), let h = digits(8, 2), let mi = digits(10, 2) else { return nil }
        var i = 12
        var sec = 0
        if let s2 = digits(12, 2) { sec = s2; i = 14 }
        var t = dateUTC(y, mo - 1, d, h, mi, sec)
        while i < u.count && (u[i] == 32 || u[i] == 9 || u[i] == 10 || u[i] == 13) { i += 1 }
        if i < u.count, u[i] == 43 || u[i] == 45, let zh = digits(i + 1, 2), let zm = digits(i + 3, 2) {
            t -= (u[i] == 45 ? -1 : 1) * Double(zh * 60 + zm) * 60000
        }
        return t
    }

    /// Date.UTC, carrying over months, days… that are out of range
    static func dateUTC(_ y0: Int, _ mo0: Int, _ d: Int, _ h: Int, _ mi: Int, _ s: Int) -> Double {
        func divFloor(_ a: Int, _ b: Int) -> Int { a >= 0 ? a / b : -((-a + b - 1) / b) }
        let y = y0 + divFloor(mo0, 12)
        let mo = mo0 - divFloor(mo0, 12) * 12 + 1
        let yy = mo <= 2 ? y - 1 : y
        let era = divFloor(yy, 400)
        let yoe = yy - era * 400
        let mp = (mo + 9) % 12
        let doy = (153 * mp + 2) / 5
        let doe = yoe * 365 + yoe / 4 - yoe / 100 + doy
        let days = era * 146_097 + doe - 719_468 + (d - 1)
        return Double((days * 86400 + h * 3600 + mi * 60 + s) * 1000)
    }

    /// the first n UTF-16 units, as JavaScript's slice(0, n)
    static func prefixUTF16(_ s: String, _ n: Int) -> String {
        let u = s.utf16
        guard u.count > n else { return s }
        return String(decoding: Array(u.prefix(n)), as: UTF16.self)
    }
}

/// searching bytes
enum Bytes {
    static let channelOpen = Array("<channel".utf8), channelEnd = Array("</channel>".utf8)
    static let programmeOpen = Array("<programme".utf8), programmeEnd = Array("</programme>".utf8)
    static let displayNameOpen = Array("<display-name".utf8), displayNameEnd = Array("</display-name>".utf8)
    static let titleOpen = Array("<title".utf8), titleEnd = Array("</title>".utf8)
    static let descOpen = Array("<desc".utf8), descEnd = Array("</desc>".utf8)

    /// a byte of JavaScript's \w
    static func isWord(_ c: UInt8) -> Bool {
        (c >= 48 && c <= 57) || (c >= 65 && c <= 90) || (c >= 97 && c <= 122) || c == 95
    }

    static func index<C: RandomAccessCollection>(of byte: UInt8, in b: C, from: Int) -> Int? where C.Element == UInt8, C.Index == Int {
        var i = max(from, b.startIndex)
        while i < b.endIndex {
            if b[i] == byte { return i }
            i += 1
        }
        return nil
    }

    static func starts<C: RandomAccessCollection>(_ b: C, _ at: Int, _ pat: [UInt8]) -> Bool where C.Element == UInt8, C.Index == Int {
        guard at + pat.count <= b.endIndex else { return false }
        for k in 0..<pat.count where b[at + k] != pat[k] { return false }
        return true
    }

    static func index<C: RandomAccessCollection>(of pat: [UInt8], in b: C, from: Int) -> Int? where C.Element == UInt8, C.Index == Int {
        var i = max(from, b.startIndex)
        while let j = index(of: pat[0], in: b, from: i) {
            if starts(b, j, pat) { return j }
            i = j + 1
        }
        return nil
    }

    static func lastIndex(of pat: [UInt8], in b: [UInt8]) -> Int? {
        var i = b.count - pat.count
        while i >= 0 {
            if b[i] == pat[0] && starts(b, i, pat) { return i }
            i -= 1
        }
        return nil
    }

    static func string<C: Collection>(_ b: C) -> String where C.Element == UInt8 { String(decoding: b, as: UTF8.self) }

    /// name="value" or name='value' in a tag's attributes, the name on a word boundary; no line breaks in the value
    static func attribute(_ b: Slice<Slice<UnsafeBufferPointer<UInt8>>>, _ name: String) -> String? {
        let n = Array(name.utf8)
        var i = b.startIndex
        while let s = index(of: n, in: b, from: i) {
            i = s + 1
            if s > b.startIndex && isWord(b[s - 1]) { continue }
            var k = s + n.count
            func spaces() { while k < b.endIndex && (b[k] == 32 || b[k] == 9 || b[k] == 10 || b[k] == 13 || b[k] == 12 || b[k] == 11) { k += 1 } }
            spaces()
            guard k < b.endIndex, b[k] == 61 else { continue }   // =
            k += 1
            spaces()
            guard k < b.endIndex, b[k] == 34 || b[k] == 39 else { continue }
            let q = b[k]
            var e = k + 1
            while e < b.endIndex && b[e] != q && b[e] != 10 && b[e] != 13 { e += 1 }
            guard e < b.endIndex, b[e] == q else { continue }
            return string(b[(k + 1)..<e])
        }
        return nil
    }

    /// the text inside the first <name …>…</name> in a body
    static func element(_ b: Slice<Slice<UnsafeBufferPointer<UInt8>>>, _ open: [UInt8], _ close: [UInt8]) -> String? {
        var i = b.startIndex
        while let s = index(of: open, in: b, from: i) {
            i = s + 1
            let after = s + open.count
            guard after < b.endIndex, !isWord(b[after]), let gt = index(of: 0x3E, in: b, from: after),
                  let e = index(of: close, in: b, from: gt + 1) else { continue }
            return string(b[(gt + 1)..<e])
        }
        return nil
    }
}

/// gzip, unpacked as it is read: raw DEFLATE after the header, up to its end (the trailer after it is left alone)
enum Inflate {
    static func gzip(reading: () throws -> Data, into out: (Data) throws -> Void) throws {
        #if canImport(Compression)
        var chunk = try reading()
        guard chunk.count >= 10, chunk[chunk.startIndex] == 0x1F, chunk[chunk.startIndex + 1] == 0x8B else {
            throw LoadError("The guide file is damaged")
        }
        let b = [UInt8](chunk.prefix(min(chunk.count, 1 << 16)))
        let flags = b[3]
        var i = 10
        if flags & 4 != 0 { i += 2 + (Int(b[i]) | (Int(b[i + 1]) << 8)) }
        if flags & 8 != 0 { while i < b.count && b[i] != 0 { i += 1 }; i += 1 }
        if flags & 16 != 0 { while i < b.count && b[i] != 0 { i += 1 }; i += 1 }
        if flags & 2 != 0 { i += 2 }
        chunk = Data(chunk.dropFirst(i))

        let s = UnsafeMutablePointer<compression_stream>.allocate(capacity: 1)
        defer { s.deallocate() }
        guard compression_stream_init(s, COMPRESSION_STREAM_DECODE, COMPRESSION_ZLIB) == COMPRESSION_STATUS_OK else {
            throw LoadError("Could not unpack the guide")
        }
        defer { compression_stream_destroy(s) }
        let size = 1 << 20
        let dst = UnsafeMutablePointer<UInt8>.allocate(capacity: size)
        defer { dst.deallocate() }
        let empty = UnsafeMutablePointer<UInt8>.allocate(capacity: 1)
        defer { empty.deallocate() }
        var done = false
        while !done {
            let last = chunk.isEmpty
            try chunk.withUnsafeBytes { (src: UnsafeRawBufferPointer) in
                s.pointee.src_ptr = UnsafePointer(src.bindMemory(to: UInt8.self).baseAddress ?? UnsafePointer(empty))
                s.pointee.src_size = src.count
                repeat {
                    s.pointee.dst_ptr = dst
                    s.pointee.dst_size = size
                    let st = compression_stream_process(s, last ? Int32(bitPattern: COMPRESSION_STREAM_FINALIZE.rawValue) : 0)
                    if st == COMPRESSION_STATUS_ERROR { throw LoadError("The guide file is damaged") }
                    let n = size - s.pointee.dst_size
                    if n > 0 { try out(Data(bytes: dst, count: n)) }
                    if st == COMPRESSION_STATUS_END { done = true; return }
                    if last && n == 0 { done = true; return }
                } while s.pointee.src_size > 0 || s.pointee.dst_size == 0
            }
            if !done { chunk = try reading() }
        }
        #else
        throw LoadError("Gzipped guides need Apple's Compression")
        #endif
    }
}
