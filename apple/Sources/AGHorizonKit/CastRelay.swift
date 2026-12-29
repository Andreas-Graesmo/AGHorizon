#if canImport(Network)
import Foundation
import Network

/// What a TV fetches when the phone casts (#84). With AirPlay's picture the Apple TV fetches the stream itself, and so
/// does a Chromecast: neither has the app's user agent, which many providers want, and a Chromecast plays HLS only
/// from a server that sends CORS headers. So the TV fetches from the phone, which fetches from the provider:
///   http://<phone>:<port>/c/<token>/p.m3u8?u=<link>   a playlist, its addresses pointing back here
///   http://<phone>:<port>/c/<token>/s?u=<link>         anything else: segments, keys, an MP4 film (byte ranges pass)
/// For an Apple TV (repackage), a live channel whose segments carry H.265 in MPEG-TS, which Apple's players don't
/// take, is served as fragmented MP4 instead (TSRemux), the picture and sound untouched:
///   i                    its init segment (EXT-X-MAP)
///   f?u=<segment>&n=<n>  a segment, repackaged
/// and a Matroska film (MKV), which they don't play at all, as HLS with fragmented MP4 (MKVRemux), read in byte ranges:
///   v.m3u8?u=<film>      its playlist;  i  its init segment;  k?n=<n>  a segment
/// One stream at a time, under 128 random bits; anything else answers 404.
public final class CastRelay: @unchecked Sendable {
    public static let shared = CastRelay()

    private let queue = DispatchQueue(label: "agh.castrelay")
    private var listener: NWListener?
    private var port: UInt16 = 0
    private var waiting: [CheckedContinuation<UInt16?, Never>] = []
    private var token = ""
    private var ua = ""
    private var pipes: [ObjectIdentifier: Pipe] = [:]
    private var base = ""
    private var texts: [String: Data] = [:]
    private var told: Set<String> = []
    /// an Apple TV: H.265 in MPEG-TS goes out as fragmented MP4
    private var repackage = false
    /// nil: not looked at yet; .some(nil): passed through as it is
    private var remux: TSRemux??
    private var deciding: [(Bool) -> Void] = []
    /// the last segments fetched, by their address (the one looked at to decide is fetched once)
    private var cached: [(URL, Data)] = []
    /// the Matroska film repackaged, once its playlist was asked for
    private var film: (link: URL, remux: MKVRemux, segments: [MKVRemux.Segment])?
    private var filmCache: (Int, Data)?
    private lazy var fetcher: URLSession = {
        let cfg = URLSessionConfiguration.default
        cfg.timeoutIntervalForRequest = 20
        cfg.requestCachePolicy = .reloadIgnoringLocalCacheData
        return URLSession(configuration: cfg)
    }()
    /// What the TV fetched and what the provider answered (the first of each kind, and every refusal), for the
    /// player's log. Called on the relay's own queue.
    public var onLog: ((String) -> Void)?

    /// The address the TV fetches `link` from, on this phone's address `host` (nil: its Wi-Fi address). It takes the
    /// place of the last one.
    public func url(for link: URL, ua: String, host: String? = nil, repackage: Bool = false) async -> URL? {
        guard let s = link.scheme?.lowercased(), s == "http" || s == "https" else { return nil }
        guard let host = host ?? Self.wifiAddress(), let port = await start() else { return nil }
        let t = Self.randomToken()
        let mkv = repackage && link.pathExtension.lowercased() == "mkv"
        let file = mkv ? "v.m3u8" : Self.isPlaylist(link) ? "p.m3u8" : "s"
        let h = host.contains(":") ? "[\(host)]" : host
        let b = "http://\(h):\(port)/c/\(t)/"
        queue.sync {
            token = t
            self.ua = ua
            base = b
            texts = [:]
            told = []
            self.repackage = repackage
            remux = nil
            deciding = []
            cached = []
            film = nil
            filmCache = nil
        }
        return URL(string: b + "\(file)?u=\(Self.encode(link.absoluteString))")
    }

    /// A subtitle (WebVTT) for the TV, beside the stream given last
    public func text(_ vtt: String, number i: Int) -> URL? {
        queue.sync {
            guard !token.isEmpty else { return nil }
            texts["t\(i).vtt"] = Data(vtt.utf8)
            return URL(string: base + "t\(i).vtt")
        }
    }

