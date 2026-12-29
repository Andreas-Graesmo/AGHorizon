#if canImport(Network)
import Foundation
import Network

/// Casting to a Chromecast or Google TV (#84), as the desktop app does it (server-rs/src/cast.rs): the devices found
/// with Bonjour (_googlecast._tcp), and the Cast protocol spoken to one over TLS. Google's Default Media Receiver
/// plays the stream on the TV, fetching it from the phone (CastRelay); the phone stays the remote.

public struct CastDevice: Hashable, Sendable {
    public let id: String
    public let name: String
    public let model: String
    let endpoint: NWEndpoint
}

/// The devices on the network, while something looks
public final class CastBrowser: @unchecked Sendable {
    public static let shared = CastBrowser()
    private let queue = DispatchQueue(label: "agh.castbrowser")
    private var browser: NWBrowser?
    private var found: [CastDevice] = []
    public private(set) var startedAt: Date?

    public var devices: [CastDevice] { queue.sync { found } }

    /// Starts looking the first time (iOS then asks for the local network), and keeps looking
    public func start() {
        queue.sync {
            guard browser == nil else { return }
            startedAt = Date()
            let b = NWBrowser(for: .bonjourWithTXTRecord(type: "_googlecast._tcp", domain: nil), using: .tcp)
            b.browseResultsChangedHandler = { [weak self] results, _ in
                self?.found = results.compactMap(Self.device).sorted { $0.name.localizedCaseInsensitiveCompare($1.name) == .orderedAscending }
            }
            b.stateUpdateHandler = { [weak self] st in
                if case .failed = st { self?.browser?.cancel(); self?.browser = nil }
            }
            browser = b
            b.start(queue: queue)
        }
    }

    static func device(_ r: NWBrowser.Result) -> CastDevice? {
        guard case let .service(name, _, _, _) = r.endpoint else { return nil }
        var txt: [String: String] = [:]
        if case let .bonjour(record) = r.metadata { txt = record.dictionary }
        return CastDevice(id: txt["id"] ?? name, name: txt["fn"] ?? name, model: txt["md"] ?? "", endpoint: r.endpoint)
    }
}

// MARK: - the protocol's messages

/// CastMessage (protocol buffers) with a text payload: protocol_version 1, source_id 2, destination_id 3, namespace 4,
/// payload_type 5, payload_utf8 6
public struct CastMessage: Equatable, Sendable {
    public var source = ""
    public var dest = ""
    public var ns = ""
    public var payload = ""

    public init(source: String = "", dest: String = "", ns: String = "", payload: String = "") {
        self.source = source
        self.dest = dest
        self.ns = ns
        self.payload = payload
    }

    private static func varint(_ v: UInt64, into out: inout Data) {
        var v = v
        repeat {
            var b = UInt8(v & 0x7f)
            v >>= 7
            if v != 0 { b |= 0x80 }
            out.append(b)
        } while v != 0
    }

    private static func text(_ field: UInt64, _ s: String, into out: inout Data) {
        let bytes = Data(s.utf8)
        varint(field << 3 | 2, into: &out)
        varint(UInt64(bytes.count), into: &out)
        out.append(bytes)
    }

    /// with its length in front (4 bytes, big-endian), as it goes on the wire
    public func encoded() -> Data {
        var b = Data()
        Self.varint(1 << 3, into: &b); Self.varint(0, into: &b)
        Self.text(2, source, into: &b)
        Self.text(3, dest, into: &b)
        Self.text(4, ns, into: &b)
        Self.varint(5 << 3, into: &b); Self.varint(0, into: &b)
        Self.text(6, payload, into: &b)
        var out = Data()
        let n = UInt32(b.count)
        out.append(contentsOf: [UInt8(n >> 24), UInt8(n >> 16 & 0xff), UInt8(n >> 8 & 0xff), UInt8(n & 0xff)])
        out.append(b)
        return out
    }

