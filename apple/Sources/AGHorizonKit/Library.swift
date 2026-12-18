import Foundation

/// How the app asks the internet for something: a link, with the provider's user agent when it wants one.
/// Tests give their own answers instead.
public protocol Fetching: Sendable {
    func data(_ url: String, ua: String) async throws -> Data
    /// a large download (a TV guide) into a file, which the caller removes
    func file(_ url: String, ua: String, timeout: TimeInterval) async throws -> URL
}

public extension Fetching {
    func file(_ url: String, ua: String, timeout: TimeInterval) async throws -> URL {
        let d = try await data(url, ua: ua)
        let f = FileManager.default.temporaryDirectory.appendingPathComponent("download-\(UUID().uuidString)")
        try d.write(to: f)
        return f
    }
}

public struct HTTPFetcher: Fetching {
    public init() {}

    public func data(_ url: String, ua: String) async throws -> Data {
        guard let u = URL(string: url), let scheme = u.scheme?.lowercased(), scheme == "http" || scheme == "https" else {
            throw LoadError("Invalid address")
        }
        var r = URLRequest(url: u, timeoutInterval: 60)
        if !ua.isEmpty { r.setValue(ua, forHTTPHeaderField: "User-Agent") }
        let (data, resp): (Data, URLResponse)
        do { (data, resp) = try await URLSession.shared.data(for: r) } catch {
            throw LoadError("Can’t reach the provider: \(error.localizedDescription)")
        }
        if let h = resp as? HTTPURLResponse, !(200..<300).contains(h.statusCode) {
            throw LoadError(h.statusCode == 401 || h.statusCode == 403
                            ? "The provider refused the login (HTTP \(h.statusCode))" : "The provider answered HTTP \(h.statusCode)")
        }
        return data
    }

    public func file(_ url: String, ua: String, timeout: TimeInterval) async throws -> URL {
        guard let u = URL(string: url), let scheme = u.scheme?.lowercased(), scheme == "http" || scheme == "https" else {
            throw LoadError("Invalid address")
        }
        var r = URLRequest(url: u, timeoutInterval: timeout)
        if !ua.isEmpty { r.setValue(ua, forHTTPHeaderField: "User-Agent") }
        let (tmp, resp): (URL, URLResponse)
        do { (tmp, resp) = try await URLSession.shared.download(for: r) } catch {
            throw LoadError("Guide download failed: \(error.localizedDescription)")
        }
        if let h = resp as? HTTPURLResponse, !(200..<300).contains(h.statusCode) {
            try? FileManager.default.removeItem(at: tmp)
            throw LoadError("Guide download failed (HTTP \(h.statusCode))")
        }
        // the system removes its file when this returns: keep it under another name
        let f = FileManager.default.temporaryDirectory.appendingPathComponent("guide-\(UUID().uuidString)")
        try FileManager.default.moveItem(at: tmp, to: f)
        return f
    }
}

