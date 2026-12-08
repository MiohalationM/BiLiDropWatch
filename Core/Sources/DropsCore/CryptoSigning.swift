import CommonCrypto
import CryptoKit
import Foundation

public struct CookieHealth: Sendable, Equatable {
    public let hasSessdata: Bool
    public let hasCSRF: Bool
    public let hasUID: Bool

    public var isComplete: Bool { hasSessdata && hasCSRF && hasUID }

    public var missingSummary: String? {
        if !hasSessdata { return "登录已失效，请重新扫码" }
        if !hasCSRF { return "缺少领奖权限，建议重新扫码" }
        if !hasUID { return "缺少账号标识，建议重新扫码" }
        return nil
    }

    public init(hasSessdata: Bool, hasCSRF: Bool, hasUID: Bool) {
        self.hasSessdata = hasSessdata
        self.hasCSRF = hasCSRF
        self.hasUID = hasUID
    }
}

/// Bilibili WBI query signing, x25Kn HMAC-chain signing, session identities, and cookie normalization.
public enum BilibiliSigning: Sendable {
    public static let mixinKeyEncTab: [Int] = [
        46, 47, 18, 2, 53, 8, 23, 32,
        15, 50, 10, 31, 58, 3, 45, 35,
        27, 43, 5, 49, 33, 9, 42, 19,
        29, 28, 14, 39, 12, 38, 41, 13,
        37, 48, 7, 16, 24, 55, 40, 61,
        26, 17, 0, 1, 60, 51, 30, 4,
        22, 25, 54, 21, 56, 59, 6, 63,
        57, 62, 11, 36, 20, 34, 44, 52,
    ]

    /// Compute the 32-character WBI mixin key from imgKey + subKey.
    public static func mixinKey(imgKey: String, subKey: String) -> String {
        let raw = Array((imgKey + subKey).utf8)
        var result = [UInt8]()
        result.reserveCapacity(32)
        for index in mixinKeyEncTab where index < raw.count {
            result.append(raw[index])
            if result.count == 32 { break }
        }
        return String(decoding: result, as: UTF8.self)
    }

    /// Extract the WBI key stem from a URL such as `https://i0.hdslb.com/bfs/wbi/7cd084941338484aae1ad9425b84077c.png`.
    public static func extractWbiKey(from url: String) -> String {
        let tail = url.split(separator: "/").last.map(String.init) ?? url
        return tail.split(separator: ".", maxSplits: 1).first.map(String.init) ?? tail
    }

    /// Strict RFC 3986 percent-encoding matching Python's `urllib.parse.quote(s, safe="")`.
    public static func rfc3986Encode(_ value: String) -> String {
        let hexDigits = Array("0123456789ABCDEF".utf8)
        var output = [UInt8]()
        output.reserveCapacity(value.utf8.count * 3)
        for byte in value.utf8 {
            if (byte >= 65 && byte <= 90)      // A-Z
                || (byte >= 97 && byte <= 122) // a-z
                || (byte >= 48 && byte <= 57)  // 0-9
                || byte == 45 || byte == 46    // - .
                || byte == 95 || byte == 126   // _ ~
            {
                output.append(byte)
            } else {
                output.append(37) // %
                output.append(hexDigits[Int(byte >> 4)])
                output.append(hexDigits[Int(byte & 0x0F)])
            }
        }
        return String(decoding: output, as: UTF8.self)
    }

    /// Sign a query parameter list with WBI `wts` and `w_rid`, returning the encoded query string.
    public static func wbiSignedQuery(
        params: [(String, String)],
        mixinKey: String,
        timestamp: Int = Int(Date().timeIntervalSince1970)
    ) -> String {
        var merged = params
        merged.removeAll { $0.0 == "wts" || $0.0 == "w_rid" }
        merged.append(("wts", String(timestamp)))
        merged.sort { $0.0 < $1.0 }

        let strippedChars = Set("!'()*")
        let encodedPairs = merged.map { key, value in
            let filtered = String(value.filter { !strippedChars.contains($0) })
            return "\(rfc3986Encode(key))=\(rfc3986Encode(filtered))"
        }
        let query = encodedPairs.joined(separator: "&")
        let digest = Insecure.MD5.hash(data: Data((query + mixinKey).utf8))
        let wRid = digest.map { String(format: "%02x", $0) }.joined()
        return "\(query)&w_rid=\(wRid)"
    }