    /// one message without its length; fields it doesn't know (a binary payload) are skipped
    public static func decode(_ data: Data) -> CastMessage? {
        let b = [UInt8](data)
        var i = 0
        func readVarint() -> UInt64? {
            var v: UInt64 = 0
            var shift: UInt64 = 0
            while i < b.count, shift < 64 {
                let byte = b[i]
                i += 1
                v |= UInt64(byte & 0x7f) << shift
                if byte & 0x80 == 0 { return v }
                shift += 7
            }
            return nil
        }
        var m = CastMessage()
        while i < b.count {
            guard let key = readVarint() else { return nil }
            switch key & 7 {
            case 0: guard readVarint() != nil else { return nil }
            case 1: i += 8
            case 5: i += 4
            case 2:
                guard let len = readVarint(), i + Int(len) <= b.count else { return nil }
                let s = String(decoding: b[i..<i + Int(len)], as: UTF8.self)
                switch key >> 3 {
                case 2: m.source = s
                case 3: m.dest = s
                case 4: m.ns = s
                case 6: m.payload = s
                default: break
                }
                i += Int(len)
            default: return nil
            }
        }
        return i == b.count ? m : nil
    }
}

// MARK: - a session with one device

/// A subtitle file for the TV (WebVTT, at an address it can fetch)
public struct CastText: Sendable {
    public var url: URL
    public var name: String
    public var lang: String
    public init(url: URL, name: String, lang: String) {
        self.url = url
        self.name = name
        self.lang = lang
    }
}

public struct CastStatus: Sendable {
    /// IDLE, BUFFERING, PLAYING, PAUSED
    public var state = ""
    public var idleReason: String?
    public var time = 0.0
    public var at = Date()
    public var duration = 0.0
    public var volume = 1.0
    public var muted = false
    /// the device closed the connection, or our player there was closed
    public var ended = false

    /// where it is now: the last time it said, plus the time since while it plays
    public var now: Double { state == "PLAYING" ? time + Date().timeIntervalSince(at) : time }
}

public enum CastError: LocalizedError {
    case failed(String)
    public var errorDescription: String? { if case let .failed(s) = self { return s }; return nil }
}

public final class CastSession: @unchecked Sendable {
    static let nsConnection = "urn:x-cast:com.google.cast.tp.connection"
    static let nsHeartbeat = "urn:x-cast:com.google.cast.tp.heartbeat"
    static let nsReceiver = "urn:x-cast:com.google.cast.receiver"
    static let nsMedia = "urn:x-cast:com.google.cast.media"
    /// Google's Default Media Receiver
    static let receiverApp = "CC1AD845"
    static let sender = "sender-agh"
    static let platform = "receiver-0"

    public let device: CastDevice
    private let queue = DispatchQueue(label: "agh.castsession")
    private var conn: NWConnection?
    private var nextId = 0
    private var app: (transport: String, session: String)?
    private var joined: String?
    private var mediaSession: Int?
    private var replies: [Int: [String: Any]] = [:]
    private var waiters: [(check: () -> Bool, done: () -> Void)] = []
    private var heartbeat: DispatchSourceTimer?
    private var poll: DispatchSourceTimer?
    private var _status = CastStatus()
    /// told on the main queue whenever the device says something
    public var onStatus: ((CastStatus) -> Void)?

    public var status: CastStatus { queue.sync { _status } }

    public init(device: CastDevice) {
        self.device = device
    }

    /// This phone's address as the device sees it (the TV fetches the stream there)
    public var localHost: String? {
        queue.sync {
            guard case let .hostPort(host, _)? = conn?.currentPath?.localEndpoint else { return nil }
            switch host {
            case let .ipv4(a): return "\(a)"
            case let .ipv6(a): return "\(a)".components(separatedBy: "%").first
            case let .name(n, _): return n
            @unknown default: return nil
            }
        }
    }

    // MARK: connecting

