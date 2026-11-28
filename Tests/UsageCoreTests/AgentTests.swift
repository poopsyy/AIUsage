import Darwin
import Foundation
import UsageCore

final class AgentTests {
    func testScopesAndLoginURLs() {
        let first = AccountIdentity(provider: .claude, accountID: "a", workspaceID: "one", displayName: "Sample", profile: "one")
        var other = first; other.profile = "two"; expectFalse(first.scope == other.scope)
        other = first; other.accountID = "b"; expectFalse(first.scope == other.scope)
        other = first; other.workspaceID = "two"; expectFalse(first.scope == other.scope)
        other = first; other.displayName = "Renamed"; expectEqual(first.scope, other.scope)
        expectEqual(first.scope.count, 64)
        expectTrue(CodexProvider.allowsAuthorizationURL(URL(string: "https://auth.openai.com/authorize?synthetic=1")!))
        for value in ["http://auth.openai.com/", "https://auth.openai.com.example.test/", "https://user@auth.openai.com/", "https://auth.openai.com:8443/", "file:///tmp/signin"] {
            expectFalse(CodexProvider.allowsAuthorizationURL(URL(string: value)!))
        }
    }
    func testDiscovery() throws {
        let fixture = try AgentFixture()
        let executable = try fixture.executable("codex", script: "#!/bin/sh\nexit 0\n")
        expectEqual(ExecutableLocator.find(.codex, environment: ["PATH": fixture.root.path], home: fixture.root)?.path, executable.path)
        expectNil(ExecutableLocator.find(.codex, override: fixture.root.appendingPathComponent("missing").path, environment: [:], home: fixture.root))
        expectNil(ExecutableLocator.find(.codex, override: fixture.root.path, environment: [:], home: fixture.root))
    }
    func testClaudeReadsEndpointFirst() async throws {
        let fixture = try AgentFixture(), stub = HTTPStub()
        let provider = try fixture.claude(stub: stub)
        let result = try await provider.fetchAccount()
        expectEqual(result.snapshot.windows.map(\.id), ["five_hour", "seven_day", "seven_day_zephyr"])
        expectEqual(result.snapshot.freeResets, try ClaudeUsageParser.snapshot(data: AgentFixture.endpoint).freeResets)
        expectTrue((result.snapshot.freeResets?.availableCount ?? 0) > 0)
        expectEqual(result.snapshot.plan, "max")
        expectEqual(result.snapshot.extraUsage?.used, 25.5) // From the main path, not only the fallback.
        expectTrue(result.identity != nil)
        let request = try require(stub.last)
        expectEqual(request.url?.absoluteString, "https://api.anthropic.com/api/oauth/usage?cedar_ember=1")
        expectEqual(request.httpMethod ?? "GET", "GET")
        expectEqual(request.value(forHTTPHeaderField: "Authorization"), "Bearer synthetic-token-123")
        expectEqual(request.value(forHTTPHeaderField: "anthropic-beta"), "oauth-2025-04-20")
        expectEqual(request.value(forHTTPHeaderField: "User-Agent"), "claude-cli/9.9.9 (external, cli)")
        expectFalse(fixture.text("calls").contains("get_usage"))
        expectEqual(fixture.text("security-args"), "find-generic-password -a \(NSUserName()) -s Claude Code-credentials -w\n")
        // The HTTP path checks the account before and after: two sign-in checks per refresh.
        expectEqual(fixture.text("argv").components(separatedBy: "\n").filter { $0 == "auth status" }.count, 2)
        // A second poll works and reads the version only once per Claude Code build.
        _ = try await provider.fetchAccount()
        expectEqual(fixture.text("argv").components(separatedBy: "\n").filter { $0 == "--version" }.count, 1)
        // The token is never a process argument, and nothing the app saves contains it.
        expectFalse(fixture.text("argv").contains("synthetic-token"))
        for name in try FileManager.default.contentsOfDirectory(atPath: provider.directory.path) {
            let saved = (try? String(contentsOf: provider.directory.appendingPathComponent(name), encoding: .utf8)) ?? ""
            expectFalse(saved.contains("synthetic-token")); expectFalse(saved.contains("synthetic-refresh"))
        }
    }
    func testClaudeKeepsFreeResetsThroughFallback() async throws {
        let fixture = try AgentFixture(), stub = HTTPStub()
        let provider = try fixture.claude(stub: stub)
        let full = try await provider.fetchAccount()
        let resets = try require(full.snapshot.freeResets)
        // The login is refused next; get_usage reports no free resets, so the last full reading's stay.
        stub.set(status: 401, body: "{}")
        let fallback = try await provider.fetchAccount()
        expectTrue(fixture.text("calls").contains("get_usage"))
        expectEqual(fallback.snapshot.freeResets, resets)
        // get_usage's own extra usage wins over the saved one.
        expectEqual(fallback.snapshot.extraUsage?.used, 12.34)
    }
    func testClaudeKeepsReadingWhenSecondCheckCrashes() async throws {
        let fixture = try AgentFixture(), stub = HTTPStub()
        let provider = try fixture.claude(mode: "secondAuthCrash", stub: stub)
        let result = try await provider.fetchAccount()
        expectEqual(result.snapshot.windows.map(\.id), ["five_hour", "seven_day", "seven_day_zephyr"])
        expectTrue(result.identity != nil)
        expectFalse(fixture.text("calls").contains("get_usage"))
    }
    func testClaudeFallsBackToGetUsage() async throws {
        let fixture = try AgentFixture(), stub = HTTPStub()
        stub.set(status: 401, body: "{}")
        let provider = try fixture.claude(stub: stub)
        // A refused login: Claude Code's get_usage answers instead (and renews the login).
        let result = try await provider.fetchAccount()
        expectEqual(stub.count, 1)
        expectTrue(fixture.text("calls").contains("get_usage"))
        expectEqual(result.snapshot.windows.map(\.id), ["five_hour", "seven_day", "seven_day_zephyr"])
        expectEqual(result.snapshot.windows.first?.usedPercent, 10)
        expectNil(result.snapshot.freeResets)
        expectEqual(result.snapshot.extraUsage?.used, 12.34)
        expectEqual(result.snapshot.plan, "pro")
        // A missing or expired login goes straight to get_usage.
        stub.set(status: 200)
        for login in ["missing", "expired"] {
            fixture.reset("calls"); fixture.set("login", login)
            _ = try await provider.fetchAccount()
            expectEqual(stub.count, 1); expectTrue(fixture.text("calls").contains("get_usage"))
        }
        // A custom config folder has its own Keychain item, so the default one is not read.
        fixture.set("login", "valid")
        var custom = provider
        custom.environment["CLAUDE_CONFIG_DIR"] = fixture.root.appendingPathComponent("config").path
        var reads = fixture.lines("security-args")
        _ = try await custom.fetchAccount()
        expectEqual(fixture.lines("security-args"), reads); expectEqual(stub.count, 1)
        // A denied Keychain read is not retried on every refresh.
        fixture.set("login", "denied")
        _ = try await provider.fetchAccount()
        fixture.set("login", "valid")
        reads = fixture.lines("security-args")
        _ = try await provider.fetchAccount()
        expectEqual(fixture.lines("security-args"), reads); expectEqual(stub.count, 1)
    }
    func testClaudeFailuresAndCancellation() async throws {
        let fixture = try AgentFixture(), stub = HTTPStub()
        var provider = try fixture.claude(mode: "signedOut", stub: stub)
        func failure(_ expected: AgentError, file: StaticString = #filePath, line: UInt = #line) async {
            do { _ = try await provider.fetchAccount(); fail("Expected \(expected)", file: file, line: line) }
            catch { expectEqual(error as? AgentError, expected, file: file, line: line) }
        }
        await failure(.signedOut(.claude))
        expectEqual(AgentError.signedOut(.claude).fixCommand, "claude auth login")
        expectFalse(FileManager.default.fileExists(atPath: fixture.root.appendingPathComponent("security-args").path))
        fixture.set("mode", "authCommandFailure"); await failure(.claudeProbeSetup(.commandFailed))
        // Refused by the server and not renewed by Claude Code: sign in again.
        stub.set(status: 401, body: "{}"); fixture.set("mode", "getUsageError"); await failure(.signedOut(.claude))
        // Offline or a server outage stays "can't reach", not "update Claude Code".
        stub.set(status: 500, body: "{}"); await failure(.unavailable(.claude))
        stub.set(status: 200); fixture.set("login", "expired"); await failure(.claudeProbeSetup(.commandFailed))
        fixture.set("login", "valid")
        // An unreadable reply falls back too.
        stub.set(status: 200, body: "{\"five_hour\":\"?\"}"); fixture.set("mode", "success")
        expectEqual(try await provider.fetchAccount().snapshot.windows.first?.usedPercent, 10)
        // A rate limit is not retried through get_usage, which calls the same server.
        fixture.reset("calls"); stub.set(status: 429, body: "{}", headers: ["Retry-After": "120"])
        do { _ = try await provider.fetchAccount(); fail("Expected rate limit") }
        catch {
            guard case .rateLimited(let until)? = error as? AgentError else { fail("Expected rate limit, got \(error)"); return }
            expectTrue((until ?? .distantPast) > Date().addingTimeInterval(100))
        }
        expectFalse(fixture.text("calls").contains("get_usage"))
        stub.set(status: 401, body: "{}")
        fixture.set("mode", "noLimits"); await failure(.signedOut(.claude))
        fixture.set("mode", "noPlan"); await failure(.unsupported(.claude))
        // A crash or timeout is temporary, even after a refused login.
        fixture.set("mode", "crash"); await failure(.unavailable(.claude))
        fixture.set("mode", "hang"); provider.probeTimeout = 0.5; await failure(.timeout(.claude))
        provider.probeTimeout = 30
        let running = Task { [provider] in try await provider.fetchAccount() }
        try await Task.sleep(for: .milliseconds(400))
        running.cancel()
        do { _ = try await running.value; fail("Expected cancellation") } catch { expectTrue(error is CancellationError) }
        if let text = try? String(contentsOf: fixture.root.appendingPathComponent("pid"), encoding: .utf8), let pid = Int32(text.trimmingCharacters(in: .whitespacesAndNewlines)) {
            expectTrue(kill(pid, 0) != 0)
        }
        fixture.reset("calls"); fixture.set("mode", "changedAccount"); await failure(.identityChanged)
        // The account changes between the sign-in check and the Keychain read.
        fixture.reset("security-args"); fixture.set("mode", "switchAfterKeychain"); stub.set(status: 200)
        await failure(.identityChanged)
        // A token from somewhere other than the stored claude.ai login: the Keychain is not read.
        fixture.reset("security-args"); fixture.reset("calls"); fixture.set("mode", "envToken")
        _ = try await provider.fetchAccount()
        expectFalse(FileManager.default.fileExists(atPath: fixture.root.appendingPathComponent("security-args").path))
        expectTrue(fixture.text("calls").contains("get_usage"))
        let target = fixture.root.appendingPathComponent("outside")
        try FileManager.default.createDirectory(at: target, withIntermediateDirectories: true)
        try? FileManager.default.removeItem(at: fixture.root.appendingPathComponent("app/ClaudeProbe"))
        try FileManager.default.createSymbolicLink(at: fixture.root.appendingPathComponent("app/ClaudeProbe"), withDestinationURL: target)
        await failure(.claudeProbeSetup(.workingDirectory))
    }
    func testClaudeStatusLineIsLastFallback() async throws {
        let fixture = try AgentFixture(), stub = HTTPStub()
        var provider = try fixture.claude(stub: stub)
        provider.useStatusLine = true
        let data = provider.directory
        func capture(_ percent: Int, at date: Date = Date()) throws {
            try? FileManager.default.removeItem(at: data.appendingPathComponent("claude.json"))
            try ClaudeCapture.capture(Data("{\"rate_limits\":{\"five_hour\":{\"used_percentage\":\(percent),\"resets_at\":4000000000}}}".utf8), directory: data, at: date)
        }
        let full = try await provider.fetchAccount()
        try capture(10)
        // A working source wins over the status line.
        expectEqual(try await provider.fetchAccount().snapshot.windows.first?.usedPercent, full.snapshot.windows.first?.usedPercent)
        stub.set(status: 500, body: "{}"); fixture.set("mode", "getUsageError")
        let fallback = try await provider.fetchAccount()
        expectEqual(fallback.snapshot.windows.map(\.id), ["five_hour", "seven_day", "seven_day_zephyr"])
        expectEqual(fallback.snapshot.windows.first?.usedPercent, 10)
        expectEqual(fallback.snapshot.freeResets, full.snapshot.freeResets) // Kept from the last full reading.
        // A capture from before the account was first seen is never attributed to it.
        try capture(10, at: Date().addingTimeInterval(-120))
        do { _ = try await provider.fetchAccount(); fail("Expected an error") }
        catch { expectEqual(error as? AgentError, .unavailable(.claude)) }
        // Off by default.
        try capture(10); provider.useStatusLine = false
        do { _ = try await provider.fetchAccount(); fail("Expected an error") }
        catch { expectEqual(error as? AgentError, .unavailable(.claude)) }
    }
    func testClaudeDiagnosticOmitsPrivateOutput() throws {
        let fixture = try AgentFixture()
        let provider = try fixture.claude()
        let process = Process(), pipe = Pipe()
        process.executableURL = URL(fileURLWithPath: CommandLine.arguments[0]).deletingLastPathComponent().appendingPathComponent("UsageBridge")
        process.arguments = ["--check-claude", "--claude-path", provider.executableOverride, "--directory", provider.directory.path, "--security-path", provider.securityPath]
        // Two guards keep the bridge off the real Keychain and network: the fake `security` tool, and a custom
        // config folder, which sends it straight to the fake Claude Code.
        var environment = provider.environment
        environment["CLAUDE_CONFIG_DIR"] = fixture.root.appendingPathComponent("config").path
        process.environment = environment
        process.standardOutput = pipe; process.standardError = FileHandle.nullDevice
        try process.run()
        let output = String(decoding: pipe.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self)
        process.waitUntilExit()
        expectEqual(process.terminationStatus, 0)
        expectEqual(output, "Claude check: quota read succeeded. Account details and usage values omitted.\n")
        expectTrue(fixture.text("calls").contains("get_usage"))
        expectFalse(output.contains("example.test"))
        expectFalse(output.contains("Zephyr"))
    }
    func testCodexAccountAndBrowserLogin() async throws {
        let fixture = try AgentFixture()
        let provider = try fixture.codex()
        let result = try await provider.fetchAccount()
        expectEqual(result.snapshot.windows.first?.remaining, 75)
        let calls = try String(contentsOf: fixture.root.appendingPathComponent("calls"), encoding: .utf8)
        expectFalse(calls.contains("login/start")); expectFalse(calls.contains("turn/")); expectTrue(calls.contains("account/read"))
        let opened = OpenedURLs()
        try await provider.signIn { url in await opened.append(url); return true }
        expectEqual(await opened.count(), 1)
        let failure = try fixture.codex(mode: "badURL")
        do { try await failure.signIn { _ in fail("Must not open foreign URL"); return true }; fail("Expected URL rejection") }
        catch { expectEqual(error as? AgentError, .invalidResponse(.codex)) }
        let changed = try fixture.codex(mode: "changedAccount")
        do { _ = try await changed.fetchAccount(); fail("Expected account isolation") }
        catch { expectEqual(error as? AgentError, .identityChanged) }
    }
    @MainActor
    func testMonitorSerializationPauseAndLateResults() async throws {
        let client = FakeAgentClient()
        let monitor = AgentMonitor(client: client)
        async let first: Void = monitor.refresh(force: true)
        async let duplicate: Void = monitor.refresh(force: true)
        _ = await (first, duplicate)
        expectEqual(await client.readCount(), 1); expectTrue(monitor.state.connected)
        // A connected account is verified by the read itself; no separate auth process.
        let checks = await client.checkCount()
        await monitor.refresh(force: true)
        expectEqual(await client.checkCount(), checks); expectEqual(await client.readCount(), 2); expectTrue(monitor.state.connected)
        await monitor.setPaused(true)
        expectEqual(monitor.state.phase, .paused); expectNil(monitor.state.snapshot)
        await monitor.refresh(force: true); expectEqual(await client.readCount(), 2)
        await monitor.setPaused(false); expectTrue(monitor.state.connected)
        await client.setError(.unavailable(.claude))
        await monitor.refresh(force: true)
        expectEqual(monitor.state.phase, .unavailable); expectTrue(monitor.state.snapshot != nil)
        expectTrue(monitor.nextRefresh > Date())
        await client.setError(.claudeProbeSetup(.commandFailed))
        await monitor.refresh(force: true)
        expectEqual(monitor.state.phase, .unavailable); expectTrue(monitor.state.snapshot != nil)
        await client.setError(.signedOut(.claude))
        await monitor.refresh(force: true); expectNil(monitor.state.snapshot); expectEqual(monitor.state.phase, .signInRequired)
        expectEqual(monitor.state.fixCommand, "claude auth login")
        await client.setError(nil)
        let pending = Task { await monitor.refresh(force: true) }
        await Task.yield()
        await monitor.setPaused(true)
        await pending.value
        expectEqual(monitor.state.phase, .paused); expectNil(monitor.state.snapshot)
        await monitor.setPaused(false)
        let login = Task { await monitor.signIn { _ in true } }
        try await Task.sleep(for: .milliseconds(10)); monitor.cancel()
        await login.value
        expectFalse(monitor.state.refreshing); expectEqual(monitor.state.phase, .signInRequired)
        await monitor.refresh(force: true); expectTrue(monitor.state.connected); expectNil(monitor.state.fixCommand)
        // The account changes inside the read itself, so the result never depends on scheduler timing.
        await client.switchAccountDuringNextRead("switched-during-read")
        await monitor.refresh(force: true)
        expectEqual(monitor.state.phase, .unavailable); expectNil(monitor.state.snapshot)
    }
    @MainActor
    func testVerifiedCacheAndRateLimitCooldown() async throws {
        let client = FakeAgentClient()
        let cached = UsageSnapshot(provider: .claude, observedAt: Date().addingTimeInterval(-1800), windows: [UsageWindow(id: "session", title: "Session", usedPercent: 75, resetsAt: nil)])
        let identity = AccountIdentity(provider: .claude, accountID: "fixture", displayName: "Sample")
        var scopes: [String] = []
        let monitor = AgentMonitor(client: client, cachedSnapshot: { scope in scopes.append(scope); return cached })
        await client.setError(.unavailable(.claude))
        await monitor.refresh(force: true)
        expectEqual(scopes, [identity.scope]); expectEqual(monitor.state.snapshot, cached)
        expectFalse(monitor.state.connected)
        await client.setAccount("different")
        await monitor.refresh(force: true)
        expectEqual(scopes.last, AccountIdentity(provider: .claude, accountID: "different", displayName: "Sample").scope)
        await client.setError(.rateLimited(Date().addingTimeInterval(60)))
        await monitor.refresh(force: true)
        let reads = await client.readCount()
        await monitor.refresh(force: true)
        expectEqual(await client.readCount(), reads)
        expectTrue(monitor.nextRefresh > Date().addingTimeInterval(50))
        // Resuming during a cooldown explains the wait instead of showing a bare "Unavailable".
        await monitor.setPaused(true); await monitor.setPaused(false)
        expectEqual(monitor.state.error, AgentError.rateLimited(nil).localizedDescription)
        expectEqual(await client.readCount(), reads)
    }
}

