import Foundation

public enum ErrorSanitizer {
    private static let fallback = "上游服务未提供可显示的错误摘要"
    private static let embeddedURL = try? NSRegularExpression(pattern: #"(?i)(?:https?|wss?)://[^\s<>"]+"#)
    private static let credentialPath =
        #"(?i)sk-|lky_[A-Za-z0-9_-]{8,}|AIza[A-Za-z0-9_-]{16,}|AQ\.[A-Za-z0-9_-]{16,}"#
        + #"|/(?:bearer|(?:api[ _-]?)?key|(?:access[ _-]?)?token|authorization|password)[/\s:=_-]"#
    private static let contextFence =
        #"(?i)<\s*/?\s*(?:recent_history|context|transcript|vocabulary|corrections)"#

    public static func endpointSummary(_ rawURL: String, apiKey: String = "") -> String {
        compact(redactSecrets(sanitizedEndpoint(rawURL, apiKey: apiKey), apiKey: apiKey))
    }

    public static func httpSummary(
        _ body: String,
        apiKey: String = "",
        transcript: String = "",
        hasPrivateContext: Bool = false
    ) -> String {
        let text = body.trimmingCharacters(in: .whitespacesAndNewlines)
        let summary: String
        if let json = try? JSONSerialization.jsonObject(with: Data(text.utf8)) as? [String: Any] {
            let fields = json["error"] as? [String: Any] ?? json
            if hasPrivateContext {
                return llmErrorSummary(fields)
            }
            summary = ["type", "code", "message"].compactMap { key -> String? in
                if let value = fields[key] as? String { return value }
                return (fields[key] as? NSNumber)?.stringValue
            }.joined(separator: " · ")
        } else {
            guard !hasPrivateContext, text.count <= 120,
                  !text.hasPrefix("{"), !text.hasPrefix("["), !text.hasPrefix("<") else {
                return fallback
            }
            summary = text
        }
        let fence = summary.range(of: contextFence, options: .regularExpression)
        let prefix = String(summary[..<(fence?.lowerBound ?? summary.endIndex)])
        var safe = redactedContent(prefix, apiKey: apiKey)
        if !transcript.isEmpty {
            let needle = redactedContent(transcript, apiKey: apiKey)
            if !needle.isEmpty {
                safe = safe.replacingOccurrences(of: needle, with: "***")
            }
        }
        return compact(safe)
    }

    public static func redact(_ message: String, apiKey: String = "") -> String {
        compact(redactedContent(message, apiKey: apiKey))
    }

    static func llmErrorSummary(_ error: [String: Any]) -> String {
        for key in ["code", "type"] {
            switch error[key] as? String {
            case "rate_limit_exceeded": return "请求频率超限"
            case "insufficient_quota": return "服务额度不足"
            case "invalid_request_error": return "请求无效"
            default: continue
            }
        }
        return fallback
    }

    private static func sanitizedEndpoint(_ rawURL: String, apiKey: String) -> String {
        guard var parts = URLComponents(string: rawURL, encodingInvalidCharacters: false),
              parts.scheme != nil, let host = parts.host, !host.isEmpty, parts.url != nil else {
            return "无效地址"
        }
        parts.user = nil
        parts.password = nil
        parts.query = nil
        parts.fragment = nil
        guard let path = parts.percentEncodedPath.removingPercentEncoding else { return "无效地址" }
        if path.contains("://")
            || (!apiKey.isEmpty && path.contains(apiKey))
            || path.range(of: credentialPath, options: .regularExpression) != nil {
            parts.path = "/***"
        }
        return parts.string ?? "无效地址"
    }

    private static func redactedContent(_ message: String, apiKey: String) -> String {
        guard let embeddedURL else { return fallback }
        let mutable = NSMutableString(string: message)
        let range = NSRange(location: 0, length: mutable.length)
        for match in embeddedURL.matches(in: message, range: range).reversed() {
            let summary = sanitizedEndpoint(mutable.substring(with: match.range), apiKey: apiKey)
            mutable.replaceCharacters(in: match.range, with: summary)
        }
        return redactSecrets(mutable as String, apiKey: apiKey)
    }

    private static func redactSecrets(_ message: String, apiKey: String) -> String {
        var text = message
        let patterns = [
            #"(?i)bearer\s+["']?[^\s,;"']+"#,
            #"(?i)sk-[a-z0-9_./+=-]+"#,
            #"lky_[A-Za-z0-9_-]{8,}"#,
            #"AIza[A-Za-z0-9_-]{16,}"#,
            #"AQ\.[A-Za-z0-9_-]{16,}"#,
            #"(?i)(api[ _-]?key|(?:access[_-]?)?token|authorization|password)\b["']?\s*[:=]\s*["']?[^\s,;"']+"#
        ]
        for pattern in patterns {
            text = text.replacingOccurrences(of: pattern, with: "***", options: .regularExpression)
        }
        if !apiKey.isEmpty {
            text = text.replacingOccurrences(of: apiKey, with: "***")
        }
        if let fence = text.range(of: contextFence, options: .regularExpression) {
            text.removeSubrange(fence.lowerBound...)
        }
        return text
    }

    private static func compact(_ text: String) -> String {
        let clean = text.split(whereSeparator: \.isWhitespace).joined(separator: " ")
        guard !clean.isEmpty else { return fallback }
        return clean.count > 120 ? String(clean.prefix(119)) + "…" : clean
    }
}
