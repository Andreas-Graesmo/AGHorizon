import Foundation

/// OpenSubtitles.com's REST API v1, as opensubs.rs: the app's key, the person's own account (kept in the keychain,
/// never synced), one login per account, logged in again once when the token has expired.
public actor OpenSubtitles {
    public struct Result: Hashable, Sendable {
        public var fileId: Int
        public var lang: String
        public var release: String
        public var downloads: Int
        public var sdh: Bool
        public var trusted: Bool
        public var ai: Bool
    }

    public struct Failure: LocalizedError {
        public var message: String
        public var errorDescription: String? { message }
    }

    public nonisolated let key: String
    private let base: String
    private let version: String
    private var tokens: [String: String] = [:]   // username -> token

    public init(key: String, base: String = "https://api.opensubtitles.com/api/v1", version: String = "1") {
        self.key = key.trimmingCharacters(in: .whitespacesAndNewlines)
        self.base = base
        self.version = version
    }

    public nonisolated var available: Bool { !key.isEmpty && !key.hasPrefix("$(") }

    private func request(_ path: String, method: String = "GET", body: [String: JSON]? = nil, auth: (user: String, pass: String)? = nil,
                         retried: Bool = false) async throws -> JSON {
        guard available else { throw Failure(message: "OpenSubtitles isn’t available in this build of AG Horizon") }
        guard let url = URL(string: base + path) else { throw Failure(message: "OpenSubtitles: bad request") }
        var r = URLRequest(url: url, timeoutInterval: 20)
        r.httpMethod = method
        r.setValue(key, forHTTPHeaderField: "Api-Key")
        r.setValue("AGHorizon v\(version)", forHTTPHeaderField: "User-Agent")
        r.setValue("application/json", forHTTPHeaderField: "Accept")
        if let body {
            r.setValue("application/json", forHTTPHeaderField: "Content-Type")
            r.httpBody = try JSONEncoder().encode(JSON.object(body))
        }
        if let auth { r.setValue("Bearer \(try await token(auth))", forHTTPHeaderField: "Authorization") }
        let (data, resp) = try await URLSession.shared.data(for: r)
        let status = (resp as? HTTPURLResponse)?.statusCode ?? 0
        let j = (try? JSONDecoder().decode(JSON.self, from: data)) ?? .object([:])
        if status == 401, let auth, !retried {
            tokens[auth.user] = nil   // the token expired: log in again once
            return try await request(path, method: method, body: body, auth: auth, retried: true)
        }
        guard (200..<300).contains(status) else {
            let errors = (j["errors"]?.array ?? []).compactMap(\.string).joined(separator: ", ")
            let msg = j["message"]?.string.flatMap { $0.isEmpty ? nil : $0 } ?? (errors.isEmpty ? "HTTP \(status)" : errors)
            throw Failure(message: "OpenSubtitles: \(msg)")
        }
        return j
    }

    private func token(_ auth: (user: String, pass: String)) async throws -> String {
        if let t = tokens[auth.user] { return t }
        guard !auth.user.isEmpty, !auth.pass.isEmpty else {
            throw Failure(message: "Add your OpenSubtitles username and password in More › Languages and subtitles")
        }
        let j = try await request("/login", method: "POST", body: ["username": .string(auth.user), "password": .string(auth.pass)])
        guard let t = j["token"]?.string, !t.isEmpty else { throw Failure(message: "OpenSubtitles: login failed") }
        tokens[auth.user] = t
        return t
    }

    /// logs in afresh: the downloads allowed and left today
    public func login(user: String, pass: String) async throws -> (allowed: Int?, remaining: Int?) {
        tokens[user] = nil
        _ = try await token((user, pass))
        let u = (try? await request("/infos/user", auth: (user, pass)))?["data"]
        return (u?["allowed_downloads"]?.number.map { Int($0) }, u?["remaining_downloads"]?.number.map { Int($0) })
    }

    /// q: tmdb_id | parent_tmdb_id + season_number + episode_number | query (+ year), and languages
    public func search(_ q: [String: String]) async throws -> [Result] {
        // the API wants the parameters sorted and lower case (it redirects otherwise)
        var c = URLComponents()
        c.queryItems = q.filter { !$0.value.isEmpty }.sorted { $0.key < $1.key }.map { URLQueryItem(name: $0.key, value: $0.value.lowercased()) }
        let qs = (c.percentEncodedQuery ?? "").replacingOccurrences(of: "+", with: "%2B")
        let j = try await request("/subtitles?\(qs)")
        return (j["data"]?.array ?? []).compactMap { s in
            let a = s["attributes"] ?? .object([:])
            let f = a["files"]?[0] ?? .object([:])
            guard let id = f["file_id"]?.number, id > 0 else { return nil }
            return Result(fileId: Int(id), lang: a["language"]?.string ?? "",
                          release: a["release"]?.string.flatMap { $0.isEmpty ? nil : $0 } ?? f["file_name"]?.string ?? "",
                          downloads: Int(a["download_count"]?.number ?? 0),
                          sdh: a["hearing_impaired"] == .bool(true), trusted: a["from_trusted"] == .bool(true),
                          ai: a["ai_translated"] == .bool(true) || a["machine_translated"] == .bool(true))
        }
    }

    /// the subtitle file (.srt), and the downloads left today
    public func download(_ fileId: Int, user: String, pass: String) async throws -> (srt: Data, remaining: Int?) {
        let j = try await request("/download", method: "POST", body: ["file_id": .number(Double(fileId))], auth: (user, pass))
        guard let link = j["link"]?.string, let u = URL(string: link) else {
            throw Failure(message: "OpenSubtitles: \(j["message"]?.string ?? "no download link")")
        }
        var r = URLRequest(url: u, timeoutInterval: 20)
        r.setValue("AGHorizon v\(version)", forHTTPHeaderField: "User-Agent")
        let (data, resp) = try await URLSession.shared.data(for: r)
        guard let h = resp as? HTTPURLResponse, (200..<300).contains(h.statusCode) else {
            throw Failure(message: "OpenSubtitles: download failed")
        }
        return (data, j["remaining"]?.number.map { Int($0) })
    }

    /// best first: the languages in the order wanted, people over machine translations, then the most downloaded
    public static func rank(_ list: [Result], languages: [String]) -> [Result] {
        func r(_ s: Result) -> Int { languages.firstIndex(of: Languages.norm(s.lang)) ?? languages.count }
        return list.enumerated().sorted { a, b in
            let x = a.element, y = b.element
            if r(x) != r(y) { return r(x) < r(y) }
            if x.ai != y.ai { return !x.ai }
            if x.trusted != y.trusted { return x.trusted }
            if x.downloads != y.downloads { return x.downloads > y.downloads }
            return a.offset < b.offset
        }.map(\.element)
    }

    /// what to ask for a movie or an episode: TMDB ids from the provider when it has them, else the title
    public static func queries(_ it: Item, tmdb: String, languages: [String]) -> [[String: String]] {
        let langs = languages.joined(separator: ",")
        var qs: [[String: String]] = []
        if it.kind == .episode {
            let ep = ["season_number": String(it.season), "episode_number": String(it.num), "languages": langs]
            if !tmdb.isEmpty { qs.append(ep.merging(["parent_tmdb_id": tmdb]) { $1 }) }
            qs.append(ep.merging(["query": cleanTitle(it.seriesName.isEmpty ? it.group : it.seriesName)]) { $1 })
        } else {
            if !tmdb.isEmpty { qs.append(["tmdb_id": tmdb, "languages": langs]) }
            qs.append(["query": cleanTitle(it.name), "year": it.year, "languages": langs])
        }
        return qs
    }

    /// "Dune [4K] (2021)" -> "Dune"; "Show - S01E02 …" -> "Show"
    public static func cleanTitle(_ s: String) -> String {
        var t = s.replacingOccurrences(of: #"\[[^\]]*\]|\([^)]*\)"#, with: " ", options: .regularExpression)
        t = t.replacingOccurrences(of: #"\s+-\s+S\d+\s*E\d+.*$"#, with: "", options: [.regularExpression, .caseInsensitive])
        return t.replacingOccurrences(of: #"\s+"#, with: " ", options: .regularExpression).trimmingCharacters(in: .whitespaces)
    }
}

/// Language codes as the web app keeps them (subtitles.js subNorm): one code per language, "nb"/"nn" -> "no"
public enum Languages {
    /// the choices in Settings (audio.js LANG_CHOICES)
    public static let choices = ["ar", "bs", "cs", "da", "de", "el", "en", "es", "fa", "fi", "fr", "he", "hi", "hr", "hu", "is", "it", "ja",
                                 "ko", "ku", "nl", "no", "pa", "pl", "pt", "ro", "ru", "sk", "sl", "so", "sq", "sr", "sv", "ta", "th", "tr",
                                 "uk", "ur", "vi", "zh"]

    private static let three: [String: String] = [
        "nor": "no", "nob": "no", "nno": "no", "eng": "en", "swe": "sv", "dan": "da", "ger": "de", "deu": "de", "fre": "fr", "fra": "fr",
        "spa": "es", "ita": "it", "dut": "nl", "nld": "nl", "fin": "fi", "pol": "pl", "por": "pt", "ara": "ar", "tur": "tr", "rus": "ru",
        "jpn": "ja", "kor": "ko", "chi": "zh", "zho": "zh", "hin": "hi", "gre": "el", "ell": "el", "heb": "he", "cze": "cs", "ces": "cs",
        "hun": "hu", "rum": "ro", "ron": "ro", "ukr": "uk", "per": "fa", "fas": "fa", "ice": "is", "isl": "is", "hrv": "hr", "srp": "sr",
        "bos": "bs", "slk": "sk", "slo": "sk", "slv": "sl", "alb": "sq", "sqi": "sq", "vie": "vi", "tha": "th", "urd": "ur", "tam": "ta",
        "pan": "pa", "som": "so", "kur": "ku",
    ]

    public static func norm(_ code: String) -> String {
        var c = code.trimmingCharacters(in: .whitespaces).lowercased()
        if c.isEmpty || c == "und" { return "" }
        if let x = three[c] { c = x }
        if c.hasPrefix("pt-") { return c }   // pt-br stays its own
        if let dash = c.firstIndex(of: "-") { c = String(c[..<dash]) }
        return c == "nb" || c == "nn" ? "no" : c
    }

    /// "no" -> "Norwegian"
    public static func name(_ code: String) -> String {
        guard !code.isEmpty, code != "und" else { return "Unknown language" }
        return Locale(identifier: "en").localizedString(forLanguageCode: code) ?? code
    }
}
