import Foundation

/// Removes login keys, codes and passwords from anything written to disk.
public enum Clean {
    static let secretName = try! NSRegularExpression(pattern: "(?i)(token|secret|passw|pwd|code|otp|auth|session|sig(nature)?$|credential|jwt|api_?key|^key$|access_?key)")
    static let secretValues: [NSRegularExpression] = [
        try! NSRegularExpression(pattern: "eyJ[A-Za-z0-9_-]{8,}(\\.[A-Za-z0-9_-]+){0,2}"),
        try! NSRegularExpression(pattern: "(?i)bearer\\s+[A-Za-z0-9._~+/=-]+"),
        try! NSRegularExpression(pattern: "(?i)(?<=(token|secret|password|passwd|api_key|apikey|authorization)[\"']?\\s{0,2}[=:]\\s{0,2}[\"']?)[^\\s\"'&,;\\[]+"),
        try! NSRegularExpression(pattern: "\\b(pk|sk|tk)\\.[A-Za-z0-9._-]{16,}"),
        try! NSRegularExpression(pattern: "\\b(?=[A-Za-z0-9_]*[0-9])(?=[A-Za-z0-9_]*[A-Za-z])[A-Za-z0-9_]{40,}\\b"),
    ]
    static let urlInText = try! NSRegularExpression(pattern: "https?://[^\\s\"'<>)]+")

    static func has(_ r: NSRegularExpression, _ s: String) -> Bool { r.firstMatch(in: s, range: NSRange(s.startIndex..., in: s)) != nil }
    static func hide(_ r: NSRegularExpression, _ s: String) -> String {
        r.stringByReplacingMatches(in: s, range: NSRange(s.startIndex..., in: s), withTemplate: "[removed]")
    }
    static func values(_ s: String) -> String { secretValues.reduce(s) { hide($1, $0) } }

    public static func address(_ s: String) -> String {
        guard var c = URLComponents(string: s) else { return values(s.components(separatedBy: CharacterSet(charactersIn: "?#"))[0]) }
        c.user = nil; c.password = nil
        func pairs(_ q: String) -> String {
            q.split(separator: "&", omittingEmptySubsequences: false).map { pair -> String in
                let kv = pair.split(separator: "=", maxSplits: 1)
                guard kv.count == 2 else { return String(pair) }
                return has(secretName, String(kv[0])) ? "\(kv[0])=[removed]" : "\(kv[0])=\(kv[1])"
            }.joined(separator: "&")
        }
        let query = c.query, fragment = c.fragment
        c.query = nil; c.fragment = nil
        var out = c.string ?? ""
        if let query { out += "?" + pairs(query) }
        if let fragment { out += "#" + pairs(fragment) }
        return values(out)
    }

    /// Free text (error messages, labels): cleans every address inside it, then bare secrets.
    public static func text(_ s: String, limit: Int = 2000) -> String {
        var out = String(s.prefix(limit))
        for m in urlInText.matches(in: out, range: NSRange(out.startIndex..., in: out)).reversed() {
            guard let r = Range(m.range, in: out) else { continue }
            out.replaceSubrange(r, with: address(String(out[r])))
        }
        return values(out)
    }

    public static func isAllowed(_ address: String, _ allowed: [String]) -> Bool {
        guard let a = URLComponents(string: address) else { return false }
        return allowed.contains { URLComponents(string: $0).map { $0.scheme == a.scheme && $0.host == a.host && $0.port == a.port } ?? false }
    }
}
