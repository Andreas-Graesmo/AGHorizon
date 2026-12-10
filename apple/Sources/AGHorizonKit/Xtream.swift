import Foundation

/// Xtream Codes accounts: the server's address, its API (player_api.php), and turning its answers into items –
/// as core.js does, so the items' ids and links are the same as on the other devices.
public enum Xtream {
    /// "provider.example:8080/player_api.php?…" -> "http://provider.example:8080"
    public static func normServer(_ raw: String) -> String {
        var s = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !s.isEmpty else { return "" }
        if s.range(of: "^https?://", options: [.regularExpression, .caseInsensitive]) == nil { s = "http://" + s }
        guard let u = URLComponents(string: s), let scheme = u.scheme?.lowercased(), let host = u.host, !host.isEmpty else {
            return s.replacingOccurrences(of: "/+$", with: "", options: .regularExpression)
        }
        var origin = "\(scheme)://\(host.lowercased())"
        if let port = u.port, !(scheme == "http" && port == 80), !(scheme == "https" && port == 443) { origin += ":\(port)" }
        let path = u.percentEncodedPath
            .replacingOccurrences(of: #"/(player_api|get|xmltv|panel_api|portal)\.php.*$"#, with: "", options: [.regularExpression, .caseInsensitive])
            .replacingOccurrences(of: "/+$", with: "", options: .regularExpression)
        return origin + path
    }

    /// a pasted get.php / player_api.php link: its server, username and password
    public static func parseLink(_ text: String) -> (server: String, username: String, password: String)? {
        let t = text.trimmingCharacters(in: .whitespacesAndNewlines)
        let s = t.range(of: "^https?://", options: [.regularExpression, .caseInsensitive]) == nil ? "http://" + t : t
        // URLSearchParams reads "+" as a space; URLComponents doesn't
        func value(_ name: String) -> String? {
            guard let q = URLComponents(string: s)?.percentEncodedQuery else { return nil }
            for pair in q.split(separator: "&") {
                let kv = pair.split(separator: "=", maxSplits: 1, omittingEmptySubsequences: false)
                let dec = { (x: Substring) in String(x).replacingOccurrences(of: "+", with: " ").removingPercentEncoding ?? String(x) }
                if dec(kv[0]) == name { return kv.count > 1 ? dec(kv[1]) : "" }
            }
            return nil
        }
        guard let user = value("username"), !user.isEmpty, let pass = value("password"), !pass.isEmpty else { return nil }
        return (normServer(s), user, pass)
    }

    /// player_api.php with the login, and an action
    public static func api(_ p: Playlist, _ action: String = "", _ extra: String = "") -> String {
        let enc = URLText.component
        return "\(normServer(p.server))/player_api.php?username=\(enc(p.username))&password=\(enc(p.password))"
            + (action.isEmpty ? "" : "&action=\(action)") + extra
    }

    public static func guideLink(_ p: Playlist) -> String {
        if !p.epgUrl.isEmpty { return p.epgUrl }
        let enc = URLText.component
        return "\(normServer(p.server))/xmltv.php?username=\(enc(p.username))&password=\(enc(p.password))"
    }

    // MARK: answers -> items

    private static func categoryNames(_ cats: JSON?) -> [String: String] {
        var names: [String: String] = [:]
        for c in cats?.array ?? [] {
            if let id = c["category_id"]?.string { names[id] = c["category_name"]?.string ?? "" }
        }
        return names
    }

    private static func group(_ s: JSON, _ names: [String: String]) -> String {
        let g = s["category_id"]?.string.flatMap { names[$0] } ?? ""
        return g.isEmpty ? "Uncategorized" : g
    }

    /// newer panels send TMDB's id: Trending matches by it exactly
    private static func tmdb(_ s: JSON) -> String {
        let v = s["tmdb"]?.string ?? s["tmdb_id"]?.string ?? ""
        return v.range(of: #"^\d{1,10}$"#, options: .regularExpression) != nil ? v : ""
    }

    /// get_live_categories + get_live_streams -> channels
    public static func channels(_ p: Playlist, categories: JSON?, streams: JSON) throws -> PlaylistContent {
        guard let list = streams.array else {
            throw LoadError("Unexpected reply – check the username/password and that the subscription is active")
        }
        let names = categoryNames(categories)
        let base = normServer(p.server), enc = URLText.component
        let fmt = p.format == "ts" ? "ts" : "m3u8"   // "m3u8" is Automatic (the player tries MPEG-TS first), "hls" HLS only
        var out: [Item] = []
        out.reserveCapacity(list.count)
        for (i, s) in list.enumerated() {
            let sid = s["stream_id"]?.string ?? ""
            var it = Item(uid: "\(p.id):\(sid)", pid: p.id, id: sid, name: nonEmpty(s["name"]?.string) ?? "Channel \(sid)")
            it.num = Int(s["num"]?.number ?? 0) > 0 ? Int(s["num"]!.number!) : i + 1
            it.logo = s["stream_icon"]?.string ?? ""
            it.group = group(s, names)
            it.epgId = s["epg_channel_id"]?.string ?? ""
            it.url = "\(base)/live/\(enc(p.username))/\(enc(p.password))/\(sid).\(fmt)"
            it.xtream = true
            if Int(s["tv_archive"]?.number ?? 0) == 1 { it.archive = max(1, Int(s["tv_archive_duration"]?.number ?? 1)) }
            out.append(it)
        }
        return PlaylistContent(channels: out, epgUrl: guideLink(p))
    }

    /// get_vod_categories + get_vod_streams -> movies
    public static func movies(_ p: Playlist, categories: JSON?, streams: JSON) throws -> [Item] {
        guard let list = streams.array else { throw LoadError("Unexpected reply – this account may not include movies") }
        let names = categoryNames(categories)
        let base = normServer(p.server), enc = URLText.component
        return list.enumerated().map { i, s in
            let sid = s["stream_id"]?.string ?? ""
            let ext = nonEmpty(s["container_extension"]?.string) ?? "mp4"
            var it = Item(uid: "\(p.id):m\(sid)", pid: p.id, id: sid, kind: .movie, name: nonEmpty(s["name"]?.string) ?? "Movie \(sid)")
            it.num = i + 1
            it.logo = s["stream_icon"]?.string ?? ""
            it.group = group(s, names)
            it.year = nonEmpty(TextTools.year(s["year"]?.string ?? s["releasedate"]?.string)) ?? TextTools.year(it.name)
            it.rating = TextTools.rating(s["rating"])
            it.added = s["added"]?.number ?? 0
            it.tmdb = tmdb(s)
            it.ext = ext
            it.url = "\(base)/movie/\(enc(p.username))/\(enc(p.password))/\(sid).\(ext)"
            it.xtream = true
            return it
        }
    }

    /// get_series_categories + get_series -> series
    public static func series(_ p: Playlist, categories: JSON?, list: JSON) throws -> [Item] {
        guard let arr = list.array else { throw LoadError("Unexpected reply – this account may not include series") }
        let names = categoryNames(categories)
        return arr.enumerated().map { i, s in
            let sid = s["series_id"]?.string ?? ""
            var it = Item(uid: "\(p.id):s\(sid)", pid: p.id, id: sid, kind: .series, name: nonEmpty(s["name"]?.string) ?? "Series \(sid)")
            it.num = i + 1
            it.logo = s["cover"]?.string ?? ""
            it.group = group(s, names)
            it.year = nonEmpty(TextTools.year(s["releaseDate"]?.string ?? s["release_date"]?.string)) ?? TextTools.year(it.name)
            it.rating = TextTools.rating(s["rating"])
            it.added = s["last_modified"]?.number ?? 0
            it.tmdb = tmdb(s)
            it.runtime = Int(s["episode_run_time"]?.number ?? 0)
            it.plot = s["plot"]?.string ?? ""
            it.cast = s["cast"]?.string ?? ""
            it.genre = s["genre"]?.string ?? ""
            it.xtream = true
            return it
        }
    }

    /// get_series_info's episodes -> seasons of episodes (core.js buildSeasons)
    public static func seasons(of series: Item, _ p: Playlist, info: JSON) -> [Int: [Item]] {
        let base = normServer(p.server), enc = URLText.component
        var flat: [(String, JSON)] = []
        switch info["episodes"] {
        case .array(let arr)?:
            for (i, x) in arr.enumerated() {
                for e in x.array ?? [x] { flat.append((String(i + 1), e)) }
            }
        case .object(let o)?:
            for (k, x) in o { for e in x.array ?? [] { flat.append((k, e)) } }
        default: break
        }
        var seasons: [Int: [Item]] = [:]
        for (key, e) in flat {
            let season = Int(e["season"]?.number ?? JSON.string(key).number ?? 1).nonZero ?? 1
            let num = Int(e["episode_num"]?.number ?? 0)
            let ext = nonEmpty(e["container_extension"]?.string) ?? "mkv"
            let inf = e["info"] ?? .null
            let eid = e["id"]?.string ?? ""
            let title = nonEmpty(e["title"]?.string) ?? "Episode \(num)"
            var it = Item(uid: "\(p.id):e\(eid)", pid: p.id, id: eid, kind: .episode, name: title)
            it.season = season
            it.num = num
            it.title = title
            it.logo = nonEmpty(inf["movie_image"]?.string) ?? series.logo
            it.plot = inf["plot"]?.string ?? ""
            it.duration = inf["duration"]?.string ?? ""
            it.durationSecs = inf["duration_secs"]?.number ?? 0
            it.ext = ext
            it.group = series.name
            it.seriesUid = series.uid
            it.seriesName = series.name
            it.seriesLogo = series.logo
            it.url = "\(base)/series/\(enc(p.username))/\(enc(p.password))/\(eid).\(ext)"
            it.xtream = true
            seasons[season, default: []].append(it)
        }
        for k in seasons.keys { seasons[k]?.sort { $0.num < $1.num } }
        return seasons
    }

    /// get_short_epg -> the next programmes (titles and descriptions come in base64)
    public static func shortGuide(_ j: JSON) -> [Programme] {
        func b64(_ s: String?) -> String {
            guard let s, let d = Data(base64Encoded: s, options: .ignoreUnknownCharacters), let t = String(data: d, encoding: .utf8) else { return s ?? "" }
            return t
        }
        return (j["epg_listings"]?.array ?? []).compactMap { e in
            let start = (e["start_timestamp"]?.number ?? 0) * 1000, end = (e["stop_timestamp"]?.number ?? 0) * 1000
            guard start > 0, end > 0 else { return nil }
            return Programme(start: start, end: end, title: b64(e["title"]?.string), desc: b64(e["description"]?.string))
        }.sorted { $0.start < $1.start }
    }

    // MARK: catch-up

    /// a channel with an archive can play a programme that has started, from its start
    public static func canCatchUp(_ ch: Item, _ prog: Programme, now: Double = Date().timeIntervalSince1970 * 1000) -> Bool {
        ch.archive > 0 && ch.xtream && prog.start < now && prog.start > now - Double(ch.archive) * 86_400_000
    }

    /// "2024-05-01:20-15" in the provider's own time zone (server_info.timezone)
    public static func stamp(_ ms: Double, timeZone: String) -> String {
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.calendar = Calendar(identifier: .gregorian)
        f.timeZone = TimeZone(identifier: timeZone) ?? TimeZone(identifier: "UTC")
        f.dateFormat = "yyyy-MM-dd:HH-mm"
        return f.string(from: Date(timeIntervalSince1970: ms / 1000))
    }

    /// the programme as something to play: the channel from the programme's start, for as long as it lasts
    public static func catchUp(_ ch: Item, _ prog: Programme, _ p: Playlist, timeZone: String) -> Item {
        let enc = URLText.component
        let mins = max(1, Int(((prog.end - prog.start) / 60_000).rounded(.up)))
        var it = ch
        it.uid = "\(ch.uid)@\(Int64(prog.start))"
        it.catchUp = CatchUp(title: prog.title.isEmpty ? "Untitled" : prog.title, start: prog.start, end: prog.end, channelUid: ch.uid)
        it.url = "\(normServer(p.server))/timeshift/\(enc(p.username))/\(enc(p.password))/\(mins)/\(stamp(prog.start, timeZone: timeZone))/\(ch.id).ts"
        return it
    }
}

func nonEmpty(_ s: String?) -> String? {
    guard let s, !s.isEmpty else { return nil }
    return s
}

private extension Int {
    var nonZero: Int? { self == 0 ? nil : self }
}

/// a loading error with a message for the person
public struct LoadError: LocalizedError, Sendable {
    public let message: String
    public init(_ message: String) { self.message = message }
    public var errorDescription: String? { message }
}

public enum URLText {
    /// JavaScript's encodeURIComponent: everything but A–Z a–z 0–9 - _ . ! ~ * ' ( ) percent-encoded
    public static func component(_ s: String) -> String {
        var allowed = CharacterSet(charactersIn: "abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789")
        allowed.insert(charactersIn: "-_.!~*'()")
        return s.addingPercentEncoding(withAllowedCharacters: allowed) ?? s
    }
}