    /// An .srt subtitle as WebVTT, which a Chromecast shows
    public static func vtt(fromSRT srt: String) -> String {
        var out = ["WEBVTT", ""]
        let text = srt.replacingOccurrences(of: "\r\n", with: "\n").replacingOccurrences(of: "\u{feff}", with: "")
        if text.hasPrefix("WEBVTT") { return text }
        for line in text.components(separatedBy: "\n") {
            if line.contains("-->") {
                // 00:01:02,345 --> 00:01:04,000: a point for the comma
                out.append(line.replacingOccurrences(of: ",", with: "."))
            } else if Int(line.trimmingCharacters(in: .whitespaces)) != nil, out.last?.isEmpty ?? true {
                continue   // the cue's number
            } else {
                out.append(line)
            }
        }
        return out.joined(separator: "\n")
    }

    fileprivate func log(_ kind: String, _ s: String, always: Bool = false) {
        guard always || !told.contains(kind) else { return }
        told.insert(kind)
        onLog?(s)
    }

    /// The stream being cast ended: its address answers 404 from now on
    public func stop() {
        queue.sync {
            token = ""
            texts = [:]
            for p in pipes.values { p.close() }
        }
    }

    static func randomToken() -> String {
        var g = SystemRandomNumberGenerator()
        return (0..<16).map { _ in String(format: "%02x", UInt8.random(in: 0...255, using: &g)) }.joined()
    }

    static func encode(_ s: String) -> String {
        var allowed = CharacterSet.alphanumerics
        allowed.insert(charactersIn: "-._~")
        return s.addingPercentEncoding(withAllowedCharacters: allowed) ?? s
    }

    public static func isPlaylist(_ u: URL) -> Bool {
        let p = u.path.lowercased()
        return p.hasSuffix(".m3u8") || p.hasSuffix(".m3u")
    }

    /// The phone's address on its Wi-Fi (en0), or on any other network it is on
    public static func wifiAddress() -> String? {
        var list: UnsafeMutablePointer<ifaddrs>?
        guard getifaddrs(&list) == 0, let first = list else { return nil }
        defer { freeifaddrs(list) }
        var found: [(name: String, ip: String)] = []
        for p in sequence(first: first, next: { $0.pointee.ifa_next }) {
            let ifa = p.pointee
            guard let sa = ifa.ifa_addr, sa.pointee.sa_family == UInt8(AF_INET),
                  (ifa.ifa_flags & UInt32(IFF_UP)) != 0, (ifa.ifa_flags & UInt32(IFF_LOOPBACK)) == 0 else { continue }
            var host = [CChar](repeating: 0, count: Int(NI_MAXHOST))
            guard getnameinfo(sa, socklen_t(sa.pointee.sa_len), &host, socklen_t(host.count), nil, 0, NI_NUMERICHOST) == 0 else { continue }
            found.append((String(cString: ifa.ifa_name), String(cString: host)))
        }
        return (found.first { $0.name == "en0" } ?? found.first { $0.name.hasPrefix("en") } ?? found.first)?.ip
    }

    // MARK: what a stream carries

    /// The video and sound formats an MPEG-TS stream says it carries (its program map), e.g. "H.265 video, AAC sound";
    /// nil until the map has come by
    static func tsFormats(_ d: Data) -> String? {
        let b = [UInt8](d)
        guard let start = (0..<min(188, b.count)).first(where: { i in b[i] == 0x47 && (i + 188 >= b.count || b[i + 188] == 0x47) })
        else { return nil }
        var pmtPids: Set<Int> = []
        var i = start
        while i + 188 <= b.count {
            defer { i += 188 }
            guard b[i] == 0x47 else { continue }
            let pid = Int(b[i + 1] & 0x1f) << 8 | Int(b[i + 2])
            guard b[i + 1] & 0x40 != 0 else { continue }   // a section starts here
            var p = i + 4
            if b[i + 3] & 0x20 != 0 { p += 1 + Int(b[i + 4]) }   // adaptation field
            guard p < i + 188 else { continue }
            p += 1 + Int(b[p])   // pointer field
            guard p + 8 <= i + 188 else { continue }
            let table = b[p]
            let len = Int(b[p + 1] & 0x0f) << 8 | Int(b[p + 2])
            let end = min(i + 188, p + 3 + len - 4)
            if pid == 0, table == 0x00 {
                var q = p + 8
                while q + 4 <= end {
                    let program = Int(b[q]) << 8 | Int(b[q + 1])
                    if program != 0 { pmtPids.insert(Int(b[q + 2] & 0x1f) << 8 | Int(b[q + 3])) }
                    q += 4
                }
            } else if pmtPids.contains(pid), table == 0x02, p + 12 <= end {
                var q = p + 12 + (Int(b[p + 10] & 0x0f) << 8 | Int(b[p + 11]))
                var video: [String] = [], sound: [String] = []
                while q + 5 <= end {
                    let type = b[q]
                    let info = Int(b[q + 3] & 0x0f) << 8 | Int(b[q + 4])
                    switch type {
                    case 0x1b: video.append("H.264")
                    case 0x24: video.append("H.265")
                    case 0x01, 0x02: video.append("MPEG-2")
                    case 0x10: video.append("MPEG-4")
                    case 0x0f, 0x11: sound.append("AAC")
                    case 0x03, 0x04: sound.append("MP2")
                    case 0x81: sound.append("AC-3")
                    case 0x87: sound.append("E-AC-3")
                    case 0x06:
                        // private data: AC-3 / E-AC-3 by their descriptor (DVB), else subtitles or teletext
                        let desc = q + 5 < end ? b[q + 5] : 0
                        if desc == 0x6a { sound.append("AC-3") } else if desc == 0x7a { sound.append("E-AC-3") }
                    default: break
                    }
                    q += 5 + info
                }
                guard !video.isEmpty || !sound.isEmpty else { return nil }
                let v = video.isEmpty ? "no video" : video.joined(separator: " + ") + " video"
                let a = sound.isEmpty ? "no sound it names" : sound.joined(separator: " + ") + " sound"
                return "\(v), \(a)"
            }
        }
        return nil
    }

