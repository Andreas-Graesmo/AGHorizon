import Foundation

/// A playlist as the web app saves it (tuner.playlists): an Xtream account, an M3U link, or an M3U file. The
/// password is kept in the keychain (Store), never in these fields on disk, and never synced.
public struct Playlist: Codable, Hashable, Identifiable, Sendable {
    public enum Kind: String, Codable, Sendable { case xtream, m3u, file }

    public var id: String
    public var name: String
    public var type: Kind
    public var server: String = ""
    public var username: String = ""
    public var password: String = ""
    public var format: String = "m3u8"   // Xtream live streams: "m3u8" (Automatic: MPEG-TS first in the app), "ts" or "hls"
    public var url: String = ""
    public var fileName: String = ""
    public var epgUrl: String = ""
    public var ua: String = ""          // a user agent the provider wants
    public var added: Double = 0        // ms since 1970, as Date.now()
    public var updated: Double = 0

    public init(id: String = TextTools.randomId(), name: String, type: Kind) {
        self.id = id
        self.name = name
        self.type = type
        self.added = Date().timeIntervalSince1970 * 1000
    }

    enum CodingKeys: String, CodingKey {
        case id, name, type, server, username, password, format, url, fileName, epgUrl, ua, added, updated
    }

    // older or partial records: what's missing takes its default
    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decode(String.self, forKey: .id)
        name = try c.decodeIfPresent(String.self, forKey: .name) ?? ""
        type = try c.decodeIfPresent(Kind.self, forKey: .type) ?? .m3u
        server = try c.decodeIfPresent(String.self, forKey: .server) ?? ""
        username = try c.decodeIfPresent(String.self, forKey: .username) ?? ""
        password = try c.decodeIfPresent(String.self, forKey: .password) ?? ""
        format = try c.decodeIfPresent(String.self, forKey: .format) ?? "m3u8"
        url = try c.decodeIfPresent(String.self, forKey: .url) ?? ""
        fileName = try c.decodeIfPresent(String.self, forKey: .fileName) ?? ""
        epgUrl = try c.decodeIfPresent(String.self, forKey: .epgUrl) ?? ""
        ua = try c.decodeIfPresent(String.self, forKey: .ua) ?? ""
        added = try c.decodeIfPresent(Double.self, forKey: .added) ?? 0
        updated = try c.decodeIfPresent(Double.self, forKey: .updated) ?? 0
    }

    /// The key sync knows this playlist by: the same account or link gives the same key on every device
    /// (sync.js playlistKeys()), a hash, so the login stays here.
    public var syncIdentity: String {
        switch type {
        case .xtream: return "x|\(Xtream.normServer(server).lowercased())|\(username)"
        case .file: return "f|\(fileName.isEmpty ? name : fileName)"
        case .m3u: return "u|\(url)"
        }
    }
}

/// What a list shows and the player plays: a live channel, a movie, a series or an episode. The same fields as
/// the web app's items (core.js), so snapshots of them (favorites, history) sync with the other devices.
/// Not Identifiable: `id` is the provider's id, the same in two playlists; lists go by `uid`.
public struct Item: Codable, Hashable, Sendable {
    public enum Kind: String, Codable, Sendable { case live, movie, series, episode }

    public var uid: String          // "<playlist id>:<id>"
    public var pid: String
    public var id: String
    public var kind: Kind = .live
    public var num: Int = 0
    public var name: String
    public var logo: String = ""
    public var group: String = ""
    public var epgId: String = ""
    public var url: String = ""
    public var xtream: Bool = false
    public var archive: Int = 0     // catch-up: days the channel keeps
    // movies and series
    public var year: String = ""
    public var rating: String = ""
    public var added: Double = 0
    public var tmdb: String = ""
    public var ext: String = ""
    public var runtime: Int = 0     // minutes per episode
    public var plot: String = ""
    public var cast: String = ""
    public var genre: String = ""
    // episodes
    public var season: Int = 0
    public var title: String = ""
    public var duration: String = ""
    public var durationSecs: Double = 0
    public var seriesUid: String = ""
    public var seriesName: String = ""
    public var seriesLogo: String = ""
    /// M3U series: their episodes come with the playlist, by season
    public var seasons: [Int: [Item]]?
    /// a programme played from the channel's archive
    public var catchUp: CatchUp?

    public var isVod: Bool { kind != .live }

    public init(uid: String, pid: String, id: String, kind: Kind = .live, name: String) {
        self.uid = uid
        self.pid = pid
        self.id = id
        self.kind = kind
        self.name = name
    }

    /// which section it is in: an episode is in Series
    public var mode: Mode {
        switch kind {
        case .live: return .live
        case .movie: return .movie
        case .series, .episode: return .series
        }
    }
}

/// A programme played from a channel's archive: what it is, and the channel it was on
public struct CatchUp: Codable, Hashable, Sendable {
    public var title: String
    public var start: Double
    public var end: Double
    public var channelUid: String
}

/// The three sections of a playlist
public enum Mode: String, Codable, CaseIterable, Sendable { case live, movie, series }

/// What a playlist holds: its live channels, and for M3U also its movies and series; its guide's link
public struct PlaylistContent: Sendable {
    public var channels: [Item]
    public var movies: [Item]
    public var series: [Item]
    public var epgUrl: String

    public init(channels: [Item], movies: [Item] = [], series: [Item] = [], epgUrl: String = "") {
        self.channels = channels
        self.movies = movies
        self.series = series
        self.epgUrl = epgUrl
    }
}

/// A programme in the guide: start and end (ms since 1970), title, description – the web app's [start, end, title, desc]
public struct Programme: Codable, Hashable, Sendable {
    public var start: Double
    public var end: Double
    public var title: String
    public var desc: String

    public init(start: Double, end: Double, title: String, desc: String = "") {
        self.start = start
        self.end = end
        self.title = title
        self.desc = desc
    }
}
