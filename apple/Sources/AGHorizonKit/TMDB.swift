import Foundation

/// A title from one of TMDB's lists (trending, top rated): what the dashboard matches against the playlists and shows
/// (tmdb.rs tmdb_item)
public struct TMDBTitle: Hashable, Sendable {
    public var id: Int
    public var title: String
    public var original: String
    public var year: String
    public var overview: String
    public var backdrop: String
    public var poster: String
    public var rating: Double
    public var votes: Int

    public init(id: Int, title: String, original: String = "", year: String = "", overview: String = "",
                backdrop: String = "", poster: String = "", rating: Double = 0, votes: Int = 0) {
        self.id = id
        self.title = title
        self.original = original
        self.year = year
        self.overview = overview
        self.backdrop = backdrop
        self.poster = poster
        self.rating = rating
        self.votes = votes
    }

    init(_ x: JSON) {
        func img(_ field: String, _ size: String) -> String {
            guard let p = x[field]?.string, !p.isEmpty else { return "" }
            return "https://image.tmdb.org/t/p/\(size)\(p)"
        }
        let date = x["release_date"]?.string ?? x["first_air_date"]?.string ?? ""
        self.init(id: Int(x["id"]?.number ?? 0),
                  title: x["title"]?.string ?? x["name"]?.string ?? "",
                  original: x["original_title"]?.string ?? x["original_name"]?.string ?? "",
                  year: String(date.prefix(4)),
                  overview: x["overview"]?.string ?? "",
                  backdrop: img("backdrop_path", "w1280"),
                  poster: img("poster_path", "w342"),
                  rating: x["vote_average"]?.number ?? 0,
                  votes: Int(x["vote_count"]?.number ?? 0))
    }
}

/// One title's length and cast (tmdb.rs handle_tmdb)
public struct TMDBDetail: Hashable, Sendable {
    public struct Person: Hashable, Sendable {
        public var name: String
        public var role: String
        public var photo: String
    }
    public var runtime: Int        // minutes (per episode for a series); 0: unknown
    public var poster: String
    public var cast: [Person]
}

