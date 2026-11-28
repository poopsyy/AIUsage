import Foundation

/// Claude Code's saved login. The token stays in this process: it is never logged, stored,
/// printed or passed as a process argument.
struct ClaudeLogin: Sendable, CustomStringConvertible, CustomDebugStringConvertible {
    let accessToken: String
    let expiresAt: Date?
    let plan: String?
    var description: String { "ClaudeLogin(redacted)" }
    var debugDescription: String { description }
    /// A token that runs out within a minute is treated as already expired.
    func isUsable(at now: Date) -> Bool { expiresAt.map { $0 > now.addingTimeInterval(60) } ?? true }
    /// Reads the JSON that `security find-generic-password -w` prints for "Claude Code-credentials".
    static func parse(_ data: Data) -> ClaudeLogin? {
        guard let root = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let oauth = root["claudeAiOauth"] as? [String: Any],
              let token = (oauth["accessToken"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines), !token.isEmpty,
              token.unicodeScalars.allSatisfy({ $0.isASCII && $0.value > 32 && $0.value < 127 }) else { return nil }
        // Claude Code writes milliseconds; accept seconds too.
        let expiry = UsageParser.number(oauth["expiresAt"]).flatMap { $0 > 0 ? Date(timeIntervalSince1970: $0 > 1e11 ? $0 / 1000 : $0) : nil }
        return ClaudeLogin(accessToken: token, expiresAt: expiry, plan: oauth["subscriptionType"] as? String)
    }
}

public typealias ClaudeUsageTransport = @Sendable (URLRequest) async throws -> (Data, HTTPURLResponse)

/// Anthropic's usage endpoint, called the way Claude Code and t3code call it. It is not documented and can change.
public enum ClaudeUsageAPI {
    public static let url = URL(string: "https://api.anthropic.com/api/oauth/usage?cedar_ember=1")!
    static func request(token: String, version: String) -> URLRequest {
        var request = URLRequest(url: url, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 15)
        request.httpShouldHandleCookies = false
        request.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
        request.setValue("oauth-2025-04-20", forHTTPHeaderField: "anthropic-beta")
        request.setValue("claude-cli/\(version) (external, cli)", forHTTPHeaderField: "User-Agent")
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        return request
    }
    public static let liveTransport: ClaudeUsageTransport = { request in
        let (data, response) = try await session.data(for: request)
        guard let http = response as? HTTPURLResponse else { throw URLError(.badServerResponse) }
        return (data, http)
    }
    /// No cache, no cookies, and no redirects, so the login is only ever sent to `url`.
    private static let session: URLSession = {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.urlCache = nil
        configuration.httpCookieStorage = nil
        configuration.timeoutIntervalForRequest = 15
        configuration.timeoutIntervalForResource = 20
        return URLSession(configuration: configuration, delegate: RefuseRedirects(), delegateQueue: nil)
    }()
}

private final class RefuseRedirects: NSObject, URLSessionTaskDelegate, @unchecked Sendable {
    func urlSession(_ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse, newRequest request: URLRequest) async -> URLRequest? { nil }
}

/// Reads the usage body that both the HTTP endpoint and Claude Code's `get_usage` return.
/// The two differ: only the endpoint carries free resets (`cedar_ember`), and `get_usage` lists
/// per-model limits in `model_scoped` as well. Both carry `extra_usage`.
public enum ClaudeUsageParser {
    public static func snapshot(data: Data, plan: String? = nil, at now: Date = Date()) throws -> UsageSnapshot {
        guard let body = try JSONSerialization.jsonObject(with: data) as? [String: Any] else { throw UsageError.invalidData }
        return try snapshot(body, plan: plan, at: now)
    }
    public static func snapshot(_ body: [String: Any], plan: String? = nil, at now: Date = Date()) throws -> UsageSnapshot {
        var windows: [UsageWindow] = []
        func add(_ id: String, _ title: String, _ percent: Any?, _ reset: Any?) {
            guard let used = UsageParser.number(percent), !windows.contains(where: { $0.id == id }) else { return }
            windows.append(UsageWindow(id: id, title: title, usedPercent: min(100, max(0, used)), resetsAt: date(reset)))
        }
        let limits = (body["limits"] as? [Any] ?? []).compactMap { $0 as? [String: Any] }
        // The same ids as the status line, so its readings and alert history line up.
        for (id, title, kind) in [("five_hour", "Session", "session"), ("seven_day", "Weekly", "weekly_all")] {
            if let raw = body[id] as? [String: Any], UsageParser.number(raw["utilization"]) != nil {
                add(id, title, raw["utilization"], raw["resets_at"])
            } else if let entry = limits.first(where: { $0["kind"] as? String == kind }) {
                add(id, title, entry["percent"], entry["resets_at"])
            }
        }
        // Per-model weekly limits keep the name the server sends, whatever it is.
        var scoped: [(name: String, percent: Any?, reset: Any?)] = limits.compactMap { entry in
            guard entry["kind"] as? String == "weekly_scoped", let scope = entry["scope"] as? [String: Any],
                  let model = scope["model"] as? [String: Any], let name = model["display_name"] as? String else { return nil }
            return (name, entry["percent"], entry["resets_at"])
        }
        if scoped.isEmpty {
            scoped = (body["model_scoped"] as? [Any] ?? []).compactMap { $0 as? [String: Any] }.compactMap { entry in
                (entry["display_name"] as? String).map { ($0, entry["utilization"], entry["resets_at"]) }
            }
        }
        for entry in scoped {
            let name = entry.name.trimmingCharacters(in: .whitespacesAndNewlines)
            let token = name.lowercased().map { $0.isASCII && ($0.isLetter || $0.isNumber) ? String($0) : "_" }.joined()
            guard !name.isEmpty, name.count <= 60, token.contains(where: { $0 != "_" }) else { continue }
            add("seven_day_\(token)", "Weekly · \(name)", entry.percent, entry.reset)
        }
        guard !windows.isEmpty else { throw UsageError.invalidData }
        return UsageSnapshot(provider: .claude, observedAt: now, windows: windows, plan: plan,
                             extraUsage: extraUsage(body["extra_usage"]), freeResets: freeResets(body["cedar_ember"], at: now))
    }

