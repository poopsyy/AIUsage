import Foundation

/// Reads Claude limits in this order:
/// 1. Anthropic's usage endpoint with Claude Code's saved login (one HTTP request, no Claude process).
/// 2. Claude Code's own `get_usage` control request, when the login is missing, expired or refused.
///    Running Claude Code also renews its login.
/// 3. The latest status-line reading, when the opt-in status line is installed.
public struct ClaudeCLIProvider: AgentClient {
    public let provider: ProviderID = .claude
    public var executableOverride: String
    public var directory: URL
    public var environment: [String: String]
    public var probeTimeout: TimeInterval
    /// Use readings captured by the opt-in Claude Code status line when the other sources fail.
    public var useStatusLine: Bool
    /// Claude Code's Keychain item already trusts Apple's `security` tool, so reading through it shows no
    /// dialog, whatever this app's own signature is.
    public var securityPath: String
    public var transport: ClaudeUsageTransport
    public init(executableOverride: String = "", directory: URL = UsageFiles.directory, environment: [String: String] = ProcessInfo.processInfo.environment,
                probeTimeout: TimeInterval = 30, useStatusLine: Bool = false, securityPath: String = "/usr/bin/security",
                transport: @escaping ClaudeUsageTransport = ClaudeUsageAPI.liveTransport) {
        self.executableOverride = executableOverride; self.directory = directory; self.environment = environment; self.probeTimeout = probeTimeout
        self.useStatusLine = useStatusLine; self.securityPath = securityPath; self.transport = transport
    }
    public func checkAuthentication() async throws -> AccountIdentity? {
        try await agentOperation { cancellation in
            try self.auth(self.executable(), directory: self.prepareDirectory(), cancellation: cancellation, deadline: ProcessInfo.processInfo.systemUptime + 20)
        }
    }
    public func fetchAccount() async throws -> AccountUsage {
        let setup = try await agentOperation { cancellation in try self.prepare(cancellation) }
        var refused = false, failure: AgentError?
        if let login = setup.login, login.isUsable(at: Date()), let version = setup.version {
            var reading: UsageSnapshot?
            do { reading = try await requestUsage(login, version: version) }
            catch let problem as AgentError {
                refused = problem == .signedOut(.claude)
                failure = problem
            }
            if let reading {
                // The Keychain login carries no account, so confirm Claude Code still names the same one.
                let after: AccountIdentity?
                do {
                    after = try await agentOperation { cancellation in
                        try self.auth(setup.executable, directory: setup.directory, cancellation: cancellation, deadline: ProcessInfo.processInfo.systemUptime + 20)
                    }
                } catch let problem as AgentError where [.timeout(.claude), .unavailable(.claude), .claudeProbeSetup(.commandFailed)].contains(problem) {
                    // A slow or crashed check says nothing about the account; keep the fresh reading under the
                    // account found just before the request. A different account or a sign-out still throws.
                    return try finish(setup.identity, reading)
                }
                guard after?.scope == setup.identity?.scope else { throw AgentError.identityChanged }
                return try finish(after, reading)
            }
        }
        // The fallback calls the same server, so a rate limit is not retried through it.
        if case .rateLimited? = failure {} else {
            do {
                try Task.checkCancellation()
                let (snapshot, after) = try await agentOperation { cancellation in
                    let snapshot = try self.controlUsage(setup, cancellation: cancellation)
                    // get_usage can renew the login, so confirm it is still the same account.
                    return (snapshot, try self.auth(setup.executable, directory: setup.directory, cancellation: cancellation, deadline: ProcessInfo.processInfo.systemUptime + 20))
                }
                guard after?.scope == setup.identity?.scope else { throw AgentError.identityChanged }
                return try finish(after, snapshot)
            } catch let problem as AgentError {
                if [.signedOut(.claude), .identityChanged, .unsupported(.claude)].contains(problem) { throw problem }
                if refused {
                    // Claude Code answered but could not use a login the server refused: it needs a new sign-in.
                    // A crash or timeout says nothing about the login, so it stays a temporary problem.
                    failure = [.timeout(.claude), .unavailable(.claude)].contains(problem) ? problem : .signedOut(.claude)
                } else if failure != .unavailable(.claude) || problem != .claudeProbeSetup(.commandFailed) {
                    // Offline or a server outage: keep "can't reach" rather than "update Claude Code".
                    failure = problem
                }
            }
        }
        try Task.checkCancellation()
        if useStatusLine, let reading = statusLineReading(for: setup.identity) { return AccountUsage(identity: setup.identity, snapshot: reading) }
        throw failure ?? AgentError.unavailable(.claude)
    }

