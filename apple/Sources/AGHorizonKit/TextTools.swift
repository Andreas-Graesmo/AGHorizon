import Foundation

/// Small helpers that must give the same answers as the web app's (public/js/core.js): ids made from them are
/// shared with the other devices through sync.
public enum TextTools {
    /// core.js hashStr(): djb2 over UTF-16 code units, as a 32-bit number in base 36
    public static func hash(_ s: String) -> String {
        var h: Int32 = 5381
        for unit in s.utf16 {
            h = (h &<< 5) &+ h &+ Int32(unit)
        }
        return String(UInt32(bitPattern: h), radix: 36)
    }

    /// core.js normName(): lower case, letters and digits only (the guide matches channels by it; epg.rs too)
    public static func normName(_ s: String) -> String {
        var out = String.UnicodeScalarView()
        for scalar in s.lowercased().unicodeScalars where isLetterOrNumber(scalar) {
            out.append(scalar)
        }
        return String(out)
    }

    private static func isLetterOrNumber(_ s: Unicode.Scalar) -> Bool {
        switch s.properties.generalCategory {
        case .uppercaseLetter, .lowercaseLetter, .titlecaseLetter, .modifierLetter, .otherLetter,
             .decimalNumber, .letterNumber, .otherNumber:
            return true
        default:
            return false
        }
    }

    /// a year (1900–2099) in a text: "2019-05-01", "Film (2019)"
    public static func year(_ s: String?) -> String {
        guard let s, let r = s.range(of: #"\b(19|20)\d{2}\b"#, options: .regularExpression) else { return "" }
        return String(s[r])
    }

    /// a link's file extension: "…/123.mkv?x" -> "mkv"
    public static func ext(_ url: String) -> String {
        let path = url.split(separator: "?", maxSplits: 1).first.map(String.init) ?? url
        guard let r = path.range(of: #"\.([A-Za-z0-9]{2,5})$"#, options: .regularExpression) else { return "" }
        return path[r].dropFirst().lowercased()
    }

    /// up to two letters or digits for a picture that is missing: "BBC One" -> "BB"
    public static func initials(_ name: String) -> String {
        let picked = name.unicodeScalars.filter(isLetterOrNumber).prefix(2)
        let s = String(String.UnicodeScalarView(picked)).uppercased()
        return s.isEmpty ? "?" : s
    }

    /// core.js uidOf(): 8 random letters and digits, a new playlist's or device's id
    public static func randomId() -> String {
        let chars = Array("abcdefghijklmnopqrstuvwxyz0123456789")
        return String((0..<8).map { _ in chars.randomElement()! })
    }

    /// 1:02:03, or 2:03 under an hour
    public static func duration(_ seconds: Double) -> String {
        let s = max(0, Int(seconds.rounded()))
        let h = s / 3600, m = (s % 3600) / 60, x = s % 60
        return h > 0 ? String(format: "%d:%02d:%02d", h, m, x) : String(format: "%d:%02d", m, x)
    }

    /// core.js goodRating(): "7.25" -> "7.3", nothing for 0 or no number
    public static func rating(_ value: JSON?) -> String {
        guard let n = value?.number, n > 0 else { return "" }
        let r = (n * 10).rounded() / 10
        return r == r.rounded() ? String(Int(r)) : String(r)
    }
}