    /// Amounts arrive in minor units (cents for USD); `decimal_places` is the exponent. Claude Code's own
    /// schema documents cents and has no `decimal_places`, so a missing exponent means 2.
    static func extraUsage(_ value: Any?) -> ExtraUsage? {
        guard let raw = value as? [String: Any], let enabled = raw["is_enabled"] as? Bool else { return nil }
        let places = UsageParser.number(raw["decimal_places"]).flatMap { (0...6).contains($0) && $0 == $0.rounded() ? Int($0) : nil } ?? 2
        let scale = pow(10, Double(places))
        func amount(_ key: String) -> Double? { UsageParser.number(raw[key]).flatMap { $0 >= 0 ? $0 / scale : nil } }
        return ExtraUsage(isEnabled: enabled, used: amount("used_credits"), monthlyLimit: amount("monthly_limit"), currency: raw["currency"] as? String)
    }

    /// Free resets, counted the way t3code's `claudeResetCreditsToContract` does
    /// (apps/server/src/provider/claudeResetCredits.ts, MIT):
    /// a grant counts when it is not paused, usable now, and its end date is missing or in the future.
    /// The total counts only when the grant named by `next_grant_id` is one of those, and its end date is the deadline.
    static func freeResets(_ value: Any?, at now: Date) -> FreeResets? {
        guard let block = value as? [String: Any], block["eligible"] as? Bool == true else { return nil }
        let live = (block["grants"] as? [Any] ?? []).compactMap { $0 as? [String: Any] }.compactMap { grant -> FreeReset? in
            guard let id = grant["id"] as? String, id.range(of: #"^[a-z0-9_-]{1,40}$"#, options: .regularExpression) != nil,
                  let left = UsageParser.number(grant["resets_left"]), left >= 0, left == left.rounded(), left < 1_000 else { return nil }
            guard grant["paused"] as? Bool != true, grant["usable_now"] as? Bool == true else { return nil }
            let ends = grant["ends_at"]
            let expiry = date(ends)
            if !(ends == nil || ends is NSNull), (expiry ?? now) <= now { return nil }
            return FreeReset(id: id, label: grant["label"] as? String, count: Int(left), expiresAt: expiry, kind: kind(grant))
        }
        guard let next = live.first(where: { $0.id == block["next_grant_id"] as? String }) else {
            return FreeResets(availableCount: 0, nextExpiresAt: nil)
        }
        return FreeResets(availableCount: live.reduce(0) { $0 + $1.count }, nextExpiresAt: next.expiresAt, resets: live.filter { $0.count > 0 })
    }
    /// Claude Code's grouping, as t3code reads it: a grant that gives back weekly usage refills one model's
    /// allowance; otherwise its declared type; otherwise what it clears.
    private static func kind(_ grant: [String: Any]) -> String {
        if grant["gives_back_weekly"] as? Bool == true { return "model" }
        if let type = grant["type"] as? String, ["session", "weekly", "full"].contains(type) { return type }
        let clears = (grant["clears"] as? [Any] ?? []).compactMap { $0 as? String }
        let session = clears.contains("five_hour"), other = clears.contains { $0 != "five_hour" }
        return session && !other ? "session" : other && !session ? "weekly" : "full"
    }

    private static let plainISO = ISO8601DateFormatter()
    /// Accepts complete timestamps only, such as `2026-12-16T04:59:00Z` or `2026-12-16T04:59:00.123456+00:00`.
    /// The fraction is cut before parsing because ISO8601DateFormatter rejects six digits.
    static func date(_ value: Any?) -> Date? {
        guard let text = value as? String,
              let match = text.range(of: #"^(\d{4}-\d{2}-\d{2}T\d{2}:\d{2}:\d{2})(\.\d+)?(Z|[+-]\d{2}:\d{2})$"#, options: .regularExpression),
              match == text.startIndex..<text.endIndex else { return nil }
        let base = String(text.prefix(19)), zone = text.hasSuffix("Z") ? "Z" : String(text.suffix(6))
        guard let whole = plainISO.date(from: base + zone) else { return nil }
        let fraction = text.dropFirst(19).dropLast(zone.count)
        return whole.addingTimeInterval(fraction.isEmpty ? 0 : Double("0" + fraction) ?? 0)
    }
}