    /// Compute the x25Kn/X HMAC signature `s` using the exact JSON key ordering expected by Bilibili.
    public static func calcHeartbeatSign(
        parentID: Int,
        areaID: Int,
        seqID: Int,
        roomID: Int,
        buvid: String,
        uuid: String,
        ets: Int,
        time: Int,
        ts: Int64,
        secretKey: String,
        secretRule: [Int]
    ) -> String {
        var digest = "{"
            + "\"platform\":\"web\","
            + "\"parent_id\":\(parentID),"
            + "\"area_id\":\(areaID),"
            + "\"seq_id\":\(seqID),"
            + "\"room_id\":\(roomID),"
            + "\"buvid\":\"\(jsonEscaped(buvid))\","
            + "\"uuid\":\"\(jsonEscaped(uuid))\","
            + "\"ets\":\(ets),"
            + "\"time\":\(time),"
            + "\"ts\":\(ts)"
            + "}"

        let keyData = Data(secretKey.utf8)
        for rule in secretRule {
            guard let algorithm = hmacAlgorithm(for: rule) else { continue }
            digest = hmacHex(algorithm: algorithm, key: keyData, message: Data(digest.utf8))
        }
        return digest
    }

    /// Generate an isolated per-route `AUTO...` LIVE_BUVID identifier.
    public static func makeSessionBuvid() -> String {
        var rng = SystemRandomNumberGenerator()
        let high = UInt64.random(in: 0..<100_000_000, using: &rng)
        let low = UInt64.random(in: 0..<100_000_000, using: &rng)
        return String(format: "AUTO%08llu%08llu", high, low)
    }

    /// Generate a lowercase UUID string for a watch route.
    public static func makeSessionDeviceUUID() -> String {
        UUID().uuidString.lowercased()
    }

    /// Parse a Cookie header string into ordered (name, value) pairs, keeping the latest value per name.
    public static func parseCookieHeader(_ header: String) -> [(String, String)] {
        var order: [String] = []
        var values: [String: String] = [:]
        for part in header.split(separator: ";") {
            let trimmed = part.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !trimmed.isEmpty, let eq = trimmed.firstIndex(of: "=") else { continue }
            let name = String(trimmed[..<eq]).trimmingCharacters(in: .whitespaces)
            var value = String(trimmed[trimmed.index(after: eq)...]).trimmingCharacters(in: .whitespaces)
            if value.count >= 2, value.hasPrefix("\""), value.hasSuffix("\"") {
                value = String(value.dropFirst().dropLast())
            }
            guard !name.isEmpty else { continue }
            if values[name] == nil { order.append(name) }
            values[name] = value
        }
        return order.compactMap { name in values[name].map { (name, $0) } }
    }

    /// Preserve the original device cookies (`buvid3`/`buvid4`/`LIVE_BUVID`); only synthesize `buvid3` if absent.
    public static func normalizedCookieHeader(_ header: String) -> (header: String, map: [String: String]) {
        var pairs = parseCookieHeader(header)
        var map = Dictionary(uniqueKeysWithValues: pairs)
        if map["buvid3"] == nil || map["buvid3"]?.isEmpty == true {
            let fallback = "\(UUID().uuidString.lowercased())infoc"
            pairs.removeAll { $0.0 == "buvid3" }
            pairs.append(("buvid3", fallback))
            map["buvid3"] = fallback
        }
        let joined = pairs.map { "\($0.0)=\($0.1)" }.joined(separator: "; ")
        return (joined, map)
    }

    /// Inspect Cookie header for required login, CSRF claiming, and viewer UID tokens.
    public static func inspectCookieHealth(_ header: String) -> CookieHealth {
        let map = Dictionary(uniqueKeysWithValues: parseCookieHeader(header))
        let hasSessdata = !(map["SESSDATA"]?.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ?? true)
        let hasCSRF = !(map["bili_jct"]?.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ?? true)
        let hasUID = !(map["DedeUserID"]?.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ?? true)
        return CookieHealth(hasSessdata: hasSessdata, hasCSRF: hasCSRF, hasUID: hasUID)
    }

    /// Normalize and validate Bilibili CDN / official media URLs over HTTPS.
    public static func httpsMediaURL(_ raw: String?) -> URL? {
        guard var text = raw?.trimmingCharacters(in: .whitespacesAndNewlines), !text.isEmpty else {
            return nil
        }
        if text.hasPrefix("//") {
            text = "https:" + text
        } else if text.lowercased().hasPrefix("http://") {
            text = "https://" + text.dropFirst("http://".count)
        }
        guard let url = URL(string: text),
              url.scheme?.lowercased() == "https",
              url.user == nil,
              url.password == nil,
              let rawHost = url.host?.lowercased() else {
            return nil
        }
        // Strip at most ONE trailing FQDN dot; reject leading dots, multiple trailing dots, and empty labels ("..").
        let host = rawHost.hasSuffix(".") ? String(rawHost.dropLast()) : rawHost
        guard !host.isEmpty,
              !host.hasPrefix("."),
              !host.hasSuffix("."),
              !host.contains("..") else {
            return nil
        }
        let allowed = host == "hdslb.com"
            || host.hasSuffix(".hdslb.com")
            || host == "bilibili.com"
            || host.hasSuffix(".bilibili.com")
        return allowed ? url : nil
    }

