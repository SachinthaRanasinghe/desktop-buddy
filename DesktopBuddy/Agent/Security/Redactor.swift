import Foundation

/// Removes things that look like secrets before text goes into logs, task history or reports.
enum Redactor {
    private static let patterns: [(NSRegularExpression, String)] = {
        let raw: [(String, String)] = [
            // API keys and tokens with well-known prefixes.
            (#"\b(sk|pk|rk)[-_][A-Za-z0-9_\-]{16,}"#, "[redacted key]"),
            (#"\bsk-ant-[A-Za-z0-9_\-]{10,}"#, "[redacted key]"),
            (#"\bsk-or-[A-Za-z0-9_\-]{10,}"#, "[redacted key]"),
            (#"\bgh[pousr]_[A-Za-z0-9]{20,}"#, "[redacted token]"),
            (#"\bgithub_pat_[A-Za-z0-9_]{20,}"#, "[redacted token]"),
            (#"\beyJ[A-Za-z0-9_\-]{8,}\.[A-Za-z0-9_\-]{8,}\.[A-Za-z0-9_\-]*"#, "[redacted token]"),
            // Sign-in details inside an address: https://name:password@site
            (#"(?i)\b([a-z][a-z0-9+.\-]*://)[^\s/:@]+:[^\s/@]+@"#, "$1[redacted]@"),
            (#"\bxox[abpr]-[A-Za-z0-9\-]{10,}"#, "[redacted token]"),
            (#"\bAKIA[0-9A-Z]{16}\b"#, "[redacted key]"),
            (#"\bAIza[0-9A-Za-z_\-]{30,}"#, "[redacted key]"),
            (#"(?i)\bbearer\s+[A-Za-z0-9._\-]{16,}"#, "Bearer [redacted]"),
            // password: value / password=value
            (#"(?i)\b(password|passwd|pwd|secret|api[_-]?key|token)["']?\s*[:=]\s*\S+"#, "$1: [redacted]"),
            // Private key blocks.
            (#"-----BEGIN [A-Z ]*PRIVATE KEY-----[\s\S]*?-----END [A-Z ]*PRIVATE KEY-----"#, "[redacted private key]"),
            // Card-like numbers written in groups of four (plain digit runs such as dates in
            // file names are left alone).
            (#"\b\d{4}[ \-]\d{4}[ \-]\d{4}[ \-]\d{1,7}\b"#, "[redacted number]"),
        ]
        return raw.compactMap { pattern, template in
            (try? NSRegularExpression(pattern: pattern)).map { ($0, template) }
        }
    }()

    static func redact(_ text: String) -> String {
        var result = text
        for (regex, template) in patterns {
            let range = NSRange(result.startIndex..., in: result)
            result = regex.stringByReplacingMatches(in: result, range: range, withTemplate: template)
        }
        return result
    }
}