    // MARK: playlists

    /// A playlist with its addresses pointing back here (relative: the TV resolves them against the playlist's own
    /// address on the phone). Sub-playlists to p.m3u8, everything else (segments, keys, init segments) to s.
    static func rewrite(_ text: String, base: URL) -> String {
        var out: [String] = []
        var nextIsPlaylist = false
        func proxied(_ s: String, playlist: Bool) -> String {
            guard let abs = URL(string: s, relativeTo: base)?.absoluteURL else { return s }
            let list = playlist || isPlaylist(abs)
            return (list ? "p.m3u8" : "s") + "?u=" + encode(abs.absoluteString)
        }
        for raw in text.components(separatedBy: "\n") {
            let line = raw.hasSuffix("\r") ? String(raw.dropLast()) : raw
            let trimmed = line.trimmingCharacters(in: .whitespaces)
            if trimmed.isEmpty {
                out.append(line)
            } else if trimmed.hasPrefix("#") {
                let tagIsList = trimmed.hasPrefix("#EXT-X-MEDIA:") || trimmed.hasPrefix("#EXT-X-I-FRAME-STREAM-INF:")
                if trimmed.hasPrefix("#EXT-X-STREAM-INF:") { nextIsPlaylist = true }
                out.append(rewriteURIs(line) { proxied($0, playlist: tagIsList) })
            } else {
                out.append(proxied(trimmed, playlist: nextIsPlaylist))
                nextIsPlaylist = false
            }
        }
        return out.joined(separator: "\n")
    }

    /// URI="…" in a tag, each through `f`
    private static func rewriteURIs(_ line: String, _ f: (String) -> String) -> String {
        guard line.contains("URI=\"") else { return line }
        var out = ""
        var rest = Substring(line)
        while let r = rest.range(of: "URI=\"") {
            out += rest[..<r.upperBound]
            rest = rest[r.upperBound...]
            guard let end = rest.firstIndex(of: "\"") else { out += rest; return out }
            let uri = String(rest[..<end])
            out += uri.lowercased().hasPrefix("data:") ? uri : f(uri)
            rest = rest[end...]
        }
        return out + rest
    }

    // MARK: the listener

    private func start() async -> UInt16? {
        await withCheckedContinuation { (c: CheckedContinuation<UInt16?, Never>) in
            queue.async {
                if self.port != 0 { c.resume(returning: self.port); return }
                self.waiting.append(c)
                guard self.listener == nil else { return }
                // every address of the phone: the TV is another device on the network
                let params = NWParameters.tcp
                params.allowLocalEndpointReuse = true
                guard let l = try? NWListener(using: params) else { self.finishStart(nil); return }
                self.listener = l
                l.newConnectionHandler = { [weak self] conn in self?.accept(conn) }
                l.stateUpdateHandler = { [weak self] st in
                    guard let self else { return }
                    switch st {
                    case .ready: self.finishStart(l.port?.rawValue)
                    case .failed, .cancelled:
                        self.listener = nil
                        self.port = 0
                        self.finishStart(nil)
                    default: break
                    }
                }
                l.start(queue: self.queue)
            }
        }
    }

    private func finishStart(_ p: UInt16?) {
        port = p ?? 0
        let w = waiting
        waiting = []
        for c in w { c.resume(returning: p) }
    }

    private func accept(_ conn: NWConnection) {
        conn.start(queue: queue)
        readRequest(conn, Data())
    }