    public func connect() async throws {
        let tls = NWProtocolTLS.Options()
        // Cast devices show a certificate of their own making: encrypted, but nothing to check it against
        sec_protocol_options_set_verify_block(tls.securityProtocolOptions, { _, _, complete in complete(true) }, queue)
        let params = NWParameters(tls: tls, tcp: NWProtocolTCP.Options())
        let c = NWConnection(to: device.endpoint, using: params)
        try await withCheckedThrowingContinuation { (k: CheckedContinuation<Void, Error>) in
            var resumed = false
            let finish: (Error?) -> Void = { err in
                guard !resumed else { return }
                resumed = true
                if let err { k.resume(throwing: err) } else { k.resume() }
            }
            c.stateUpdateHandler = { [weak self] st in
                switch st {
                case .ready: finish(nil)
                case let .failed(e): finish(CastError.failed("Couldn't connect to \(self?.device.name ?? "the TV"): \(e.localizedDescription)")); self?.closed()
                case .cancelled: finish(CastError.failed("The connection was closed")); self?.closed()
                default: break
                }
            }
            queue.async {
                self.conn = c
                c.start(queue: self.queue)
                self.queue.asyncAfter(deadline: .now() + 10) {
                    if !resumed { c.cancel(); finish(CastError.failed("\(self.device.name) didn't answer")) }
                }
            }
        }
        queue.async {
            self.read()
            self.send(Self.nsConnection, Self.platform, ["type": "CONNECT", "origin": [String: Any]()])
            self.request(Self.nsReceiver, Self.platform, ["type": "GET_STATUS"])
            let t = DispatchSource.makeTimerSource(queue: self.queue)
            t.schedule(deadline: .now() + 5, repeating: 5)
            t.setEventHandler { [weak self] in self?.send(Self.nsHeartbeat, Self.platform, ["type": "PING"]) }
            t.resume()
            self.heartbeat = t
        }
    }

    private func read() {
        conn?.receive(minimumIncompleteLength: 4, maximumLength: 4) { [weak self] data, _, done, error in
            guard let self else { return }
            guard let data, data.count == 4, error == nil else { if done || error != nil { self.closed() }; return }
            let n = data.reduce(0) { $0 << 8 | Int($1) }
            guard n > 0, n < 4 * 1024 * 1024 else { self.closed(); return }
            self.conn?.receive(minimumIncompleteLength: n, maximumLength: n) { [weak self] body, _, _, error in
                guard let self else { return }
                guard let body, body.count == n, error == nil else { self.closed(); return }
                if let m = CastMessage.decode(body) { self.handle(m) }
                self.read()
            }
        }
    }

    private func closed() {
        queue.async {
            self._status.ended = true
            self.heartbeat?.cancel()
            self.poll?.cancel()
            self.changed()
        }
    }

    private func send(_ ns: String, _ dest: String, _ payload: [String: Any]) {
        guard let json = try? JSONSerialization.data(withJSONObject: payload) else { return }
        let m = CastMessage(source: Self.sender, dest: dest, ns: ns, payload: String(decoding: json, as: UTF8.self))
        conn?.send(content: m.encoded(), completion: .contentProcessed { _ in })
    }

    @discardableResult
    private func request(_ ns: String, _ dest: String, _ payload: [String: Any]) -> Int {
        nextId += 1
        var p = payload
        p["requestId"] = nextId
        send(ns, dest, p)
        return nextId
    }

    // MARK: what the device says

    private func handle(_ m: CastMessage) {
        guard let j = (try? JSONSerialization.jsonObject(with: Data(m.payload.utf8))) as? [String: Any] else { return }
        let type = j["type"] as? String ?? ""
        if m.ns == Self.nsHeartbeat, type == "PING" { send(Self.nsHeartbeat, m.source, ["type": "PONG"]); return }
        if let id = j["requestId"] as? Int, id > 0 { replies[id] = j }
        Self.apply(j, ns: m.ns, from: m.source, to: &_status, app: &app, mediaSession: &mediaSession, joined: &joined)
        changed()
    }

    /// One message into what is known (kept apart, for the tests)
    static func apply(_ j: [String: Any], ns: String, from: String, to st: inout CastStatus,
                      app: inout (transport: String, session: String)?, mediaSession: inout Int?, joined: inout String?) {
        let type = j["type"] as? String ?? ""
        switch (ns, type) {
        case (nsReceiver, "RECEIVER_STATUS"):
            let s = j["status"] as? [String: Any] ?? [:]
            if let v = s["volume"] as? [String: Any] {
                if let l = v["level"] as? Double { st.volume = l }
                if let m = v["muted"] as? Bool { st.muted = m }
            }
            let apps = s["applications"] as? [[String: Any]] ?? []
            if let a = apps.first(where: { $0["appId"] as? String == receiverApp }),
               let t = a["transportId"] as? String, let sid = a["sessionId"] as? String {
                app = (t, sid)
            } else if app != nil {
                // our player was closed on the TV, or another app took over
                app = nil
                joined = nil
                mediaSession = nil
                st.state = "IDLE"
                if st.idleReason == nil { st.idleReason = "CANCELLED" }
            }
        case (nsMedia, "MEDIA_STATUS"):
            guard let s = (j["status"] as? [[String: Any]])?.first else { mediaSession = nil; return }
            if let id = s["mediaSessionId"] as? Int { mediaSession = id }
            if let p = s["playerState"] as? String { st.state = p }
            st.idleReason = s["idleReason"] as? String
            if let t = s["currentTime"] as? Double { st.time = t; st.at = Date() }
            if let d = (s["media"] as? [String: Any])?["duration"] as? Double, d > 0 { st.duration = d }
            if let v = s["volume"] as? [String: Any] {
                if let l = v["level"] as? Double { st.volume = l }
                if let m = v["muted"] as? Bool { st.muted = m }
            }
        case (nsConnection, "CLOSE") where app?.transport == from:
            app = nil
            joined = nil
            mediaSession = nil
            st.state = "IDLE"
            if st.idleReason == nil { st.idleReason = "CANCELLED" }
        default: break
        }
    }

