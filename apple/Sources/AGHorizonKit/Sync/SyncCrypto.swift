import Foundation
#if canImport(CryptoKit)
import CryptoKit
#endif

/// Sync's code, keys and encryption, exactly as the web app's (public/js/sync-core.js), so every device reads what
/// the others write.
///
/// The sync code is 128 random bits. From it come the vault id (which rows are ours), an access token (proves we may
/// read and write them; the server keeps only its hash) and the AES-256-GCM key, which never leaves the device.
public enum SyncCode {
    static let alphabet = Array("0123456789ABCDEFGHJKMNPQRSTVWXYZ")   // Crockford base32: no I, L, O or U
    static let secretBytes = 16

    private static func check(_ s: [Character]) -> Int {
        var sum = 0
        for (i, c) in s.enumerated() { sum = (sum + (i + 1) * (alphabet.firstIndex(of: c) ?? -1)) % 31 }
        return (sum % 31 + 31) % 31
    }

    /// 16 bytes -> "K7QM-2X9P-4T8W-ZR3N-H6VD-JC5B-Q8E"
    public static func code(from secret: [UInt8]) -> String {
        var out: [Character] = []
        var val = 0, bits = 0
        for b in secret {
            val = (val << 8) | Int(b); bits += 8
            while bits >= 5 { out.append(alphabet[(val >> (bits - 5)) & 31]); bits -= 5 }
            val &= (1 << bits) - 1
        }
        if bits > 0 { out.append(alphabet[(val << (5 - bits)) & 31]) }
        out.append(alphabet[check(out)])
        return stride(from: 0, to: out.count, by: 4).map { String(out[$0..<min($0 + 4, out.count)]) }.joined(separator: "-")
    }

    /// what someone typed -> the 16 bytes, or nil when it isn't a whole, correct code. Forgiving about case, spaces
    /// and dashes; I and L read as 1, O as 0.
    public static func secret(from text: String) -> [UInt8]? {
        let s = Array(text.uppercased().filter { $0.isASCII && ($0.isLetter || $0.isNumber) }
            .map { $0 == "I" || $0 == "L" ? "1" : $0 == "O" ? "0" : $0 })
        let len = (secretBytes * 8 + 4) / 5
        guard s.count == len + 1, s.allSatisfy({ alphabet.contains($0) }) else { return nil }
        let body = Array(s[0..<len])
        guard alphabet[check(body)] == s[len] else { return nil }
        var out = [UInt8](repeating: 0, count: secretBytes)
        var val = 0, bits = 0, n = 0
        for c in body {
            val = (val << 5) | alphabet.firstIndex(of: c)!; bits += 5
            if bits >= 8 { if n < out.count { out[n] = UInt8((val >> (bits - 8)) & 255); n += 1 }; bits -= 8 }
            val &= (1 << bits) - 1
        }
        return n == out.count && val == 0 ? out : nil   // the last bits are padding and must be 0
    }

    public static func newSecret() -> [UInt8] {
        var b = [UInt8](repeating: 0, count: secretBytes)
        for i in b.indices { b[i] = UInt8.random(in: 0...255) }
        return b
    }
}

#if canImport(CryptoKit)
/// The three values made from a sync code (HKDF-SHA256, salt "ag-horizon-sync-v1")
public struct SyncKeys: Sendable {
    public let vaultId: String
    public let token: String
    let key: SymmetricKey

    public init(secret: [UInt8]) {
        let base = SymmetricKey(data: secret)
        let salt = Data("ag-horizon-sync-v1".utf8)
        func derive(_ info: String) -> SymmetricKey {
            HKDF<SHA256>.deriveKey(inputKeyMaterial: base, salt: salt, info: Data(info.utf8), outputByteCount: 32)
        }
        vaultId = derive("vault-id").hex
        token = derive("access-token").hex
        key = derive("data-key")
    }

    /// object -> JSON -> gzip -> AES-GCM, as [12-byte IV | ciphertext + tag]. A new IV every time; the AAD
    /// ("<vault>|<device>") ties it to the row it is stored in.
    public func seal(_ obj: JSON, aad: String) throws -> Data {
        let zipped = try Gzip.compress(obj.data())
        let box = try AES.GCM.seal(zipped, using: key, nonce: AES.GCM.Nonce(), authenticating: Data(aad.utf8))
        guard let combined = box.combined else { throw LoadError("Encryption failed") }
        return combined
    }

    /// throws when the data was changed, belongs to another row, or was made with another code
    public func open(_ bytes: Data, aad: String) throws -> JSON {
        let box = try AES.GCM.SealedBox(combined: bytes)
        let plain = try AES.GCM.open(box, using: key, authenticating: Data(aad.utf8))
        return try JSON.parse(Gzip.decompress(plain))
    }
}

extension SymmetricKey {
    var hex: String { withUnsafeBytes { Data($0) }.map { String(format: "%02x", $0) }.joined() }
}

public extension Data {
    var sha256Hex: String { SHA256.hash(data: self).map { String(format: "%02x", $0) }.joined() }
}
#endif