    private func readRequest(_ conn: NWConnection, _ got: Data) {
        conn.receive(minimumIncompleteLength: 1, maximumLength: 16_384) { [weak self] data, _, done, error in
            guard let self else { return }
            var buf = got
            if let data { buf.append(data) }
            if let end = buf.range(of: Data("\r\n\r\n".utf8)) {
                self.serve(conn, String(decoding: buf[..<end.lowerBound], as: UTF8.self))
            } else if error != nil || done || buf.count > 65_536 {
                conn.cancel()
            } else {
                self.readRequest(conn, buf)
            }
        }
    }

    static let cors = "Access-Control-Allow-Origin: *\r\nAccess-Control-Allow-Headers: Range, Content-Type\r\n"
        + "Access-Control-Expose-Headers: Content-Length, Content-Range, Accept-Ranges\r\n"

    private func serve(_ conn: NWConnection, _ head: String) {
        let lines = head.components(separatedBy: "\r\n")
        let parts = lines.first?.split(separator: " ") ?? []
        guard parts.count >= 2 else { reply(conn, "400 Bad Request"); return }
        let method = String(parts[0])
        if method == "OPTIONS" { reply(conn, "204 No Content", cors: true); return }
        guard method == "GET" || method == "HEAD" else { reply(conn, "405 Method Not Allowed"); return }
        guard let comps = URLComponents(string: "http://phone" + parts[1]) else { reply(conn, "400 Bad Request"); return }
        let path = comps.path.split(separator: "/").map(String.init)
        if path.count == 3, path[0] == "c", !token.isEmpty, path[1] == token, let vtt = texts[path[2]] {
            log("text", "TV fetched a subtitle")
            let head = "HTTP/1.1 200 OK\r\n\(Self.cors)Content-Type: text/vtt; charset=utf-8\r\nContent-Length: \(vtt.count)\r\nConnection: close\r\n\r\n"
            var out = Data(head.utf8)
            if method == "GET" { out.append(vtt) }
            conn.send(content: out, completion: .contentProcessed { _ in conn.cancel() })
            return
        }
        if path.count == 3, path[0] == "c", !token.isEmpty, path[1] == token, ["i", "f", "k", "v.m3u8"].contains(path[2]) {
            if path[2] == "v.m3u8" || path[2] == "k" || (path[2] == "i" && film != nil) {
                serveFilm(conn, path[2], comps, head: method == "HEAD")
            } else {
                serveRepackaged(conn, path[2], comps, head: method == "HEAD")
            }
            return
        }
        guard path.count == 3, path[0] == "c", !token.isEmpty, path[1] == token,
              let u = comps.queryItems?.first(where: { $0.name == "u" })?.value.flatMap({ URL(string: $0) }),
              let s = u.scheme?.lowercased(), s == "http" || s == "https" else {
            log("404", "TV asked for an address that isn't served (404)", always: false)
            reply(conn, "404 Not Found")
            return
        }
        var range: String?
        for l in lines.dropFirst() {
            let kv = l.split(separator: ":", maxSplits: 1)
            if kv.count == 2, kv[0].trimmingCharacters(in: .whitespaces).lowercased() == "range" {
                range = kv[1].trimmingCharacters(in: .whitespaces)
            }
        }
        let pipe = Pipe(conn: conn, relay: self, playlist: path[2] == "p.m3u8", headOnly: method == "HEAD")
        pipes[ObjectIdentifier(pipe)] = pipe
        conn.stateUpdateHandler = { [weak pipe] st in
            switch st {
            case .failed, .cancelled: pipe?.close()
            default: break
            }
        }
        pipe.open(u, ua: ua, range: range, queue: queue)
    }

    // MARK: repackaging (an Apple TV, H.265 in MPEG-TS)

    private func send(_ conn: NWConnection, _ body: Data, type: String, head: Bool) {
        let h = "HTTP/1.1 200 OK\r\n\(Self.cors)Content-Type: \(type)\r\nContent-Length: \(body.count)\r\nCache-Control: no-store\r\nConnection: close\r\n\r\n"
        var out = Data(h.utf8)
        if !head { out.append(body) }
        conn.send(content: out, completion: .contentProcessed { _ in conn.cancel() })
    }

    /// A segment from the provider (with the app's user agent), or from the last few fetched. Answers on the queue.
    private func segment(_ u: URL, _ done: @escaping (Data?) -> Void) {
        if let hit = cached.first(where: { $0.0 == u }) { done(hit.1); return }
        var r = URLRequest(url: u)
        if !ua.isEmpty { r.setValue(ua, forHTTPHeaderField: "User-Agent") }
        let t = token
        fetcher.dataTask(with: r) { [weak self] data, response, _ in
            guard let self else { return }
            self.queue.async {
                let status = (response as? HTTPURLResponse)?.statusCode ?? 0
                guard self.token == t, let data, (200..<300).contains(status) else {
                    self.log("refused \(status)", "TV asked for a segment: the provider answered \(status)", always: true)
                    done(nil)
                    return
                }
                self.cached.append((u, data))
                if self.cached.count > 4 { self.cached.removeFirst() }
                done(data)
            }
        }.resume()
    }