    /// Redact sensitive Bilibili session/CSRF tokens and `Cookie:` headers from error messages or response snippets.
    public static func redactSecrets(_ text: String) -> String {
        guard !text.isEmpty else { return text }
        var output = text
        for (regex, template) in secretRedactionRules {
            let range = NSRange(output.startIndex..., in: output)
            output = regex.stringByReplacingMatches(in: output, options: [], range: range, withTemplate: template)
        }
        return output
    }

    private static let secretRedactionRules: [(NSRegularExpression, String)] = {
        let specs: [(String, String)] = [
            (#"(?i)(\bcookie\s*:\s*)([^\r\n]+)"#, "$1[REDACTED]"),
            (#"(?i)(\b(?:SESSDATA|bili_jct|csrf_token|csrf|ac_time_value)\s*(?:=|%3[dD])\s*)([^&\s;,"'\}\]]+)"#, "$1[REDACTED]"),
            (#"(?i)(["']?\b(?:SESSDATA|bili_jct|csrf_token|csrf|ac_time_value)\b["']?\s*:\s*)(?:"[^"]*"|'[^']*'|[^,\s\}\]]+)"#, "$1\"[REDACTED]\""),
        ]
        return specs.compactMap { pattern, template in
            guard let regex = try? NSRegularExpression(pattern: pattern) else { return nil }
            return (regex, template)
        }
    }()

    /// Return a privacy-safe identity for deduplicating aliases of the same Bilibili account.
    public static func accountIdentity(cookie: String) -> String {
        let normalized = cookie.trimmingCharacters(in: .whitespacesAndNewlines)
        let map = Dictionary(uniqueKeysWithValues: parseCookieHeader(normalized))
        if let uid = map["DedeUserID"]?.trimmingCharacters(in: .whitespaces), !uid.isEmpty {
            return "uid:\(uid)"
        }
        let sessdata = map["SESSDATA"]?.trimmingCharacters(in: .whitespaces) ?? ""
        let csrf = map["bili_jct"]?.trimmingCharacters(in: .whitespaces) ?? ""
        if !sessdata.isEmpty || !csrf.isEmpty {
            let material = "\(sessdata)\u{1F}\(csrf)"
            return "auth:" + sha256Hex(material)
        }
        return "cookie:" + sha256Hex(normalized)
    }

    static func jsonEscaped(_ value: String) -> String {
        var out = ""
        out.reserveCapacity(value.count)
        for scalar in value.unicodeScalars {
            switch scalar {
            case "\"": out += "\\\""
            case "\\": out += "\\\\"
            case "\u{08}": out += "\\b"
            case "\u{0C}": out += "\\f"
            case "\n": out += "\\n"
            case "\r": out += "\\r"
            case "\t": out += "\\t"
            default:
                if scalar.value < 0x20 {
                    out += String(format: "\\u%04x", scalar.value)
                } else {
                    out.unicodeScalars.append(scalar)
                }
            }
        }
        return out
    }

    private static func hmacAlgorithm(for rule: Int) -> (CCHmacAlgorithm, Int)? {
        switch rule {
        case 0: (CCHmacAlgorithm(kCCHmacAlgMD5), Int(CC_MD5_DIGEST_LENGTH))
        case 1: (CCHmacAlgorithm(kCCHmacAlgSHA1), Int(CC_SHA1_DIGEST_LENGTH))
        case 2: (CCHmacAlgorithm(kCCHmacAlgSHA256), Int(CC_SHA256_DIGEST_LENGTH))
        case 3: (CCHmacAlgorithm(kCCHmacAlgSHA224), Int(CC_SHA224_DIGEST_LENGTH))
        case 4: (CCHmacAlgorithm(kCCHmacAlgSHA512), Int(CC_SHA512_DIGEST_LENGTH))
        case 5: (CCHmacAlgorithm(kCCHmacAlgSHA384), Int(CC_SHA384_DIGEST_LENGTH))
        default: nil
        }
    }

    private static func hmacHex(algorithm: (CCHmacAlgorithm, Int), key: Data, message: Data) -> String {
        var mac = [UInt8](repeating: 0, count: algorithm.1)
        key.withUnsafeBytes { keyPtr in
            message.withUnsafeBytes { msgPtr in
                CCHmac(
                    algorithm.0,
                    keyPtr.baseAddress,
                    key.count,
                    msgPtr.baseAddress,
                    message.count,
                    &mac
                )
            }
        }
        return mac.map { String(format: "%02x", $0) }.joined()
    }

    private static func sha256Hex(_ text: String) -> String {
        let digest = SHA256.hash(data: Data(text.utf8))
        return digest.map { String(format: "%02x", $0) }.joined()
    }
}