private actor OpenedURLs {
    var urls: [URL] = []
    func append(_ url: URL) { urls.append(url) }
    func count() -> Int { urls.count }
}

private actor FakeAgentClient: AgentClient {
    nonisolated let provider: ProviderID = .claude
    private var reads = 0
    private var checks = 0
    private var error: AgentError?
    private var account = "fixture"
    private var nextReadAccount: String?
    func readCount() -> Int { reads }
    func checkCount() -> Int { checks }
    func setError(_ error: AgentError?) { self.error = error }
    func setAccount(_ value: String) { account = value }
    func switchAccountDuringNextRead(_ value: String) { nextReadAccount = value }
    func checkAuthentication() async throws -> AccountIdentity? {
        checks += 1
        if let error, error.phase != .unavailable { throw error }
        return AccountIdentity(provider: .claude, accountID: account, displayName: "Sample")
    }
    func fetchAccount() async throws -> AccountUsage {
        reads += 1
        // Deliberately ignores task cancellation to exercise the monitor's generation guard.
        try? await Task.sleep(for: .milliseconds(50))
        if let nextReadAccount { account = nextReadAccount; self.nextReadAccount = nil }
        if let error { throw error }
        return AccountUsage(identity: AccountIdentity(provider: .claude, accountID: account, displayName: "Sample"), snapshot: UsageSnapshot(provider: .claude, observedAt: Date(), windows: [UsageWindow(id: "session", title: "Session", usedPercent: 90, resetsAt: Date().addingTimeInterval(3600))]))
    }
    // Lasts until cancelled, so a test can always cancel it mid-flight regardless of runner speed.
    func signIn(openBrowser: @escaping AgentBrowserOpener) async throws { try? await Task.sleep(for: .seconds(10)) }
}