/// TMDB with the app's key: this week's trending, the best rated (by genre), and one title's length and cast. Kept as
/// the server keeps them (tmdb.rs): trending 6 hours, lists a day, titles while the app runs.
public actor TMDB {
    public nonisolated let key: String
    private let base: String
    private let fetcher: Fetching
    private var trendingAt: Date?
    private var trendingData: (movie: [TMDBTitle], tv: [TMDBTitle])?
    private var trendingTask: Task<(movie: [TMDBTitle], tv: [TMDBTitle]), Error>?
    private var lists: [String: (at: Date, json: JSON)] = [:]
    private var titles: [String: TMDBDetail] = [:]

    public init(key: String, base: String = "https://api.themoviedb.org/3", fetcher: Fetching = HTTPFetcher()) {
        self.key = key.trimmingCharacters(in: .whitespacesAndNewlines)
        self.base = base
        self.fetcher = fetcher
    }

    /// false: this build has no key, and the pages that need TMDB say so
    public nonisolated var available: Bool { !key.isEmpty && !key.hasPrefix("$(") }

    public struct Unavailable: LocalizedError {
        public var errorDescription: String? { "TMDB isn’t available in this build." }
    }

    private func get(_ path: String) async throws -> JSON {
        guard available else { throw Unavailable() }
        let sep = path.contains("?") ? "&" : "?"
        let k = key.addingPercentEncoding(withAllowedCharacters: .alphanumerics) ?? key
        let d = try await fetcher.data("\(base)\(path)\(sep)api_key=\(k)", ua: "")
        return try JSONDecoder().decode(JSON.self, from: d)
    }

    /// this week's most popular: 40 movies and 40 series; a failed ask is tried again next time
    public func trending() async throws -> (movie: [TMDBTitle], tv: [TMDBTitle]) {
        if let d = trendingData, let at = trendingAt, Date().timeIntervalSince(at) < 6 * 3600 { return d }
        if let t = trendingTask { return try await t.value }
        let t = Task { () async throws -> (movie: [TMDBTitle], tv: [TMDBTitle]) in
            async let m1 = self.page("movie", 1)
            async let m2 = self.page("movie", 2)
            async let t1 = self.page("tv", 1)
            async let t2 = self.page("tv", 2)
            return (try await m1 + m2, try await t1 + t2)
        }
        trendingTask = t
        defer { trendingTask = nil }
        let d = try await t.value
        trendingData = d
        trendingAt = Date()
        return d
    }

    private func page(_ type: String, _ n: Int) async throws -> [TMDBTitle] {
        (try await get("/trending/\(type)/week?page=\(n)")["results"]?.array ?? []).map(TMDBTitle.init)
    }

    private func cached(_ path: String) async throws -> JSON {
        if let c = lists[path], Date().timeIntervalSince(c.at) < 24 * 3600 { return c.json }
        let j = try await get(path)
        if lists.count > 300 { lists.removeAll() }
        lists[path] = (Date(), j)
        return j
    }

    /// TMDB's genres of movies or series: [(id, name)]
    public func genres(tv: Bool) async throws -> [(id: Int, name: String)] {
        let j = try await cached("/genre/\(tv ? "tv" : "movie")/list?language=en")
        return (j["genres"]?.array ?? []).compactMap { g in
            guard let id = g["id"]?.number, let name = g["name"]?.string, !name.isEmpty else { return nil }
            return (Int(id), name)
        }
    }

    /// the best rated first, among titles enough people rated; with genres: titles of any of them. 20 a page.
    public func topRated(tv: Bool, genres: [Int], page: Int) async throws -> (page: Int, pages: Int, results: [TMDBTitle]) {
        let type = tv ? "tv" : "movie"
        let p = min(max(page, 1), 500)
        var path = "/discover/\(type)?sort_by=vote_average.desc&vote_count.gte=\(tv ? 200 : 500)&include_adult=false&language=en-US&page=\(p)"
        if !genres.isEmpty { path += "&with_genres=" + genres.map(String.init).joined(separator: "%7C") }
        let j = try await cached(path)
        let pages = min(Int(j["total_pages"]?.number ?? 1), 500)
        return (p, pages, (j["results"]?.array ?? []).map(TMDBTitle.init))
    }

    /// one title's length and cast (series: everyone across the seasons)
    public func title(tv: Bool, id: String) async throws -> TMDBDetail {
        guard !id.isEmpty, id.count <= 10, id.allSatisfy(\.isASCII), Int(id) != nil else { throw Unavailable() }
        let ck = "\(tv ? "tv" : "movie"):\(id)"
        if let t = titles[ck] { return t }
        let credits = tv ? "aggregate_credits" : "credits"
        let j = try await get("/\(tv ? "tv" : "movie")/\(id)?append_to_response=\(credits)")
        var runtime: Double = 0
        if tv {
            runtime = j["episode_run_time"]?[0]?.number ?? j["last_episode_to_air"]?["runtime"]?.number ?? 0
        } else {
            runtime = j["runtime"]?.number ?? 0
        }
        let cast = (j[credits]?["cast"]?.array ?? []).prefix(12).map { c -> TMDBDetail.Person in
            let role = c["character"]?.string.flatMap { $0.isEmpty ? nil : $0 } ?? c["roles"]?[0]?["character"]?.string ?? ""
            let photo = c["profile_path"]?.string.map { "https://image.tmdb.org/t/p/w185\($0)" } ?? ""
            return .init(name: c["name"]?.string ?? "", role: role, photo: photo)
        }
        let poster = j["poster_path"]?.string.map { "https://image.tmdb.org/t/p/w500\($0)" } ?? ""
        let d = TMDBDetail(runtime: runtime.isFinite ? Int(runtime) : 0, poster: poster, cast: Array(cast))
        if titles.count > 200 { titles.removeAll() }
        titles[ck] = d
        return d
    }
}

