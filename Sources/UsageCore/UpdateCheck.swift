import Foundation

/// A version such as `0.3.1`. A leading `v` is accepted. Anything else, including pre-release tags, is not a version.
public struct AppVersion: Comparable, Equatable, Sendable, CustomStringConvertible {
    let parts: [Int]

    public init?(_ text: String) {
        var body = text.trimmingCharacters(in: .whitespacesAndNewlines)
        if body.hasPrefix("v") { body.removeFirst() }
        guard body.range(of: #"^\d{1,4}(\.\d{1,4}){1,3}$"#, options: .regularExpression) != nil else { return nil }
        parts = body.split(separator: ".").compactMap { Int($0) }
    }

    public var description: String { parts.map(String.init).joined(separator: ".") }

    /// Missing parts count as zero, so 1.2 equals 1.2.0.
    public static func < (a: AppVersion, b: AppVersion) -> Bool {
        for index in 0..<max(a.parts.count, b.parts.count) {
            let left = index < a.parts.count ? a.parts[index] : 0
            let right = index < b.parts.count ? b.parts[index] : 0
            if left != right { return left < right }
        }
        return false
    }
    public static func == (a: AppVersion, b: AppVersion) -> Bool { !(a < b) && !(b < a) }
}

/// A release newer than the running app.
public struct AvailableUpdate: Equatable, Sendable {
    public let version: String
    public let url: URL
    public init(version: String, url: URL) { self.version = version; self.url = url }
}

public typealias UpdateTransport = @Sendable (URLRequest) async throws -> (Data, HTTPURLResponse)

/// Asks GitHub for the latest release, at most once a day. Every failure returns nil, with no message:
/// while the repository is private GitHub answers 404, and offline is not worth a warning.
public enum UpdateCheck {
    public static let latestReleaseURL = URL(string: "https://api.github.com/repos/poopsyy/ouralabs-AIUsage/releases/latest")!
    public static let interval: TimeInterval = 86_400

    static func request() -> URLRequest {
        var request = URLRequest(url: latestReleaseURL, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 15)
        request.httpShouldHandleCookies = false
        request.setValue("application/vnd.github+json", forHTTPHeaderField: "Accept")
        request.setValue("AIUsage", forHTTPHeaderField: "User-Agent")
        return request
    }

    public static let liveTransport: UpdateTransport = { request in
        let (data, response) = try await session.data(for: request)
        guard let http = response as? HTTPURLResponse else { throw URLError(.badServerResponse) }
        return (data, http)
    }
    /// No cache, no cookies and no stored login.
    private static let session: URLSession = {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.urlCache = nil
        configuration.httpCookieStorage = nil
        configuration.timeoutIntervalForRequest = 15
        configuration.timeoutIntervalForResource = 20
        return URLSession(configuration: configuration)
    }()

    /// Whether a day has passed since the last attempt. A failed attempt counts, so a 404 is not retried every 30 seconds.
    public static func isDue(lastChecked: Date?, now: Date) -> Bool {
        guard let lastChecked else { return true }
        let elapsed = now.timeIntervalSince(lastChecked)
        return elapsed >= interval || elapsed < 0
    }

    /// The release in `data` when its tag is newer than `current`. The page link is built from the tag,
    /// not taken from the reply.
    public static func newerRelease(in data: Data, than current: String) -> AvailableUpdate? {
        guard let installed = AppVersion(current),
              let body = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any],
              body["draft"] as? Bool != true, body["prerelease"] as? Bool != true,
              let tag = body["tag_name"] as? String, let latest = AppVersion(tag), latest > installed,
              let url = URL(string: "https://github.com/poopsyy/ouralabs-AIUsage/releases/tag/v\(latest)") else { return nil }
        return AvailableUpdate(version: latest.description, url: url)
    }

    public static func check(current: String, transport: UpdateTransport = liveTransport) async -> AvailableUpdate? {
        guard let (data, response) = try? await transport(request()), response.statusCode == 200, data.count < 1_000_000 else { return nil }
        return newerRelease(in: data, than: current)
    }
}
