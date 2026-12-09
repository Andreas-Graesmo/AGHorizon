import Foundation

/// M3U playlists (core.js parseM3U): channels, and the movies and series some providers put in them ("/movie/" and
/// "/series/" links). Ids come from hashing the name and link, as in the web app.
public enum M3U {
    public static func looksLikeM3U(_ text: Substring) -> Bool {
        let head = text.prefix(4000)
        return head.contains("#EXTM3U") || head.contains("#EXTINF")
    }

    /// `key="value"` pairs, keys in lower case (JavaScript's \w: letters, digits and _, and -)
    private static let attrRe = try! NSRegularExpression(pattern: #"([A-Za-z0-9_-]+)="([^"]*)""#)

    private static func attributes(_ s: String) -> [String: String] {
        var o: [String: String] = [:]
        let ns = s as NSString
        for m in attrRe.matches(in: s, range: NSRange(location: 0, length: ns.length)) {
            o[ns.substring(with: m.range(at: 1)).lowercased()] = ns.substring(with: m.range(at: 2))
        }
        return o
    }

    private static func withoutAttributes(_ s: String) -> String {
        let ns = s as NSString
        return attrRe.stringByReplacingMatches(in: s, range: NSRange(location: 0, length: ns.length), withTemplate: "")
    }

    public static func parse(_ text: String, _ p: Playlist) -> PlaylistContent {
        var channels: [Item] = [], movies: [Item] = [], episodes: [Item] = []
        var seen: [String: Int] = [:]
        var epgUrls: [String] = []
        var cur: (a: [String: String], name: String)?
        var grp = ""
        var body = Substring(text)
        if body.hasPrefix("\u{FEFF}") { body = body.dropFirst() }
        // lines as JS's split(/\r?\n/): a lone \r is not a line break
        for raw in body.split(omittingEmptySubsequences: true, whereSeparator: { $0 == "\n" || $0 == "\r\n" }) {
            let line = raw.trimmingCharacters(in: .whitespaces)
            if line.isEmpty { continue }
            if line.hasPrefix("#EXTM3U") {
                let a = attributes(line)
                if let u = nonEmpty(a["url-tvg"]) ?? nonEmpty(a["x-tvg-url"]) ?? nonEmpty(a["tvg-url"]) {
                    epgUrls = u.split(separator: ",").map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }
                }
            } else if line.hasPrefix("#EXTINF") {
                let info = line.firstIndex(of: ":").map { String(line[line.index(after: $0)...]) } ?? ""
                let stripped = withoutAttributes(info)
                let name = stripped.firstIndex(of: ",").map { String(stripped[stripped.index(after: $0)...]) } ?? stripped
                cur = (attributes(info), name.trimmingCharacters(in: .whitespaces))
            } else if line.hasPrefix("#EXTGRP:") {
                grp = String(line.dropFirst(8)).trimmingCharacters(in: .whitespaces)
            } else if !line.hasPrefix("#") {
                guard line.range(of: #"^[a-z][a-z0-9+.-]*://"#, options: [.regularExpression, .caseInsensitive]) != nil else {
                    cur = nil
                    continue
                }
                let a = cur?.a ?? [:]
                let name = nonEmpty(cur?.name) ?? nonEmpty(a["tvg-name"]) ?? line
                var key = TextTools.hash(name + "|" + line)
                let n = seen[key] ?? 0
                seen[key] = n + 1
                if n > 0 { key += "-\(n)" }
                var item = Item(uid: "\(p.id):\(key)", pid: p.id, id: key, name: name)
                item.num = channels.count + movies.count + episodes.count + 1
                item.logo = a["tvg-logo"] ?? ""
                item.group = nonEmpty(a["group-title"]) ?? nonEmpty(grp) ?? "Uncategorized"
                item.epgId = a["tvg-id"] ?? ""
                item.url = line
                if line.range(of: "/movie/", options: .caseInsensitive) != nil {
                    item.kind = .movie
                    item.ext = nonEmpty(TextTools.ext(line)) ?? "mp4"
                    item.year = TextTools.year(name)
                    movies.append(item)
                } else if line.range(of: "/series/", options: .caseInsensitive) != nil {
                    item.kind = .episode
                    item.ext = nonEmpty(TextTools.ext(line)) ?? "mkv"
                    episodes.append(item)
                } else {
                    channels.append(item)
                }
                cur = nil
            }
        }
        return PlaylistContent(channels: channels, movies: movies, series: groupEpisodes(episodes, p),
                               epgUrl: nonEmpty(p.epgUrl) ?? epgUrls.first ?? "")
    }

    private static let episodeRe = try! NSRegularExpression(
        pattern: #"^(.*?)[\s._-]*(?:[Ss](\d{1,3})[\s._-]*[Ee](\d{1,4})|\b(\d{1,2})x(\d{2,3})\b)"#)

    /// flat ".../series/..." entries -> series -> seasons -> episodes, by S01E02 or 1x02 in the title
    static func groupEpisodes(_ episodes: [Item], _ p: Playlist) -> [Item] {
        var order: [String] = []
        var map: [String: Item] = [:]
        for e in episodes {
            let ns = e.name as NSString
            let m = episodeRe.firstMatch(in: e.name, range: NSRange(location: 0, length: ns.length))
            func group(_ i: Int) -> String? {
                guard let m, m.range(at: i).location != NSNotFound else { return nil }
                return ns.substring(with: m.range(at: i))
            }
            let sname = nonEmpty(group(1)?.trimmingCharacters(in: .whitespacesAndNewlines)) ?? e.name
            if map[sname] == nil {
                let h = TextTools.hash(sname)
                var s = Item(uid: "\(p.id):s\(h)", pid: p.id, id: h, kind: .series, name: sname)
                s.num = map.count + 1
                s.logo = e.logo
                s.group = e.group
                s.seasons = [:]
                map[sname] = s
                order.append(sname)
            }
            let season = m != nil ? Int(group(2) ?? group(4) ?? "1") ?? 1 : 1
            let count = map[sname]!.seasons?[season]?.count ?? 0
            let num = m != nil ? Int(group(3) ?? group(5) ?? "") ?? count + 1 : count + 1
            var ep = e
            ep.kind = .episode
            ep.season = season
            ep.num = num
            ep.title = e.name
            ep.name = m != nil ? String(format: "S%02dE%02d · %@", season, num, e.name) : e.name
            ep.seriesUid = map[sname]!.uid
            ep.seriesName = sname
            ep.seriesLogo = map[sname]!.logo
            map[sname]!.seasons![season, default: []].append(ep)
        }
        return order.map { name in
            var s = map[name]!
            for k in s.seasons!.keys { s.seasons![k]!.sort { $0.num < $1.num } }
            return s
        }
    }
}