private final class AgentFixture {
    let root: URL
    init() throws {
        root = FileManager.default.temporaryDirectory.appendingPathComponent("AI Usage agent '\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
    }
    deinit { try? FileManager.default.removeItem(at: root) }
    func executable(_ name: String, script: String) throws -> URL {
        let path = root.appendingPathComponent(name)
        try Data(script.utf8).write(to: path)
        try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: path.path)
        return path
    }
    func text(_ name: String) -> String { (try? String(contentsOf: root.appendingPathComponent(name), encoding: .utf8)) ?? "" }
    func lines(_ name: String) -> Int { text(name).filter { $0 == "\n" }.count }
    func set(_ name: String, _ value: String) { try? Data(value.utf8).write(to: root.appendingPathComponent(name)) }
    func reset(_ name: String) { try? FileManager.default.removeItem(at: root.appendingPathComponent(name)) }
    var environment: [String: String] {
        var env = ProcessInfo.processInfo.environment
        env["AI_USAGE_FIXTURE"] = root.path
        env["ANTHROPIC_API_KEY"] = "synthetic-not-a-real-key"
        env.removeValue(forKey: "CLAUDE_CONFIG_DIR")
        return env
    }
    /// Far-future dates, so the fixtures never expire while the tests run.
    static let endpoint = Data(ClaudeFixtures.endpoint.replacingOccurrences(of: "2027-", with: "2099-").utf8)
    static let getUsage = ClaudeFixtures.getUsage.replacingOccurrences(of: "2027-", with: "2099-")
    /// A fake Claude Code, a fake `security` tool and a stub HTTP transport. Nothing here touches the
    /// real Keychain or network.
    func claude(mode: String = "success", login: String = "valid", stub: HTTPStub = HTTPStub()) throws -> ClaudeCLIProvider {
        set("mode", mode); set("login", login); set("getusage.json", Self.getUsage)
        let security = try executable("security", script: #"""
        #!/usr/bin/python3
        import json, os, pathlib, sys, time
        root = pathlib.Path(__file__).resolve().parent
        with (root / 'security-args').open('a') as log: log.write(' '.join(sys.argv[1:]) + '\n')
        assert sys.argv[1:4] == ['find-generic-password', '-a', os.environ.get('FAKE_USER', sys.argv[3])] and sys.argv[4:] == ['-s', 'Claude Code-credentials', '-w']
        login = (root / 'login').read_text()
        if login == 'missing': sys.exit(44)
        if login == 'denied': sys.exit(51)
        expires = time.time() + (-3600 if login == 'expired' else 3600)
        print(json.dumps({'claudeAiOauth': {'accessToken': 'synthetic-token-123', 'refreshToken': 'synthetic-refresh', 'expiresAt': int(expires * 1000), 'subscriptionType': 'max'}}))
        """#)
        let path = try executable("claude", script: #"""
        #!/usr/bin/python3
        import json, os, pathlib, sys, time
        root = pathlib.Path(os.environ['AI_USAGE_FIXTURE'])
        mode = (root / 'mode').read_text()
        args = sys.argv[1:]
        with (root / 'argv').open('a') as log: log.write(' '.join(args) + '\n')
        assert 'ANTHROPIC_API_KEY' not in os.environ
        assert not any('synthetic-token' in value for value in os.environ.values())
        if args == ['auth', 'status']:
            if mode == 'authCommandFailure': sys.exit(2)
            if mode == 'secondAuthCrash' and (root / 'security-args').exists(): sys.exit(2)
            account = 'b' if mode == 'changedAccount' and (root / 'calls').exists() else 'a'
            if mode == 'switchAfterKeychain' and (root / 'security-args').exists(): account = 'b'
            method = 'oauth_token' if mode == 'envToken' else 'claude.ai'
            print(json.dumps({'loggedIn': mode != 'signedOut', 'authMethod': method, 'email': account + '@example.test', 'orgId': 'synthetic-org', 'configDirectory': 'synthetic-profile'}))
        elif args == ['--version']:
            print('9.9.9 (Claude Code)')
        elif args == ['auth', 'login']:
            assert 'BROWSER' not in os.environ
            (root / 'calls').write_text('login')
        else:
            assert args == ['-p', '--input-format', 'stream-json', '--output-format', 'stream-json', '--verbose', '--no-session-persistence', '--strict-mcp-config', '--settings', '{"disableAllHooks":true}']
            assert os.environ['BROWSER'] == '/usr/bin/false'
            (root / 'pid').write_text(str(os.getpid()))
            with (root / 'calls').open('a') as log: log.write('get_usage\n')
            if mode == 'hang': time.sleep(60)
            for line in sys.stdin:
                request = json.loads(line)
                rid, subtype = request['request_id'], request['request']['subtype']
                print(json.dumps({'type': 'system', 'subtype': 'status'}), flush=True)
                if subtype == 'initialize':
                    reply = {'subtype': 'success', 'request_id': rid, 'response': {}}
                else:
                    assert subtype == 'get_usage' and request['request']['skip_behaviors'] is True
                    if mode == 'crash': sys.exit(3)
                    if mode == 'getUsageError': reply = {'subtype': 'error', 'request_id': rid, 'error': 'Unsupported control request'}
                    elif mode == 'noLimits': reply = {'subtype': 'success', 'request_id': rid, 'response': {'rate_limits_available': True, 'rate_limits': None}}
                    elif mode == 'noPlan': reply = {'subtype': 'success', 'request_id': rid, 'response': {'rate_limits_available': False, 'rate_limits': None}}
                    else: reply = {'subtype': 'success', 'request_id': rid, 'response': {'rate_limits_available': True, 'subscription_type': 'pro', 'rate_limits': json.loads((root / 'getusage.json').read_text())}}
                print(json.dumps({'type': 'control_response', 'response': reply}), flush=True)
        """#)
        return ClaudeCLIProvider(executableOverride: path.path, directory: root.appendingPathComponent("app"), environment: environment,
                                 securityPath: security.path, transport: stub.transport)
    }
    func codex(mode: String = "success") throws -> CodexProvider {
        try Data(mode.utf8).write(to: root.appendingPathComponent("mode"))
        let path = try executable("codex", script: #"""
        #!/usr/bin/python3
        import json, os, pathlib, sys
        root = pathlib.Path(os.environ['AI_USAGE_FIXTURE'])
        mode = (root / 'mode').read_text()
        account_reads = 0
        for line in sys.stdin:
            request = json.loads(line)
            method = request['method']
            with (root / 'calls').open('a') as log: log.write(method+'\n')
            if method == 'initialized': continue
            if method == 'initialize': result = {}
            elif method == 'account/read':
                account_reads += 1
                result = {'account':{'type':'chatgpt','email':('b' if mode == 'changedAccount' and account_reads > 1 else 'a')+'@example.test'}}
            elif method == 'account/rateLimits/read':
                result = {'rateLimits':{'primary':{'usedPercent':25,'windowDurationMins':300,'resetsAt':1900000000}}}
            elif method == 'account/login/start':
                result = {'loginId':'synthetic-login','authUrl':'https://example.test/' if mode == 'badURL' else 'https://auth.openai.com/authorize?synthetic=1'}
            else: raise AssertionError('Unexpected method')
            print(json.dumps({'id':request['id'],'result':result}), flush=True)
            if method == 'account/login/start':
                print(json.dumps({'method':'account/login/completed','params':{'loginId':'synthetic-login','success':True}}), flush=True)
        """#)
        return CodexProvider(executableOverride: path.path, environment: environment)
    }
}

/// Answers the usage request without a network, and records what was sent.
private final class HTTPStub: @unchecked Sendable {
    private let lock = NSLock()
    private var status = 200
    private var body = AgentFixture.endpoint
    private var headers: [String: String] = [:]
    private var requests: [URLRequest] = []
    func set(status: Int, body: String? = nil, headers: [String: String] = [:]) {
        lock.lock(); defer { lock.unlock() }
        self.status = status; self.body = body.map { Data($0.utf8) } ?? AgentFixture.endpoint; self.headers = headers
    }
    var count: Int { lock.lock(); defer { lock.unlock() }; return requests.count }
    var last: URLRequest? { lock.lock(); defer { lock.unlock() }; return requests.last }
    var transport: ClaudeUsageTransport {
        { [self] request in
            lock.withLock {
                requests.append(request)
                return (body, HTTPURLResponse(url: request.url!, statusCode: status, httpVersion: "HTTP/1.1", headerFields: headers)!)
            }
        }
    }
}