    private func serveRepackaged(_ conn: NWConnection, _ what: String, _ comps: URLComponents, head: Bool) {
        guard case let .some(.some(r)) = remux else { reply(conn, "404 Not Found"); return }
        if what == "i" {
            log("init", "TV fetched the repackaged stream's start")
            send(conn, r.initSegment(), type: "video/mp4", head: head)
            return
        }
        let q = comps.queryItems ?? []
        guard let u = q.first(where: { $0.name == "u" })?.value.flatMap({ URL(string: $0) }),
              let n = q.first(where: { $0.name == "n" })?.value.flatMap({ Int($0) }) else { reply(conn, "404 Not Found"); return }
        segment(u) { [weak self] data in
            guard let self else { return }
            guard let data, let f = r.fragment(data, sequence: n) else {
                if data != nil { self.log("not ts", "A segment couldn't be repackaged", always: true) }
                self.reply(conn, "502 Bad Gateway", cors: true)
                return
            }
            self.log("fragment", "TV fetched a repackaged segment")
            self.send(conn, f, type: "video/mp4", head: head)
        }
    }

    // MARK: a Matroska film, for an Apple TV

    /// Bytes [from, to] of the film (with the app's user agent), and the film's whole size. Answers on the queue.
    private func bytes(_ u: URL, _ from: Int, _ to: Int, _ done: @escaping (Data?, Int?) -> Void) {
        var r = URLRequest(url: u)
        if !ua.isEmpty { r.setValue(ua, forHTTPHeaderField: "User-Agent") }
        r.setValue("bytes=\(from)-\(to)", forHTTPHeaderField: "Range")
        let t = token
        fetcher.dataTask(with: r) { [weak self] data, response, _ in
            guard let self else { return }
            self.queue.async {
                let h = response as? HTTPURLResponse
                let status = h?.statusCode ?? 0
                guard self.token == t, let data, status == 206 || (status == 200 && from == 0) else {
                    self.log("range \(status)", "The film: the provider answered \(status) to a part of it", always: true)
                    done(nil, nil)
                    return
                }
                // "bytes 0-1048575/1234567890"
                let total = (h?.value(forHTTPHeaderField: "Content-Range")?.split(separator: "/").last).flatMap { Int($0) }
                    ?? (status == 200 ? data.count : nil)
                // a server that sends the whole film for a part of it: only the part asked for
                if status == 200, data.count > to - from + 1 { done(data.prefix(to - from + 1), total); return }
                done(data, total)
            }
        }.resume()
    }

    private func serveFilm(_ conn: NWConnection, _ what: String, _ comps: URLComponents, head: Bool) {
        let q = comps.queryItems ?? []
        switch what {
        case "v.m3u8":
            guard let u = q.first(where: { $0.name == "u" })?.value.flatMap({ URL(string: $0) }) else { reply(conn, "404 Not Found"); return }
            if let f = film, f.link == u {
                send(conn, Data(MKVRemux.playlist(f.segments).utf8), type: "application/vnd.apple.mpegurl", head: head)
                return
            }
            openFilm(u) { [weak self] ok in
                guard let self else { return }
                guard ok, let f = self.film else { self.reply(conn, "502 Bad Gateway", cors: true); return }
                self.send(conn, Data(MKVRemux.playlist(f.segments).utf8), type: "application/vnd.apple.mpegurl", head: head)
            }
        case "i":
            guard let f = film else { reply(conn, "404 Not Found"); return }
            log("init", "TV fetched the repackaged film's start")
            send(conn, f.remux.initSegment(), type: "video/mp4", head: head)
        default:
            guard let f = film, let n = q.first(where: { $0.name == "n" })?.value.flatMap({ Int($0) }),
                  f.segments.indices.contains(n) else { reply(conn, "404 Not Found"); return }
            let seg = f.segments[n]
            let make = { [weak self] (data: Data) in
                guard let self else { return }
                guard let out = f.remux.fragment(data, sequence: n + 1) else {
                    self.log("no fragment", "A part of the film couldn't be repackaged", always: true)
                    self.reply(conn, "502 Bad Gateway", cors: true)
                    return
                }
                self.log("fragment", "TV fetched a repackaged part of the film")
                self.send(conn, out, type: "video/mp4", head: head)
            }
            if let c = filmCache, c.0 == n { make(c.1); return }
            bytes(f.link, seg.start, seg.end - 1) { [weak self] data, _ in
                guard let data else { self?.reply(conn, "502 Bad Gateway", cors: true); return }
                self?.filmCache = (n, data)
                make(data)
            }
        }
    }