    private func changed() {
        let w = waiters
        waiters = []
        for x in w { if x.check() { x.done() } else { waiters.append(x) } }
        let s = _status
        DispatchQueue.main.async { self.onStatus?(s) }
    }

    /// waits (on the session's queue) until `check` says so, the device closes, or the time runs out
    private func wait(_ seconds: Double, _ check: @escaping () -> Bool) async -> Bool {
        await withCheckedContinuation { (k: CheckedContinuation<Bool, Never>) in
            queue.async {
                var done = false
                let finish: (Bool) -> Void = { ok in guard !done else { return }; done = true; k.resume(returning: ok) }
                if check() { finish(true); return }
                self.waiters.append((check: { check() || self._status.ended }, done: { finish(check()) }))
                self.queue.asyncAfter(deadline: .now() + seconds) { finish(false) }
            }
        }
    }

    // MARK: playing

    /// The Default Media Receiver on the TV (started if another app is open), and joined
    private func appTransport() async throws -> String {
        _ = await wait(6) { self.replies[1] != nil }
        var transport = queue.sync { app?.transport }
        if transport == nil {
            let id = queue.sync { request(Self.nsReceiver, Self.platform, ["type": "LAUNCH", "appId": Self.receiverApp]) }
            _ = await wait(25) { self.app != nil || (self.replies[id]?["type"] as? String) == "LAUNCH_ERROR" }
            transport = queue.sync { app?.transport }
        }
        guard let t = transport else { throw CastError.failed("\(device.name) couldn't open its player") }
        queue.sync {
            if joined != t {
                send(Self.nsConnection, t, ["type": "CONNECT", "origin": [String: Any]()])
                joined = t
            }
        }
        return t
    }

    /// What the TV is told a stream is, by its address: HLS, or a film's file type
    public static func contentType(_ u: URL) -> String? {
        switch u.pathExtension.lowercased() {
        case "m3u8", "m3u": return "application/x-mpegURL"
        case "mp4", "m4v", "mov": return "video/mp4"
        case "mkv": return "video/x-matroska"
        case "webm": return "video/webm"
        default: return nil
        }
    }