/// The playlists' contents, loaded once and kept while the app runs (core.js loadPlaylist / loadItems /
/// loadDetail). Several screens asking at once share one load.
public actor Library {
    private let fetcher: Fetching
    private let fileText: @Sendable (Playlist) async -> String?
    private var content: [String: PlaylistContent] = [:]       // playlist id -> live channels (+ M3U's movies, series)
    private var sections: [String: [Item]] = [:]               // "<id>:movie", "<id>:series" (Xtream)
    private var running: [String: Task<PlaylistContent, Error>] = [:]
    private var details: [String: Detail] = [:]

    /// what get_vod_info / get_series_info tell about one title
    public struct Detail: Sendable {
        public var info: JSON
        public var data: JSON          // movies: movie_data (its real container extension)
        public var seasons: [Int: [Item]]
    }

    /// fileText: the text of an M3U playlist added as a file (kept by the app)
    public init(fetcher: Fetching = HTTPFetcher(), fileText: @escaping @Sendable (Playlist) async -> String? = { _ in nil }) {
        self.fetcher = fetcher
        self.fileText = fileText
    }

    private func json(_ url: String, _ p: Playlist) async throws -> JSON {
        let d = try await fetcher.data(url, ua: p.ua)
        // read away from this actor: details and short guides needn't wait while a big list is read
        do { return try await Task.detached(priority: .userInitiated) { try JSON.parseFast(d) }.value } catch {
            throw LoadError("The server did not return JSON – check the address and login")
        }
    }

    /// a playlist's live channels (and, for M3U, everything in it)
    public func load(_ p: Playlist, force: Bool = false) async throws -> PlaylistContent {
        if !force, let c = content[p.id] { return c }
        if !force, let t = running[p.id] { return try await t.value }
        let t = Task { try await self.fetch(p) }
        running[p.id] = t
        defer { if running[p.id] == t { running[p.id] = nil } }
        let c = try await t.value
        content[p.id] = c
        if force { sections[p.id + ":movie"] = nil; sections[p.id + ":series"] = nil }
        return c
    }

    private func fetch(_ p: Playlist) async throws -> PlaylistContent {
        switch p.type {
        case .xtream:
            guard !Xtream.normServer(p.server).isEmpty, !p.username.isEmpty else { throw LoadError("Server URL and username are required") }
            async let cats = try? json(Xtream.api(p, "get_live_categories"), p)
            let streams = try await json(Xtream.api(p, "get_live_streams"), p)
            return try Xtream.channels(p, categories: await cats, streams: streams)
        case .m3u, .file:
            let text: String
            if p.type == .file {
                guard let t = await fileText(p), !t.isEmpty else { throw LoadError("The stored file is missing – edit the playlist and choose it again") }
                text = t
            } else {
                let d = try await fetcher.data(p.url, ua: p.ua)
                text = String(decoding: d, as: UTF8.self)
                if text.isEmpty { throw LoadError("The playlist is empty") }
            }
            guard M3U.looksLikeM3U(Substring(text)) else { throw LoadError("That does not look like an M3U playlist") }
            let c = M3U.parse(text, p)
            if c.channels.isEmpty && c.movies.isEmpty && c.series.isEmpty { throw LoadError("No channels found in this playlist") }
            return c
        }
    }

    /// a playlist's channels, movies or series
    public func items(_ p: Playlist, _ mode: Mode, force: Bool = false) async throws -> [Item] {
        if mode == .live { return try await load(p, force: force).channels }
        let key = "\(p.id):\(mode.rawValue)"
        if !force, let s = sections[key] { return s }
        let list: [Item]
        if p.type == .xtream {
            if mode == .movie {
                async let cats = try? json(Xtream.api(p, "get_vod_categories"), p)
                list = try Xtream.movies(p, categories: await cats, streams: try await json(Xtream.api(p, "get_vod_streams"), p))
            } else {
                async let cats = try? json(Xtream.api(p, "get_series_categories"), p)
                list = try Xtream.series(p, categories: await cats, list: try await json(Xtream.api(p, "get_series"), p))
            }
        } else {
            let c = try await load(p, force: force)
            list = mode == .movie ? c.movies : c.series
        }
        sections[key] = list
        return list
    }

    /// a movie's or series' details: plot, cast, and a series' seasons
    /// fresh: asked again, not taken from what was kept (New episodes)
    public func detail(_ it: Item, _ p: Playlist, fresh: Bool = false) async throws -> Detail {
        if let seasons = it.seasons { return Detail(info: .null, data: .null, seasons: seasons) }
        if !fresh, let d = details[it.uid] { return d }
        guard it.xtream else { return Detail(info: .null, data: .null, seasons: [:]) }
        let d: Detail
        if it.kind == .movie {
            let j = try await json(Xtream.api(p, "get_vod_info", "&vod_id=\(it.id)"), p)
            d = Detail(info: j["info"] ?? .null, data: j["movie_data"] ?? .null, seasons: [:])
        } else {
            let j = try await json(Xtream.api(p, "get_series_info", "&series_id=\(it.id)"), p)
            d = Detail(info: j["info"] ?? .null, data: .null, seasons: Xtream.seasons(of: it, p, info: j))
        }
        details[it.uid] = d
        return d
    }

    /// a movie's link with its real container, when the details say another than the list did
    public func bestURL(_ it: Item) -> Item {
        guard let ext = details[it.uid]?.data["container_extension"]?.string, !ext.isEmpty, ext != it.ext else { return it }
        var x = it
        x.ext = ext
        x.url = it.url.replacingOccurrences(of: #"\.[^./]+$"#, with: "." + ext, options: .regularExpression)
        return x
    }

    /// Xtream's short guide for one channel: the next few programmes
    public func shortGuide(_ ch: Item, _ p: Playlist) async -> [Programme] {
        guard ch.xtream else { return [] }
        guard let j = try? await json(Xtream.api(p, "get_short_epg", "&stream_id=\(ch.id)&limit=8"), p) else { return [] }
        return Xtream.shortGuide(j)
    }

    /// the provider's time zone, for catch-up links (asked once per playlist)
    private var zones: [String: String] = [:]
    public func timeZone(_ p: Playlist) async -> String {
        if let z = zones[p.id] { return z }
        let z = (try? await json(Xtream.api(p), p))?["server_info"]?["timezone"]?.string ?? "UTC"
        zones[p.id] = z
        return z
    }

    // MARK: the TV guide

    private var guides: [String: (at: Double, guide: Guide)] = [:]     // by link; at most 6, read again after 30 min
    private var guideLoads: [String: Task<Guide, Error>] = [:]

    /// the playlist's guide link: its own, else the one the M3U names, else Xtream's xmltv.php
    public func guideURL(_ p: Playlist) async -> String {
        if !p.epgUrl.isEmpty { return p.epgUrl }
        if p.type == .xtream { return Xtream.guideLink(p) }
        return (try? await load(p))?.epgUrl ?? ""
    }

    /// The playlist's XMLTV guide, from 3 hours ago to 36 hours ahead (epg.rs). Several screens asking at once
    /// share one download.
    public func guide(_ p: Playlist, force: Bool = false) async throws -> Guide {
        let url = await guideURL(p)
        guard !url.isEmpty else { throw LoadError("This playlist has no TV guide") }
        let now = Date().timeIntervalSince1970 * 1000
        if !force, let g = guides[url], now - g.at < 30 * 60_000 { return g.guide }
        if let t = guideLoads[url] { return try await t.value }
        let fetcher = self.fetcher, ua = p.ua
        let t = Task.detached(priority: .utility) { () throws -> Guide in
            let f = try await fetcher.file(url, ua: ua, timeout: 180)
            defer { try? FileManager.default.removeItem(at: f) }
            return try XMLTVParser.parse(file: f, from: now - 3 * 3_600_000, to: now + 36 * 3_600_000)
        }
        guideLoads[url] = t
        defer { guideLoads[url] = nil }
        let g = try await t.value
        guides[url] = (now, g)
        if guides.count > 6, let oldest = guides.min(by: { $0.value.at < $1.value.at })?.key { guides[oldest] = nil }
        return g
    }

    /// a playlist was edited or removed: what was loaded from it goes
    public func forget(_ pid: String) {
        content[pid] = nil
        sections[pid + ":movie"] = nil
        sections[pid + ":series"] = nil
        details = details.filter { !$0.key.hasPrefix(pid + ":") }
        zones[pid] = nil
    }

    /// Tests an Xtream login: the account's status, expiry and connections
    public func check(_ p: Playlist) async throws -> String {
        let j = try await json(Xtream.api(p), p)
        guard let u = j["user_info"], u["auth"]?.string != "0" else { throw LoadError("The server rejected the username or password") }
        let exp: String
        if let e = u["exp_date"]?.number, e > 0 {
            exp = DateFormatter.localizedString(from: Date(timeIntervalSince1970: e), dateStyle: .medium, timeStyle: .none)
        } else { exp = "no expiry" }
        return "Status: \(u["status"]?.string ?? "unknown") · expires: \(exp) · connections: \(u["active_cons"]?.string ?? "?")/\(u["max_connections"]?.string ?? "?")"
    }
}