    /// The film's start (its tracks), its index (cues) and its first part (the sound's settings): its playlist
    private func openFilm(_ u: URL, _ done: @escaping (Bool) -> Void) {
        bytes(u, 0, (1 << 20) - 1) { [weak self] head, total in
            guard let self else { return }
            guard let head, let total else { done(false); return }
            let m: MKVRemux
            do {
                m = try MKVRemux(head: head)
            } catch {
                let why = (error as? MKVRemux.Failure).map { f -> String in
                    switch f {
                    case .notMKV: return "it isn't a Matroska file"
                    case .noVideo: return "its picture isn't H.264 or H.265"
                    case .noSound: return "its sound isn't AAC, AC-3 or E-AC-3 (DTS and TrueHD can't go to an Apple TV)"
                    }
                } ?? "\(error)"
                self.log("film no", "The film can't be repackaged: \(why)", always: true)
                done(false)
                return
            }
            guard let at = m.cuesAt, at < total else {
                self.log("film no", "The film can't be repackaged: it has no index to seek by", always: true)
                done(false)
                return
            }
            self.bytes(u, at, min(total - 1, at + (16 << 20) - 1)) { [weak self] cues, _ in
                guard let self else { return }
                guard let cues else { done(false); return }
                let segs = m.segments(cues: cues, from: at, fileSize: total)
                guard let first = segs.first else {
                    self.log("film no", "The film can't be repackaged: its index is empty", always: true)
                    done(false)
                    return
                }
                self.bytes(u, first.start, first.end - 1) { [weak self] data, _ in
                    guard let self else { return }
                    guard let data, m.prepare(data) else {
                        self.log("film no", "The film can't be repackaged: its sound couldn't be read", always: true)
                        done(false)
                        return
                    }
                    self.filmCache = (0, data)
                    self.film = (u, m, segs)
                    self.log("film", "The film is \(m.summary): repackaged for the Apple TV (\(segs.count) parts)", always: true)
                    done(true)
                }
            }
        }
    }

    /// A media playlist for an Apple TV: as fragmented MP4 when its segments carry H.265 in MPEG-TS (looked at once,
    /// on the first segment), else as it is. Answers on the queue.
    fileprivate func playlistForTV(_ text: String, base: URL, _ done: @escaping (String) -> Void) {
        let plain = { done(Self.rewrite(text, base: base)) }
        guard repackage, text.contains("#EXTINF"), !text.contains("#EXT-X-MAP"),
              !text.contains("METHOD=AES"), !text.contains("METHOD=SAMPLE-AES"),
              let first = Self.segments(text, base: base).first else { plain(); return }
        let answer = { [weak self] in
            guard let self else { return }
            if case .some(.some) = self.remux { done(Self.rewriteFMP4(text, base: base)) } else { plain() }
        }
        if remux != nil { answer(); return }
        deciding.append({ _ in answer() })
        guard deciding.count == 1 else { return }
        segment(first) { [weak self] data in
            guard let self else { return }
            var r: TSRemux?
            if let data, let x = try? TSRemux(data) {
                if x.tracks.contains(where: { $0.codec == "hevc" }) {
                    r = x
                    self.log("repackaged", "The stream is \(x.summary): repackaged for the Apple TV", always: true)
                } else {
                    self.log("as it is", "The stream is \(x.summary): sent as it is", always: true)
                }
            }
            self.remux = .some(r)
            let waiting = self.deciding
            self.deciding = []
            for w in waiting { w(r != nil) }
        }
    }

    /// The segments' addresses in a media playlist, in order
    static func segments(_ text: String, base: URL) -> [URL] {
        text.components(separatedBy: "\n").compactMap { raw -> URL? in
            let l = raw.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !l.isEmpty, !l.hasPrefix("#") else { return nil }
            return URL(string: l, relativeTo: base)?.absoluteURL
        }
    }