    /// Plays `url` on the TV from `start` seconds, `contentType` as contentType(_:) gives it
    public func load(_ url: URL, contentType: String, live: Bool, start: Double, duration: Double, title: String, subtitle: String, image: String?,
                     texts: [CastText] = [], textOn: Int? = nil) async throws {
        let hls = contentType.lowercased().contains("mpegurl")
        let t = try await appTransport()
        var metadata: [String: Any] = ["metadataType": 0, "title": title]
        if !subtitle.isEmpty { metadata["subtitle"] = subtitle }
        if let image, image.hasPrefix("http") { metadata["images"] = [["url": image]] }
        var media: [String: Any] = [
            "contentId": url.absoluteString, "contentUrl": url.absoluteString,
            "streamType": live ? "LIVE" : "BUFFERED",
            "contentType": contentType,
            "metadata": metadata,
        ]
        if hls { media["hlsSegmentFormat"] = "ts"; media["hlsVideoSegmentFormat"] = "mpeg2_ts" }
        if !live, duration > 0 { media["duration"] = duration }
        if !texts.isEmpty {
            media["tracks"] = texts.enumerated().map { i, t -> [String: Any] in
                var tr: [String: Any] = ["trackId": i + 1, "type": "TEXT", "subtype": "SUBTITLES",
                                         "trackContentId": t.url.absoluteString, "trackContentType": "text/vtt", "name": t.name]
                if !t.lang.isEmpty { tr["language"] = t.lang }
                return tr
            }
            media["textTrackStyle"] = ["backgroundColor": "#00000000", "edgeType": "DROP_SHADOW", "edgeColor": "#000000FF",
                                       "foregroundColor": "#FFFFFFFF", "fontScale": 1.0]
        }
        let id = queue.sync { () -> Int in
            mediaSession = nil
            _status.state = "BUFFERING"
            _status.idleReason = nil
            _status.time = live ? 0 : start
            _status.at = Date()
            var load: [String: Any] = ["type": "LOAD", "media": media, "autoplay": true, "currentTime": live ? 0 : start]
            if let on = textOn, on >= 0, on < texts.count { load["activeTrackIds"] = [on + 1] }
            return request(Self.nsMedia, t, load)
        }
        let answered = await wait(60) { self.replies[id] != nil }
        let reply = queue.sync { replies[id] }
        guard answered, let type = reply?["type"] as? String else { throw CastError.failed("\(device.name) didn't answer") }
        switch type {
        case "MEDIA_STATUS": break
        case "LOAD_FAILED": throw CastError.failed("\(device.name) couldn't play this stream")
        case "LOAD_CANCELLED": throw CastError.failed("Something else started playing on \(device.name)")
        default: throw CastError.failed("\(device.name) refused the stream (\(type))")
        }
        queue.async { self.startPoll() }
    }

    /// where it is: asked every 2 seconds
    private func startPoll() {
        poll?.cancel()
        let p = DispatchSource.makeTimerSource(queue: queue)
        p.schedule(deadline: .now() + 2, repeating: 2)
        p.setEventHandler { [weak self] in
            guard let self, let t = self.app?.transport else { return }
            self.request(Self.nsMedia, t, ["type": "GET_STATUS"])
        }
        p.resume()
        poll = p
    }

    /// After the connection was lost (the app in the background): connected again, to the player that still plays
    /// on the TV. Throws when it no longer plays there.
    public func rejoin() async throws {
        try await connect()
        _ = await wait(6) { self.replies[1] != nil }
        guard let t = queue.sync(execute: { app?.transport }) else { throw CastError.failed("Nothing plays on \(device.name) any more") }
        let id = queue.sync { () -> Int in
            send(Self.nsConnection, t, ["type": "CONNECT", "origin": [String: Any]()])
            joined = t
            return request(Self.nsMedia, t, ["type": "GET_STATUS"])
        }
        _ = await wait(6) { self.replies[id] != nil }
        guard queue.sync(execute: { mediaSession }) != nil else { throw CastError.failed("Nothing plays on \(device.name) any more") }
        queue.async { self.startPoll() }
    }

    /// The subtitle shown (an index in the texts loaded), or none
    public func showText(_ i: Int?) {
        media(["type": "EDIT_TRACKS_INFO", "activeTrackIds": i.map { [$0 + 1] } ?? []])
    }

    private func media(_ payload: [String: Any]) {
        queue.async {
            guard let t = self.app?.transport, let s = self.mediaSession else { return }
            var p = payload
            p["mediaSessionId"] = s
            self.request(Self.nsMedia, t, p)
        }
    }

    public func play() { queue.async { self._status.state = "PLAYING"; self._status.at = Date() }; media(["type": "PLAY"]) }
    public func pause() { queue.async { self._status.time = self._status.now; self._status.state = "PAUSED" }; media(["type": "PAUSE"]) }
    public func seek(to t: Double) {
        queue.async { self._status.time = t; self._status.at = Date() }
        media(["type": "SEEK", "currentTime": t, "resumeState": "PLAYBACK_START"])
    }
    public func setVolume(_ v: Double) { queue.async { self.request(Self.nsReceiver, Self.platform, ["type": "SET_VOLUME", "volume": ["level": max(0, min(1, v))]]) } }

    /// Closes the player on the TV (stopTV), and the connection
    public func close(stopTV: Bool) {
        queue.async {
            if stopTV, let s = self.app?.session { self.request(Self.nsReceiver, Self.platform, ["type": "STOP", "sessionId": s]) }
            self.heartbeat?.cancel()
            self.poll?.cancel()
            let c = self.conn
            self.queue.asyncAfter(deadline: .now() + 0.3) { c?.cancel() }
            self.conn = nil
        }
    }
}
#endif