    private struct Setup: Sendable {
        var executable: URL
        var directory: URL
        var identity: AccountIdentity?
        var version: String?
        var login: ClaudeLogin?
    }
    private func prepare(_ cancellation: AgentCancellation) throws -> Setup {
        let executable = try executable()
        let cwd = try prepareDirectory()
        let deadline = ProcessInfo.processInfo.systemUptime + 20
        let (identity, method) = try status(executable, directory: cwd, cancellation: cancellation, deadline: deadline)
        let version = try? self.version(executable, directory: cwd, cancellation: cancellation, deadline: deadline)
        // The Keychain item is the claude.ai login of the default config folder. A custom folder has its own
        // item, and a token from elsewhere ("oauth_token") is a different login, so those go to get_usage.
        let login = environment["CLAUDE_CONFIG_DIR"] == nil && method == "claude.ai" && identity != nil
            ? readLogin(directory: cwd, cancellation: cancellation) : nil
        return Setup(executable: executable, directory: cwd, identity: identity, version: version, login: login)
    }
    private func finish(_ identity: AccountIdentity?, _ fresh: UsageSnapshot) throws -> AccountUsage {
        var snapshot = fresh
        if let scope = identity?.scope {
            // get_usage never reports free resets, and may omit extra usage. Keep what the last full reading
            // of the same account said, for up to a day, instead of making those lines vanish.
            if snapshot.freeResets == nil || snapshot.extraUsage == nil,
               let saved = try? UsageFiles.read(ScopedReading.self, from: probeURL), saved.scope == scope,
               snapshot.observedAt.timeIntervalSince(saved.snapshot.observedAt) < 86_400 {
                snapshot.freeResets = snapshot.freeResets ?? saved.snapshot.freeResets
                snapshot.extraUsage = snapshot.extraUsage ?? saved.snapshot.extraUsage
            }
            try? UsageFiles.write(ScopedReading(scope: scope, snapshot: snapshot), to: probeURL)
            if useStatusLine { markScope(scope) }
        }
        return AccountUsage(identity: identity, snapshot: snapshot)
    }

    // MARK: Saved login and HTTP

    private func readLogin(directory: URL, cancellation: AgentCancellation) -> ClaudeLogin? {
        guard KeychainBackoff.shared.allowed(securityPath) else { return nil }
        do {
            let process = try AgentProcess(executable: URL(fileURLWithPath: securityPath), arguments: ["find-generic-password", "-a", NSUserName(), "-s", "Claude Code-credentials", "-w"],
                                           provider: .claude, directory: directory, environment: ["PATH": "/usr/bin:/bin"], timeout: 10, cancellation: cancellation)
            defer { process.stop() }
            let output = try process.collect()
            // 44: no saved login. Anything else (a denied or timed-out prompt) pauses Keychain reads for a while.
            if process.exitCode != 0 {
                if process.exitCode != 44, (try? cancellation.check()) != nil { KeychainBackoff.shared.pause(securityPath) }
                return nil
            }
            return ClaudeLogin.parse(output)
        } catch {
            if !(error is CancellationError) { KeychainBackoff.shared.pause(securityPath) }
            return nil
        }
    }
    private func requestUsage(_ login: ClaudeLogin, version: String) async throws -> UsageSnapshot {
        let data: Data, response: HTTPURLResponse
        do { (data, response) = try await transport(ClaudeUsageAPI.request(token: login.accessToken, version: version)) }
        catch {
            if Task.isCancelled { throw CancellationError() }
            throw AgentError.unavailable(.claude)
        }
        switch response.statusCode {
        case 200:
            guard data.count < 2_000_000, let snapshot = try? ClaudeUsageParser.snapshot(data: data, plan: login.plan) else { throw AgentError.invalidResponse(.claude) }
            return snapshot
        case 401, 403: throw AgentError.signedOut(.claude)
        case 429:
            let wait = (response.value(forHTTPHeaderField: "Retry-After")).flatMap(TimeInterval.init).map { min(3600, max(30, $0)) }
            throw AgentError.rateLimited(wait.map { Date().addingTimeInterval($0) })
        default: throw AgentError.unavailable(.claude)
        }
    }