    /// A media playlist with its segments repackaged: version 7, the init segment (i), and each segment as f with its
    /// number in the stream (the playlist's media sequence and its place)
    static func rewriteFMP4(_ text: String, base: URL) -> String {
        var out: [String] = []
        var sequence = 0
        var mapped = false
        var hadVersion = false
        for raw in text.components(separatedBy: "\n") {
            let line = raw.hasSuffix("\r") ? String(raw.dropLast()) : raw
            let t = line.trimmingCharacters(in: .whitespaces)
            if t.hasPrefix("#EXT-X-VERSION:") {
                out.append("#EXT-X-VERSION:7")
                hadVersion = true
            } else if t.hasPrefix("#EXT-X-MEDIA-SEQUENCE:") {
                sequence = Int(t.dropFirst("#EXT-X-MEDIA-SEQUENCE:".count).trimmingCharacters(in: .whitespaces)) ?? 0
                out.append(line)
            } else if t.hasPrefix("#EXTINF") || t.hasPrefix("#EXT-X-DISCONTINUITY") && !mapped {
                if !mapped {
                    out.append("#EXT-X-MAP:URI=\"i\"")
                    mapped = true
                }
                out.append(line)
            } else if t.isEmpty || t.hasPrefix("#") {
                out.append(line)
            } else {
                let abs = URL(string: t, relativeTo: base)?.absoluteURL.absoluteString ?? t
                out.append("f?u=\(encode(abs))&n=\(sequence + 1)")
                sequence += 1
            }
        }
        if !hadVersion, let i = out.firstIndex(where: { $0.hasPrefix("#EXTM3U") }) { out.insert("#EXT-X-VERSION:7", at: i + 1) }
        return out.joined(separator: "\n")
    }

    private func reply(_ conn: NWConnection, _ status: String, cors: Bool = false) {
        let head = "HTTP/1.1 \(status)\r\n\(cors ? Self.cors : "")Content-Length: 0\r\nConnection: close\r\n\r\n"
        conn.send(content: Data(head.utf8), completion: .contentProcessed { _ in conn.cancel() })
    }

    fileprivate func gone(_ p: Pipe) { pipes[ObjectIdentifier(p)] = nil }