/// Trending and Top rated against the playlists (trending.js): which of TMDB's titles are in them
public enum Trending {
    private static let prefix = try! NSRegularExpression(pattern: #"^\s*[A-Z]{2,4}\s*[-|:]\s+"#)
    private static let brackets = try! NSRegularExpression(pattern: #"\[[^\]]*\]|\([^)]*\)"#)
    private static let quality = try! NSRegularExpression(pattern: #"\b(4k|uhd|fhd|hd|sd|hevc|h265|multi[- ]?subs?)\b"#, options: .caseInsensitive)
    private static let cam = try! NSRegularExpression(pattern: #"\[(hd)?(cam|ts|tc|telesync)\]"#, options: .caseInsensitive)

    private static func replace(_ re: NSRegularExpression, _ s: String, _ with: String) -> String {
        re.stringByReplacingMatches(in: s, range: NSRange(s.startIndex..., in: s), withTemplate: with)
    }

    /// a provider's title cleaned up for comparing: "NO - Dune: Part Two [4K] (2024)" -> "duneparttwo"
    public static func key(_ name: String) -> String {
        var s = replace(prefix, name, "")
        s = replace(brackets, s, " ")
        s = replace(quality, s, " ")
        return TextTools.normName(s)
    }

    /// filmed in a cinema ([CAM], [TS]): not worth showing
    public static func isCam(_ name: String) -> Bool {
        cam.firstMatch(in: name, range: NSRange(name.startIndex..., in: name)) != nil
    }

    /// One catalogue (a playlist's movies or series) by TMDB id and by cleaned title: built once per list
    public struct Index: Sendable {
        var byId: [String: Item] = [:]
        var byKey: [String: [Item]] = [:]

        public init(_ items: [Item]) {
            for it in items where !Trending.isCam(it.name) {
                if !it.tmdb.isEmpty, byId[it.tmdb] == nil { byId[it.tmdb] = it }
                let k = Trending.key(it.name)
                if !k.isEmpty { byKey[k, default: []].append(it) }
            }
        }
    }

    /// The titles (in TMDB's order) found in the catalogues, the preferred playlist's first. By TMDB id when the
    /// provider sends it; otherwise by title and year. A title without a year counts only when it's the only one of that
    /// name, so a remake or another film with the same name isn't shown by mistake.
    public static func match(_ titles: [TMDBTitle], _ catalogues: [Index]) -> [(it: Item, t: TMDBTitle)] {
        var out: [(it: Item, t: TMDBTitle)] = []
        var seen = Set<String>()
        for t in titles {
            var hit: Item?
            for ix in catalogues {
                hit = ix.byId[String(t.id)]
                if hit == nil {
                    var keys: [String] = []
                    for k in [key(t.title), key(t.original)] where !k.isEmpty && !keys.contains(k) { keys.append(k) }
                    let cands = keys.flatMap { ix.byKey[$0] ?? [] }
                    hit = cands.first { !$0.year.isEmpty && $0.year == t.year } ?? (cands.count == 1 && cands[0].year.isEmpty ? cands[0] : nil)
                }
                if hit != nil { break }
            }
            if let h = hit, seen.insert(h.uid).inserted { out.append((h, t)) }
        }
        return out
    }

    /// Does the provider's length (minutes) fit TMDB's? Off by more than 15 minutes and a quarter: no (a trailer, part
    /// of a cinema recording, the wrong film). Unknown on either side: yes.
    public static func lengthsMatch(_ ours: Double, _ tmdb: Double) -> Bool {
        ours == 0 || tmdb == 0 || abs(ours - tmdb) <= max(15, tmdb * 0.25)
    }

    /// a movie's length in seconds from its details (workspace.js runtimeSecs)
    public static func runtimeSecs(_ info: JSON) -> Double {
        var sec = info["duration_secs"]?.number ?? 0
        if sec == 0, let d = info["duration"]?.string {
            let parts = d.split(separator: ":", omittingEmptySubsequences: false)
            if (2...3).contains(parts.count), parts.allSatisfy({ !$0.isEmpty && $0.allSatisfy(\.isASCII) && Int($0) != nil }) {
                let n = parts.map { Double($0) ?? 0 }
                sec = n.count == 3 ? n[0] * 3600 + n[1] * 60 + n[2] : n[0] * 60 + n[1]
            }
        }
        if sec == 0 { sec = (info["episode_run_time"]?.number ?? 0) * 60 }
        if sec == 0 { sec = (info["runtime"]?.number ?? 0) * 60 }
        return sec.isFinite ? sec : 0
    }
}