    // MARK: Claude Code's get_usage

    /// Asks Claude Code for its limits through the SDK control protocol. No prompt is sent, so no model runs.
    private func controlUsage(_ setup: Setup, cancellation: AgentCancellation) throws -> UsageSnapshot {
        let arguments = ["-p", "--input-format", "stream-json", "--output-format", "stream-json", "--verbose", "--no-session-persistence",
                         "--strict-mcp-config", "--settings", #"{"disableAllHooks":true}"#]
        let process = try AgentProcess(executable: setup.executable, arguments: arguments, provider: .claude, directory: setup.directory,
                                       environment: probeEnvironment(setup.executable), timeout: min(60, max(0.1, probeTimeout)), cancellation: cancellation)
        defer { process.stop() }
        for (id, request) in [("r1", ["subtype": "initialize"] as [String: Any]), ("r2", ["subtype": "get_usage", "skip_behaviors": true])] {
            var line = try JSONSerialization.data(withJSONObject: ["type": "control_request", "request_id": id, "request": request])
            line.append(10)
            try process.send(line)
        }
        while true {
            let line = try process.readLine()
            guard let root = try? JSONSerialization.jsonObject(with: line) as? [String: Any],
                  root["type"] as? String == "control_response", let response = root["response"] as? [String: Any],
                  let id = response["request_id"] as? String, ["r1", "r2"].contains(id) else { continue }
            // Older Claude Code builds answer an unknown request with an error.
            if response["subtype"] as? String == "error" { throw AgentError.claudeProbeSetup(.commandFailed) }
            guard id == "r2" else { continue }
            let payload = response["response"] as? [String: Any] ?? [:]
            // False for API keys and cloud providers, which have no plan limits.
            guard payload["rate_limits_available"] as? Bool == true else { throw AgentError.unsupported(.claude) }
            guard let limits = payload["rate_limits"] as? [String: Any] else { throw AgentError.claudeProbeSetup(.commandFailed) }
            guard let snapshot = try? ClaudeUsageParser.snapshot(limits, plan: payload["subscription_type"] as? String ?? setup.login?.plan) else { throw AgentError.invalidResponse(.claude) }
            return snapshot
        }
    }

    // MARK: Status line

    private var probeURL: URL { directory.appendingPathComponent("claude-probe.json") }
    private var markerURL: URL { directory.appendingPathComponent("claude-scope.json") }
    private func markScope(_ scope: String) {
        if (try? UsageFiles.read(ScopeMarker.self, from: markerURL))?.scope != scope {
            try? UsageFiles.write(ScopeMarker(scope: scope, since: Date()), to: markerURL)
        }
    }
    /// Status-line captures carry no account, so one is trusted only when it was observed after this
    /// account was first seen, and only while a full reading from the same account is recent.
    private func statusLineReading(for identity: AccountIdentity?, at now: Date = Date()) -> UsageSnapshot? {
        guard let scope = identity?.scope else { return nil }
        guard let marker = try? UsageFiles.read(ScopeMarker.self, from: markerURL), marker.scope == scope else { markScope(scope); return nil }
        guard let full = try? UsageFiles.read(ScopedReading.self, from: probeURL), full.scope == scope,
              now.timeIntervalSince(full.snapshot.observedAt) < 1800,
              let capture = try? ClaudeCapture.read(directory: directory), capture.observedAt >= marker.since,
              now.timeIntervalSince(capture.observedAt) < 300, capture.observedAt.timeIntervalSince(now) < 60 else { return nil }
        // Keep what only a full reading has, such as per-model limits and free resets, until the next one.
        let captured = Set(capture.windows.map(\.id))
        let extra = full.snapshot.windows.filter { !captured.contains($0.id) && !$0.isExpired(at: now) }
        return UsageSnapshot(provider: .claude, observedAt: capture.observedAt, windows: capture.windows + extra, plan: full.snapshot.plan,
                             extraUsage: full.snapshot.extraUsage, freeResets: full.snapshot.freeResets)
    }

    // MARK: Claude Code commands

    public func signIn(openBrowser: @escaping AgentBrowserOpener) async throws {
        // The official CLI opens the default browser and owns its local callback and credentials.
        try await agentOperation { cancellation in
            let executable = try self.executable(), cwd = try self.prepareDirectory()
            let deadline = ProcessInfo.processInfo.systemUptime + 300
            _ = try self.command(executable, arguments: ["auth", "login"], directory: cwd, cancellation: cancellation, deadline: deadline)
            _ = try self.auth(executable, directory: cwd, cancellation: cancellation, deadline: deadline)
        }
    }
    private func executable() throws -> URL {
        guard let result = ExecutableLocator.find(.claude, override: executableOverride, environment: environment) else { throw AgentError.notInstalled(.claude) }
        return result
    }
    /// Read once per installed Claude Code build, for the user agent the endpoint expects.
    private func version(_ executable: URL, directory: URL, cancellation: AgentCancellation, deadline: TimeInterval) throws -> String? {
        let resolved = executable.resolvingSymlinksInPath()
        let attributes = try? FileManager.default.attributesOfItem(atPath: resolved.path)
        let modified = (attributes?[.modificationDate] as? Date)?.timeIntervalSince1970 ?? 0
        let key = "\(resolved.path)|\(modified)|\((attributes?[.size] as? NSNumber)?.intValue ?? -1)"
        if let known = VersionCache.shared.value(for: key) { return known }
        let output = String(decoding: try command(executable, arguments: ["--version"], directory: directory, cancellation: cancellation, deadline: deadline), as: UTF8.self)
        let version = output.split(whereSeparator: \.isWhitespace).map(String.init)
            .first { $0.range(of: #"^\d+(\.\d+){1,3}$"#, options: .regularExpression) != nil }
        VersionCache.shared.store(version, for: key)
        return version
    }
    private func prepareDirectory() throws -> URL {
        do {
            try UsageFiles.prepare(directory)
            let root = directory.resolvingSymlinksInPath()
            let cwd = root.appendingPathComponent("ClaudeProbe", isDirectory: true)
            try UsageFiles.prepare(cwd)
            guard cwd.resolvingSymlinksInPath().standardizedFileURL == cwd.standardizedFileURL else { throw AgentError.claudeProbeSetup(.workingDirectory) }
            return cwd
        } catch { throw AgentError.claudeProbeSetup(.workingDirectory) }
    }
    private func probeEnvironment(_ executable: URL, allowBrowser: Bool = false) -> [String: String] {
        var env = environment
        // Follow the native subscription profile, never inherited API/token overrides.
        for key in env.keys where key.hasPrefix("ANTHROPIC_") || key.hasPrefix("CLAUDE_CODE_OAUTH") { env.removeValue(forKey: key) }
        for key in ["BROWSER", "CLAUDE_CODE_USE_BEDROCK", "CLAUDE_CODE_USE_VERTEX", "CLAUDE_CODE_USE_FOUNDRY"] { env.removeValue(forKey: key) }
        env["PATH"] = "\(executable.deletingLastPathComponent().path):/opt/homebrew/bin:/usr/local/bin:" + (env["PATH"] ?? "/usr/bin:/bin")
        env["DISABLE_AUTOUPDATER"] = "1"
        env["CLAUDE_CODE_ENABLE_PROMPT_SUGGESTION"] = "false"
        env["CLAUDE_CODE_SKIP_PROMPT_HISTORY"] = "1"
        if !allowBrowser { env["BROWSER"] = "/usr/bin/false" }
        env["LANG"] = "en_US.UTF-8"; env["LC_ALL"] = "en_US.UTF-8"
        return env
    }
    private func command(_ executable: URL, arguments: [String], directory: URL, cancellation: AgentCancellation, deadline: TimeInterval) throws -> Data {
        let process = try AgentProcess(executable: executable, arguments: arguments, provider: .claude, directory: directory, environment: probeEnvironment(executable, allowBrowser: arguments == ["auth", "login"]), timeout: max(0, deadline - ProcessInfo.processInfo.systemUptime), cancellation: cancellation)
        defer { process.stop() }
        let data = try process.collect()
        guard process.exitCode == 0 else {
            if arguments == ["auth", "status"],
               let root = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
               root["loggedIn"] as? Bool == false { throw AgentError.signedOut(.claude) }
            throw AgentError.claudeProbeSetup(.commandFailed)
        }
        return data
    }
    private func auth(_ executable: URL, directory: URL, cancellation: AgentCancellation, deadline: TimeInterval) throws -> AccountIdentity? {
        try status(executable, directory: directory, cancellation: cancellation, deadline: deadline).identity
    }
    private func status(_ executable: URL, directory: URL, cancellation: AgentCancellation, deadline: TimeInterval) throws -> (identity: AccountIdentity?, method: String) {
        let data = try command(executable, arguments: ["auth", "status"], directory: directory, cancellation: cancellation, deadline: deadline)
        guard let root = try? JSONSerialization.jsonObject(with: data) as? [String: Any], let loggedIn = root["loggedIn"] as? Bool else { throw AgentError.claudeProbeSetup(.authenticationFormat) }
        guard loggedIn else { throw AgentError.signedOut(.claude) }
        guard let method = root["authMethod"] as? String, ["claude.ai", "oauth_token"].contains(method) else { throw AgentError.unsupported(.claude) }
        let account = (root["accountUuid"] as? String) ?? (root["email"] as? String)
        guard let account, !account.isEmpty else { return (nil, method) }
        return (AccountIdentity(provider: .claude, accountID: account, workspaceID: root["orgId"] as? String,
                                displayName: "Claude account", profile: (root["configDirectory"] as? String) ?? environment["CLAUDE_CONFIG_DIR"] ?? "default"), method)
    }
}

private final class VersionCache: @unchecked Sendable {
    static let shared = VersionCache()
    private let lock = NSLock()
    private var values: [String: String?] = [:]
    func value(for key: String) -> String?? { lock.lock(); defer { lock.unlock() }; return values[key] }
    func store(_ value: String?, for key: String) { lock.lock(); defer { lock.unlock() }; values[key] = value }
}

/// After a Keychain read fails for a reason other than "no saved login", wait an hour before trying
/// again, so a denied permission prompt is not shown on every refresh.
private final class KeychainBackoff: @unchecked Sendable {
    static let shared = KeychainBackoff()
    private let lock = NSLock()
    private var until: [String: Date] = [:]
    func allowed(_ tool: String) -> Bool { lock.lock(); defer { lock.unlock() }; return Date() >= until[tool, default: .distantPast] }
    func pause(_ tool: String) { lock.lock(); defer { lock.unlock() }; until[tool] = Date().addingTimeInterval(3600) }
}

private struct ScopeMarker: Codable {
    var scope: String
    var since: Date
}

private struct ScopedReading: Codable {
    var scope: String
    var snapshot: UsageSnapshot
}