    /// the provider -> the TV. A playlist is read whole and rewritten; anything else passes as it comes, the provider
    /// held back while the TV is slower (an MP4 film reads far faster than it plays).
    fileprivate final class Pipe: NSObject, URLSessionDataDelegate {
        let conn: NWConnection
        weak var relay: CastRelay?
        let playlist: Bool
        let headOnly: Bool
        private var session: URLSession?
        private var task: URLSessionDataTask?
        private var waitingData: [Data] = []
        private var size = 0
        private var body = Data()
        private var finalURL: URL?
        private var status = 200
        private var headers: [String: String] = [:]
        private var ended = false
        private var sending = false
        private var closed = false
        private var answered = false
        private var paused = false
        /// the start of the stream, to tell its video format (What happened)
        private var sniff = Data()

        init(conn: NWConnection, relay: CastRelay, playlist: Bool, headOnly: Bool) {
            self.conn = conn
            self.relay = relay
            self.playlist = playlist
            self.headOnly = headOnly
        }

        func open(_ url: URL, ua: String, range: String?, queue: DispatchQueue) {
            let q = OperationQueue()
            q.maxConcurrentOperationCount = 1
            q.underlyingQueue = queue
            let cfg = URLSessionConfiguration.default
            cfg.timeoutIntervalForRequest = 20
            cfg.timeoutIntervalForResource = 7 * 24 * 3600
            cfg.requestCachePolicy = .reloadIgnoringLocalCacheData
            let s = URLSession(configuration: cfg, delegate: self, delegateQueue: q)
            session = s
            var r = URLRequest(url: url)
            if !ua.isEmpty { r.setValue(ua, forHTTPHeaderField: "User-Agent") }
            if let range, !playlist { r.setValue(range, forHTTPHeaderField: "Range") }
            let t = s.dataTask(with: r)
            task = t
            t.resume()
        }

        func urlSession(_ session: URLSession, dataTask: URLSessionDataTask, didReceive response: URLResponse,
                        completionHandler: @escaping (URLSession.ResponseDisposition) -> Void) {
            let h = response as? HTTPURLResponse
            status = h?.statusCode ?? 200
            finalURL = response.url
            for k in ["Content-Type", "Content-Length", "Content-Range", "Accept-Ranges"] {
                if let v = h?.value(forHTTPHeaderField: k) { headers[k] = v }
            }
            let type = (headers["Content-Type"] ?? "").lowercased()
            let what = playlist ? "playlist" : "stream data"
            if (200..<300).contains(status), !type.hasPrefix("text/html") {
                relay?.log(what, "TV fetched the \(what) through the phone (provider: \(status))")
            } else {
                relay?.log("refused \(status)", "TV asked for the \(what): the provider refused (\(status)\(type.hasPrefix("text/html") ? ", a web page" : ""))", always: true)
            }
            guard (200..<300).contains(status), !type.hasPrefix("text/html") else {
                answer("HTTP/1.1 502 Bad Gateway\r\n\(CastRelay.cors)Content-Length: 0\r\nConnection: close\r\n\r\n")
                ended = true
                completionHandler(.cancel)
                pump()
                return
            }
            if !playlist {
                var head = "HTTP/1.1 \(status == 206 ? "206 Partial Content" : "200 OK")\r\n\(CastRelay.cors)Cache-Control: no-store\r\n"
                for (k, v) in headers { head += "\(k): \(v)\r\n" }
                answer(head + "Connection: close\r\n\r\n")
                if headOnly { ended = true; completionHandler(.cancel); pump(); return }
            }
            completionHandler(.allow)
        }

        private func answer(_ head: String) {
            answered = true
            waitingData.insert(Data(head.utf8), at: 0)
            size += head.utf8.count
        }

        func urlSession(_ session: URLSession, dataTask: URLSessionDataTask, didReceive data: Data) {
            guard !closed else { return }
            if playlist {
                body.append(data)
                if body.count > 8 * 1024 * 1024 { close() }
                return
            }
            if sniff.count < 64 * 1024 {
                sniff.append(data)
                if let f = CastRelay.tsFormats(sniff) {
                    relay?.log("format", "The stream carries \(f)")
                    sniff = Data(count: 64 * 1024)   // found: look no more
                }
            }
            waitingData.append(data)
            size += data.count
            // the TV reads slower than the provider sends: wait for it
            if size > 8 * 1024 * 1024, !paused { paused = true; dataTask.suspend() }
            pump()
        }

        func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: Error?) {
            if playlist, !answered {
                if error == nil {
                    let text = String(decoding: body, as: UTF8.self)
                    let out: Data
                    let type: String
                    if let r = text.range(of: #"CODECS="[^"]*""#, options: .regularExpression) {
                        relay?.log("codecs", "The playlist says \(text[r])")
                    }
                    if text.hasPrefix("#EXTM3U") || text.hasPrefix("\u{feff}#EXTM3U") {
                        let base = finalURL ?? task.originalRequest?.url ?? URL(string: "http://x/")!
                        relay?.playlistForTV(text, base: base) { [weak self] rewritten in
                            guard let self, !self.closed else { return }
                            let out = Data(rewritten.utf8)
                            self.answer("HTTP/1.1 200 OK\r\n\(CastRelay.cors)Content-Type: application/vnd.apple.mpegurl\r\nContent-Length: \(out.count)\r\nCache-Control: no-store\r\nConnection: close\r\n\r\n")
                            if !self.headOnly { self.waitingData.append(out); self.size += out.count }
                            self.ended = true
                            self.pump()
                        }
                        return
                    } else {
                        relay?.log("not hls", "The provider's playlist isn't HLS (\(body.count) bytes)", always: true)
                        out = body
                        type = headers["Content-Type"] ?? "application/octet-stream"
                    }
                    answer("HTTP/1.1 200 OK\r\n\(CastRelay.cors)Content-Type: \(type)\r\nContent-Length: \(out.count)\r\nCache-Control: no-store\r\nConnection: close\r\n\r\n")
                    if !headOnly { waitingData.append(out); size += out.count }
                } else {
                    relay?.log("failed", "TV asked for the playlist: the provider didn't answer (\(error?.localizedDescription ?? ""))", always: true)
                    answer("HTTP/1.1 502 Bad Gateway\r\n\(CastRelay.cors)Content-Length: 0\r\nConnection: close\r\n\r\n")
                }
            } else if !answered {
                relay?.log("failed", "TV asked for the \(playlist ? "playlist" : "stream data"): the provider didn't answer (\(error?.localizedDescription ?? "no data"))", always: true)
                answer("HTTP/1.1 502 Bad Gateway\r\n\(CastRelay.cors)Content-Length: 0\r\nConnection: close\r\n\r\n")
            }
            ended = true
            pump()
        }

        private func pump() {
            guard !sending, !closed else { return }
            if waitingData.isEmpty {
                if ended { conn.send(content: nil, contentContext: .finalMessage, isComplete: true, completion: .contentProcessed { [weak self] _ in self?.close() }) }
                return
            }
            var out = Data()
            while let first = waitingData.first, out.count + first.count <= 512 * 1024 || out.isEmpty {
                out.append(waitingData.removeFirst())
            }
            size -= out.count
            sending = true
            conn.send(content: out, completion: .contentProcessed { [weak self] err in
                guard let self else { return }
                self.sending = false
                if err != nil { self.close(); return }
                if self.paused, self.size < 2 * 1024 * 1024 { self.paused = false; self.task?.resume() }
                self.pump()
            })
        }

        func close() {
            guard !closed else { return }
            closed = true
            session?.invalidateAndCancel()
            session = nil
            waitingData = []
            conn.cancel()
            relay?.gone(self)
        }
    }
}
#endif
