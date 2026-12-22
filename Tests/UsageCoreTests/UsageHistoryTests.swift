import Foundation
import libzstd
import UsageCore

/// Synthetic logs only. Every number here is made up.
final class UsageHistoryTests {
    static var checks: [(String, () async throws -> Void)] {
        let tests = UsageHistoryTests()
        return [
            ("Log timestamps", { try await tests.testTimestamps() }),
            ("Price table rules and bundled file", { try tests.testPrices() }),
            ("Claude repeated content blocks count once", { try await tests.testClaudeRepeatedBlocks() }),
            ("Claude advisor, 1-hour cache and fast mode", { try await tests.testClaudeAdvisorCacheAndFast() }),
            ("Codex cumulative counters and resume", { try await tests.testCodexCountersAndRestart() }),
            ("Codex fork copies are skipped", { try await tests.testCodexFork() }),
            ("Codex session in .jsonl and .jsonl.zst counts once", { try await tests.testCodexPlainAndCompressedCopy() }),
            ("Codex repeated events inside one file stay", { try await tests.testRepeatedEventsInsideOneFile() }),
            ("Unpriced models", { try await tests.testUnpricedModels() }),
            ("Plain log resumes from its last line", { try await tests.testResume() }),
            ("Cache writes are throttled", { try await tests.testCacheWritesAreThrottled() }),
            ("Compressed log is never reopened", { try await tests.testCompressedNeverReopened() }),
            ("Only today and recently changed files", { try await tests.testTodayWindow() }),
            ("Today, 7 days and 90 days from one cache", { try await tests.testPeriods() }),
            ("Counts older than 90 days are dropped", { try await tests.testOldCountsAreDropped() }),
            ("Deleted logs keep counting", { try await tests.testDeletedLogsKeepCounting() }),
            ("Old logs are saved apart and rarely rewritten", { try await tests.testArchiveFile() }),
            ("A big read is saved right away", { try await tests.testBigReadIsSaved() }),
            ("Today leaves the archive on disk", { try await tests.testTodayLeavesArchiveOnDisk() }),
            ("Archived Codex chats count once", { try await tests.testArchivedCodexChats() }),
            ("Standard log folders", { tests.testStandardLocations() }),
            ("Resume after a line longer than one read chunk", { try await tests.testResumeAfterLongLine() }),
            ("Compressed log that fills the last output buffer", { try await tests.testCompressedExactBufferSize() })
        ]
    }

    // 2027-01-15 08:00 UTC; "today" starts at 2027-01-15 00:00 UTC.
    let now = Date(timeIntervalSince1970: 1_800_000_000)
    var calendar: Calendar {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "UTC")!
        return calendar
    }

    /// Whole-dollar prices keep the expected costs exact.
    let prices = try! ModelPrices(data: Data("""
    {"models": {
      "test-claude": {"input_cost_per_token": 1, "output_cost_per_token": 2, "cache_read_input_token_cost": 0.5,
                      "cache_creation_input_token_cost": 1.25, "cache_creation_input_token_cost_above_1hr": 2, "fast_multiplier": 6,
                      "input_cost_per_token_above_200k_tokens": 10, "output_cost_per_token_above_200k_tokens": 20},
      "test-advisor": {"input_cost_per_token": 3, "output_cost_per_token": 4},
      "gpt-test": {"input_cost_per_token": 1, "output_cost_per_token": 10, "cache_read_input_token_cost": 0.25,
                   "input_cost_per_token_priority": 2, "output_cost_per_token_priority": 20}
    }}
    """.utf8))

    func time(_ secondsAfterMidnight: Int) -> String {
        let formatter = ISO8601DateFormatter()
        formatter.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        return formatter.string(from: Date(timeIntervalSince1970: 1_799_971_200 + Double(secondsAfterMidnight)))
    }

    final class Sandbox {
        let root: URL
        var claude: URL { root.appendingPathComponent("claude/projects") }
        var codex: URL { root.appendingPathComponent("codex/sessions") }
        var codexArchived: URL { root.appendingPathComponent("codex/archived_sessions") }
        var cacheURL: URL { root.appendingPathComponent("cache/usage-history-cache.json") }
        init() throws {
            root = FileManager.default.temporaryDirectory.appendingPathComponent("usage-history-\(UUID().uuidString)")
            try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        }
        deinit {
            _ = try? FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: root.path)
            try? FileManager.default.removeItem(at: root)
        }
        @discardableResult
        func write(_ folder: URL, _ name: String, _ text: String, modified: Date) throws -> URL {
            let url = folder.appendingPathComponent(name)
            try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            try Data(text.utf8).write(to: url)
            try FileManager.default.setAttributes([.modificationDate: modified], ofItemAtPath: url.path)
            return url
        }
        func append(_ url: URL, _ text: String, modified: Date) throws {
            let handle = try FileHandle(forWritingTo: url)
            try handle.seekToEnd()
            try handle.write(contentsOf: Data(text.utf8))
            try handle.close()
            try FileManager.default.setAttributes([.modificationDate: modified], ofItemAtPath: url.path)
        }
        /// `saveInterval: 0` writes the disk cache on every change, so restarts can be tested.
        func history(_ prices: ModelPrices, persistent: Bool = true, saveInterval: TimeInterval = 0) -> UsageHistory {
            UsageHistory(locations: .init(claudeProjects: claude, codexSessions: codex, codexArchived: codexArchived),
                         cacheURL: persistent ? cacheURL : nil, prices: prices,
                         saveInterval: saveInterval)
        }
    }

    func zstd(_ text: String) throws -> Data {
        let source = Data(text.utf8)
        var output = Data(count: ZSTD_compressBound(source.count))
        let written = output.withUnsafeMutableBytes { out in
            source.withUnsafeBytes { input in ZSTD_compress(out.baseAddress, out.count, input.baseAddress, input.count, 3) }
        }
        guard ZSTD_isError(written) == 0 else { throw UsageHistoryError("compress failed") }
        return output.prefix(written)
    }

    /// Text that zstd can't shrink much, so the compressed file spans several blocks.
    func noise(_ count: Int) -> String {
        var seed: UInt64 = 42
        return String((0..<count).map { _ -> Character in
            seed = seed &* 6_364_136_223_846_793_005 &+ 1_442_695_040_888_963_407
            return Character(UnicodeScalar(UInt8(97 + (seed >> 33) % 26)))
        })
    }

    /// `now` minus whole days.
    func ago(_ days: Int) -> Date {
        let seconds = TimeInterval(days) * 86_400
        return now.addingTimeInterval(-seconds)
    }

    func expectClose(_ actual: Double?, _ expected: Double, file: StaticString = #filePath, line: UInt = #line) {
        guard let actual else { return fail("cost is nil, expected \(expected)", file: file, line: line) }
        if abs(actual - expected) > 1e-6 * max(1, abs(expected)) { fail("\(actual) != \(expected)", file: file, line: line) }
    }

    // MARK: Lines

    func claudeLine(_ seconds: Int, id: String = "msg_1", request: String = "req_1", model: String = "test-claude",
                    input: Int = 10, output: Int = 5, cacheRead: Int = 0, cacheWrite: Int = 0, extraUsage: String = "",
                    session: String = "claude-session-1") -> String {
        """
        {"type":"assistant","timestamp":"\(time(seconds))","requestId":"\(request)","sessionId":"\(session)","message":{"id":"\(id)","model":"\(model)","usage":{"input_tokens":\(input),"output_tokens":\(output),"cache_read_input_tokens":\(cacheRead),"cache_creation_input_tokens":\(cacheWrite)\(extraUsage)}}}

        """
    }

    func codexMeta(_ seconds: Int, id: String, extra: String = "") -> String {
        "{\"type\":\"session_meta\",\"timestamp\":\"\(time(seconds))\",\"payload\":{\"id\":\"\(id)\",\"model_provider\":\"openai\"\(extra)}}\n"
    }
    func codexTurn(_ seconds: Int, model: String = "gpt-test") -> String {
        "{\"type\":\"turn_context\",\"timestamp\":\"\(time(seconds))\",\"payload\":{\"turn_id\":\"t1\",\"model\":\"\(model)\"}}\n"
    }
    func usageJSON(_ input: Int, _ cached: Int, _ output: Int) -> String {
        "{\"input_tokens\":\(input),\"cached_input_tokens\":\(cached),\"output_tokens\":\(output),\"reasoning_output_tokens\":0,\"total_tokens\":\(input + output)}"
    }
    func codexCount(_ seconds: Int, last: (Int, Int, Int), total: (Int, Int, Int)?) -> String {
        let totalJSON = total.map { ",\"total_token_usage\":\(usageJSON($0.0, $0.1, $0.2))" } ?? ""
        return "{\"type\":\"event_msg\",\"timestamp\":\"\(time(seconds))\",\"payload\":{\"type\":\"token_count\",\"info\":{\"last_token_usage\":\(usageJSON(last.0, last.1, last.2))\(totalJSON)}}}\n"
    }
    func codexRequest(_ seconds: Int, response: String?, usage: (Int, Int, Int)) -> String {
        let id = response.map { ",\"response_id\":\"\($0)\"" } ?? ""
        return "{\"type\":\"token_usage_record\",\"timestamp\":\"\(time(seconds))\",\"payload\":{\"usage\":\(usageJSON(usage.0, usage.1, usage.2))\(id)}}\n"
    }

    // MARK: Checks

    func testTimestamps() async throws {
        let box = try Sandbox()
        func line(_ timestamp: String, _ id: String, output: Int) -> String {
            claudeLine(0, id: id, request: id, output: output).replacingOccurrences(of: time(0), with: timestamp)
        }
        // Inside today: with and without fractions, long fractions, and a zone offset.
        var text = line("2027-01-15T00:00:00Z", "a", output: 1) + line("2027-01-15T07:59:59.9999999Z", "b", output: 2)
            + line("2027-01-15T02:00:00.5+02:00", "c", output: 4)
        // Outside: a millisecond before midnight, at "now", an offset that lands yesterday, and nonsense.
        text += line("2027-01-14T23:59:59.999Z", "d", output: 100) + line("2027-01-15T08:00:00Z", "e", output: 100)
            + line("2027-01-15T01:59:59+02:00", "f", output: 100) + line("yesterday", "g", output: 100)
        try box.write(box.claude, "p/times.jsonl", text, modified: now)
        let claude = try require(await box.history(prices).today(now: now, calendar: calendar).tool(.claude))
        expectEqual(claude.tokens.output, 7)
    }

    func testPrices() throws {
        let rate = try require(prices.rate(for: "  Test-Claude[1m] "))
        expectEqual(rate.rates(speed: .standard, promptTokens: 1000).input, 1)
        expectEqual(rate.rates(speed: .standard, promptTokens: 1000).cacheWrite1h, 2)
        // Above 200k prompt tokens every token bills at the higher tier; missing cache prices keep the ratio to input.
        let high = rate.rates(speed: .standard, promptTokens: 200_001)
        expectEqual(high.input, 10)
        expectEqual(high.output, 20)
        expectEqual(high.cacheRead, 5)
        expectEqual(rate.rates(speed: .fast, promptTokens: 10).output, 12)
        // Priority prices are Codex's fast tier; a model without one keeps standard prices.
        expectEqual(try require(prices.rate(for: "gpt-test")).rates(speed: .fast, promptTokens: 10).output, 20)
        expectEqual(try require(prices.rate(for: "test-advisor")).rates(speed: .fast, promptTokens: 10).output, 4)
        for name in ["opus", "Sonnet", "anthropic/haiku", "<synthetic>", "fable[1m]", "unknown-model", ""] {
            expectNil(prices.rate(for: name))
        }
        // The real table ships in the UsageCore resource bundle.
        let bundled = ModelPrices.bundled()
        expectTrue(bundled.models.count > 100)
        expectTrue(bundled.rate(for: "claude-opus-4-6") != nil)
        expectTrue(bundled.rate(for: "gpt-5.1-codex") != nil)
        expectTrue(bundled.rate(for: "claude-opus-5-6") != nil)
        expectTrue(bundled.rate(for: "claude-sonnet-5-6[1m]") != nil)
    }

    func testClaudeRepeatedBlocks() async throws {
        let box = try Sandbox()
        // One message split into three content blocks; the last block carries the final output count.
        let text = claudeLine(100, output: 1) + claudeLine(101, output: 7) + claudeLine(102, output: 3)
            + claudeLine(200, id: "msg_2", request: "req_2", input: 20, output: 10)
            + claudeLine(300, id: "msg_3", request: "req_3", model: "<synthetic>", input: 999, output: 999)
            + "{\"type\":\"user\",\"timestamp\":\"\(time(10))\",\"message\":{\"usage\":{\"input_tokens\":999}}}\n"
            + "not json with \"usage\"\n"
        try box.write(box.claude, "project-a/session.jsonl", text, modified: now)
        // A resumed session copies an earlier message into a new file; it must not count again.
        try box.write(box.claude, "project-b/continued.jsonl", claudeLine(100, output: 7), modified: now)
        let report = await box.history(prices).today(now: now, calendar: calendar)
        let claude = try require(report.tool(.claude))
        expectEqual(claude.models.count, 1)
        let model = try require(claude.models.first)
        expectEqual(model.model, "test-claude")
        expectEqual(model.requests, 2)
        expectEqual(model.tokens, TokenCounts(input: 30, cachedInput: 0, cacheWrite: 0, output: 17))
        expectEqual(model.sessions, 1)
        expectClose(model.cost, 30 * 1 + 17 * 2)
        expectEqual(claude.sessions, 1)
        expectTrue(claude.logsFound)
        expectTrue(claude.unpricedModels.isEmpty)
    }

    func testClaudeAdvisorCacheAndFast() async throws {
        let box = try Sandbox()
        let advisor = ",\"cache_creation\":{\"ephemeral_1h_input_tokens\":40},\"iterations\":[{\"type\":\"message\",\"input_tokens\":5},{\"type\":\"advisor_message\",\"model\":\"test-advisor\",\"input_tokens\":7,\"output_tokens\":3}]"
        let text = claudeLine(100, input: 10, output: 5, cacheRead: 100, cacheWrite: 50, extraUsage: advisor)
            // The same message again (another content block): the advisor call also counts once.
            + claudeLine(101, input: 10, output: 5, cacheRead: 100, cacheWrite: 50, extraUsage: advisor)
            + claudeLine(200, id: "msg_fast", request: "req_fast", input: 1, output: 1, extraUsage: ",\"speed\":\"fast\"")
        try box.write(box.claude, "p/s.jsonl", text, modified: now)
        let claude = try require(await box.history(prices).today(now: now, calendar: calendar).tool(.claude))
        let main = try require(claude.models.first { $0.model == "test-claude" })
        let helper = try require(claude.models.first { $0.model == "test-advisor" })
        expectEqual(main.tokens, TokenCounts(input: 11, cachedInput: 100, cacheWrite: 50, output: 6))
        // 10 input + 100 cache reads at 0.5 + 10 five-minute writes at 1.25 + 40 one-hour writes at 2 + 5 output at 2,
        // plus the fast request: (1 input + 1 output at 2) times 6.
        let mainCost: Double = 10 + 50 + 12.5 + 80 + 10
        expectClose(main.cost, mainCost + 18)
        expectEqual(helper.tokens, TokenCounts(input: 7, cachedInput: 0, cacheWrite: 0, output: 3))
        expectEqual(helper.requests, 1)
        expectClose(helper.cost, 7 * 3 + 3 * 4)
        expectClose(claude.cost, 213.5)
    }

    func testCodexCountersAndRestart() async throws {
        let box = try Sandbox()
        var text = codexMeta(0, id: "codex-1") + codexTurn(1)
        text += codexCount(10, last: (100, 20, 10), total: (100, 20, 10))
        // The same snapshot sent again is not a new request.
        text += codexCount(11, last: (100, 20, 10), total: (100, 20, 10))
        // Context-size marker: no input or output, never billed.
        text += codexCount(12, last: (0, 0, 0), total: (100, 20, 10))
        text += codexCount(20, last: (50, 0, 5), total: (150, 20, 15))
        // Resumed in a new Codex process: counters restart at this request.
        text += codexCount(30, last: (40, 10, 4), total: (40, 10, 4))
        // A replay of that same restart event does not count twice.
        text += codexCount(30, last: (40, 10, 4), total: (40, 10, 4))
        // A turn on a faster tier.
        text += "{\"type\":\"event_msg\",\"timestamp\":\"\(time(40))\",\"payload\":{\"type\":\"thread_settings_applied\",\"thread_settings\":{\"service_tier\":\"priority\"}}}\n"
        text += codexCount(41, last: (10, 0, 1), total: (50, 10, 5))
        try box.write(box.codex, "2027/01/15/rollout-a.jsonl", text, modified: now)
        let codex = try require(await box.history(prices).today(now: now, calendar: calendar).tool(.codex))
        let model = try require(codex.models.first)
        expectEqual(model.requests, 4)
        // Codex counts cached tokens inside input; the report keeps them apart.
        expectEqual(model.tokens, TokenCounts(input: 170, cachedInput: 30, cacheWrite: 0, output: 20))
        // Per request: uncached input, cache reads at 0.25, output at 10; the last one at priority prices.
        let first: Double = 80 + 5 + 100
        let second: Double = 50 + 50
        let restart: Double = 30 + 2.5 + 40
        let priority: Double = 20 + 20
        expectClose(model.cost, first + second + restart + priority)
        expectEqual(codex.sessions, 1)
    }

    func testCodexFork() async throws {
        let box = try Sandbox()
        var text = codexMeta(100, id: "child", extra: ",\"forked_from_id\":\"parent\"") + codexTurn(100)
        // Parent history copied in a burst, already billed in the parent's own file.
        text += codexCount(100, last: (1000, 0, 100), total: (1000, 0, 100))
        text += codexCount(100, last: (2000, 0, 200), total: (3000, 0, 300))
        // The child's own request, seconds later.
        text += codexCount(110, last: (10, 0, 1), total: (3010, 0, 301))
        try box.write(box.codex, "2027/01/15/rollout-child.jsonl", text, modified: now)
        let codex = try require(await box.history(prices).today(now: now, calendar: calendar).tool(.codex))
        expectEqual(codex.tokens, TokenCounts(input: 10, cachedInput: 0, cacheWrite: 0, output: 1))
    }

    func testCodexPlainAndCompressedCopy() async throws {
        let box = try Sandbox()
        var text = codexMeta(0, id: "moved") + codexTurn(1)
        text += codexCount(10, last: (100, 0, 10), total: (100, 0, 10))
        // An older Codex event with no running total.
        text += codexCount(15, last: (5, 0, 1), total: nil)
        text += codexRequest(20, response: "resp_1", usage: (30, 0, 3))
        // Once requests carry ids, context snapshots no longer bill.
        text += codexCount(30, last: (7, 0, 7), total: (142, 0, 21))
        // The live file and the compressed copy Codex makes after the session ends, both still on disk.
        try box.write(box.codex, "2027/01/15/rollout-moved.jsonl", text, modified: now)
        let compressed = box.codex.appendingPathComponent("2027/01/15/rollout-moved.jsonl.zst")
        try zstd(text).write(to: compressed)
        try FileManager.default.setAttributes([.modificationDate: now], ofItemAtPath: compressed.path)
        let history = box.history(prices)
        let codex = try require(await history.today(now: now, calendar: calendar).tool(.codex))
        expectEqual(await history.openedFiles().count, 2)
        expectEqual(codex.tokens, TokenCounts(input: 135, cachedInput: 0, cacheWrite: 0, output: 14))
        expectEqual(codex.models.first?.requests, 3)
        expectEqual(codex.sessions, 1)
    }

    func testRepeatedEventsInsideOneFile() async throws {
        let box = try Sandbox()
        // Two requests with the same time and counts: both are real.
        let text = codexMeta(0, id: "twice") + codexTurn(1)
            + codexCount(10, last: (10, 0, 1), total: (10, 0, 1)) + codexCount(10, last: (10, 0, 1), total: (20, 0, 2))
        try box.write(box.codex, "2027/01/15/rollout-twice.jsonl", text, modified: now)
        let single = try require(await box.history(prices, persistent: false).today(now: now, calendar: calendar).tool(.codex))
        expectEqual(single.tokens.output, 2)
        // The same session also in a compressed copy: still two, not four.
        let copy = box.codex.appendingPathComponent("2027/01/15/rollout-twice.jsonl.zst")
        try zstd(text).write(to: copy)
        try FileManager.default.setAttributes([.modificationDate: now], ofItemAtPath: copy.path)
        let both = try require(await box.history(prices, persistent: false).today(now: now, calendar: calendar).tool(.codex))
        expectEqual(both.tokens.output, 2)
        expectEqual(both.models.first?.requests, 2)
    }

    func testUnpricedModels() async throws {
        let box = try Sandbox()
        try box.write(box.claude, "p/s.jsonl", claudeLine(10, model: "opus") + claudeLine(20, id: "m2", request: "r2", model: "claude-test-next"), modified: now)
        let mixed = claudeLine(10, id: "m3", request: "r3", model: "test-claude[1m]") + claudeLine(20, id: "m4", request: "r4", model: "mystery-model")
        try box.write(box.claude, "q/s.jsonl", mixed, modified: now)
        let claude = try require(await box.history(prices).today(now: now, calendar: calendar).tool(.claude))
        expectEqual(Set(claude.unpricedModels), ["opus", "claude-test-next", "mystery-model"])
        expectEqual(claude.models.first?.model, "test-claude[1m]")
        for model in claude.models where model.model != "test-claude[1m]" { expectNil(model.cost) }
        // The total covers only priced models; the report says some usage is unpriced.
        expectClose(claude.cost, 10 + 5 * 2)

        let onlyUnknown = try Sandbox()
        try onlyUnknown.write(onlyUnknown.claude, "p/s.jsonl", claudeLine(10, model: "mystery-model"), modified: now)
        let unknown = try require(await onlyUnknown.history(prices).today(now: now, calendar: calendar).tool(.claude))
        expectNil(unknown.cost)
        let codex = try require(await onlyUnknown.history(prices).today(now: now, calendar: calendar).tool(.codex))
        expectFalse(codex.logsFound)
        expectEqual(codex.cost, 0)
    }

    func testCacheWritesAreThrottled() async throws {
        let box = try Sandbox()
        let url = try box.write(box.claude, "p/live.jsonl", claudeLine(100, id: "a", request: "a", output: 1), modified: now.addingTimeInterval(-60))
        let history = box.history(prices, saveInterval: 300)
        _ = await history.today(now: now, calendar: calendar)
        let firstWrite = try require(try? Data(contentsOf: box.cacheURL))
        // A growing live log changes on every scan; the disk copy waits, the memory copy doesn't.
        try box.append(url, claudeLine(101, id: "b", request: "b", output: 2), modified: now)
        expectEqual(try require(await history.today(now: now, calendar: calendar).tool(.claude)).tokens.output, 3)
        expectEqual(try? Data(contentsOf: box.cacheURL), firstWrite)
        // A restart before the next write re-reads the changed file and still counts it right.
        let restarted = box.history(prices, saveInterval: 300)
        expectEqual(try require(await restarted.today(now: now, calendar: calendar).tool(.claude)).tokens.output, 3)
    }

    func testResume() async throws {
        let box = try Sandbox()
        let first = claudeLine(100, id: "a", request: "a", output: 1)
        let second = claudeLine(200, id: "b", request: "b", output: 2)
        let half = second.count / 2
        let url = try box.write(box.claude, "p/live.jsonl", first + String(second.prefix(half)), modified: now.addingTimeInterval(-60))
        let history = box.history(prices)
        expectEqual(try require(await history.today(now: now, calendar: calendar).tool(.claude)).tokens.output, 1)
        // The rest of the half line arrives, plus one more message block.
        try box.append(url, String(second.dropFirst(half)) + claudeLine(201, id: "b", request: "b", output: 4), modified: now)
        expectEqual(try require(await history.today(now: now, calendar: calendar).tool(.claude)).tokens.output, 1 + 4)
        expectEqual(await history.openedFiles().map { URL(fileURLWithPath: $0).resolvingSymlinksInPath() }, [url.resolvingSymlinksInPath()])
        // A fresh start reads the saved cache from disk: same totals, nothing opened.
        let restarted = box.history(prices)
        expectEqual(try require(await restarted.today(now: now, calendar: calendar).tool(.claude)).tokens.output, 5)
        expectTrue(await restarted.openedFiles().isEmpty)
        // Codex keeps its model and counters across a resume.
        let codexURL = try box.write(box.codex, "2027/01/15/live.jsonl", codexMeta(0, id: "c") + codexTurn(1)
            + codexCount(10, last: (10, 0, 1), total: (10, 0, 1)), modified: now.addingTimeInterval(-30))
        expectEqual(try require(await restarted.today(now: now, calendar: calendar).tool(.codex)).tokens.output, 1)
        try box.append(codexURL, codexCount(20, last: (20, 0, 2), total: (30, 0, 3)), modified: now)
        expectEqual(try require(await restarted.today(now: now, calendar: calendar).tool(.codex)).tokens.output, 3)
        // A file rewritten to the same size with new content is read again from the start.
        let rewritten = claudeLine(100, id: "x", request: "x", output: 9)
        try box.write(box.claude, "p/other.jsonl", claudeLine(100, id: "y", request: "y", output: 8), modified: now.addingTimeInterval(-10))
        expectEqual(try require(await restarted.today(now: now, calendar: calendar).tool(.claude)).tokens.output, 13)
        try box.write(box.claude, "p/other.jsonl", rewritten, modified: now)
        expectEqual(try require(await restarted.today(now: now, calendar: calendar).tool(.claude)).tokens.output, 14)
    }

    func testCompressedNeverReopened() async throws {
        let box = try Sandbox()
        // No newline after the last line: a finished file still counts it.
        let text = codexMeta(0, id: "done") + codexTurn(1) + codexCount(10, last: (100, 0, 10), total: (100, 0, 10))
        let url = box.codex.appendingPathComponent("2027/01/14/rollout-done.jsonl.zst")
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try zstd(text + codexCount(20, last: (5, 0, 1), total: (105, 0, 11)).trimmingCharacters(in: .newlines)).write(to: url)
        try FileManager.default.setAttributes([.modificationDate: now], ofItemAtPath: url.path)
        let history = box.history(prices)
        expectEqual(try require(await history.today(now: now, calendar: calendar).tool(.codex)).tokens.output, 11)
        expectEqual(await history.openedFiles().map { URL(fileURLWithPath: $0).resolvingSymlinksInPath() }, [url.resolvingSymlinksInPath()])
        // Unreadable from now on: size and time are unchanged, so the cached totals are used.
        try FileManager.default.setAttributes([.posixPermissions: 0], ofItemAtPath: url.path)
        expectEqual(try require(await history.today(now: now, calendar: calendar).tool(.codex)).tokens.output, 11)
        expectTrue(await history.openedFiles().isEmpty)
        let restarted = box.history(prices)
        expectEqual(try require(await restarted.today(now: now, calendar: calendar).tool(.codex)).tokens.output, 11)
        expectTrue(await restarted.openedFiles().isEmpty)
        try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: url.path)

        // A file made of two zstd frames is read to the end.
        let twoFrames = box.codex.appendingPathComponent("2027/01/15/rollout-frames.jsonl.zst")
        try FileManager.default.createDirectory(at: twoFrames.deletingLastPathComponent(), withIntermediateDirectories: true)
        try (zstd(codexMeta(0, id: "frames") + codexTurn(1)) + zstd(codexCount(10, last: (1, 0, 2), total: (1, 0, 2)))).write(to: twoFrames)
        try FileManager.default.setAttributes([.modificationDate: now], ofItemAtPath: twoFrames.path)
        expectEqual(try require(await box.history(prices, persistent: false).today(now: now, calendar: calendar).tool(.codex)).tokens.output, 13)
        // A cut-off file keeps its complete lines and is not unpacked again while it stays the same.
        let cut = box.codex.appendingPathComponent("2027/01/15/rollout-cut.jsonl.zst")
        let whole = try zstd(codexMeta(0, id: "cut") + codexTurn(1) + codexCount(10, last: (1, 0, 4), total: (1, 0, 4)) + noise(400_000) + "\n")
        try whole.prefix(whole.count - 8).write(to: cut)
        try FileManager.default.setAttributes([.modificationDate: now], ofItemAtPath: cut.path)
        let cutHistory = box.history(prices, persistent: false)
        expectEqual(try require(await cutHistory.today(now: now, calendar: calendar).tool(.codex)).tokens.output, 17)
        _ = await cutHistory.today(now: now, calendar: calendar)
        expectTrue(await cutHistory.openedFiles().isEmpty)
    }

    func testTodayWindow() async throws {
        let box = try Sandbox()
        // A file written yesterday is never opened.
        let old = try box.write(box.claude, "p/old.jsonl", claudeLine(-7200, id: "old", request: "old"), modified: now.addingTimeInterval(-86_400))
        // A file still written today holds yesterday's and today's messages; only today's count.
        try box.write(box.claude, "p/both.jsonl", claudeLine(-60, id: "y", request: "y", output: 100) + claudeLine(60, id: "t", request: "t", output: 1), modified: now)
        let history = box.history(prices)
        let claude = try require(await history.today(now: now, calendar: calendar).tool(.claude))
        expectEqual(claude.tokens.output, 1)
        expectFalse(await history.openedFiles().contains(old.path))
    }

    func testPeriods() async throws {
        let box = try Sandbox()
        let threeDays = -259_200, sixDays = -518_340, fortyDays = -3_456_000
        try box.write(box.claude, "p/today.jsonl", claudeLine(60, id: "t", request: "t", output: 1), modified: now)
        try box.write(box.claude, "p/three-days.jsonl", claudeLine(threeDays, id: "w", request: "w", output: 10), modified: ago(3))
        // Six days before midnight is inside the 7 days; seven is not.
        try box.write(box.claude, "p/six-days.jsonl", claudeLine(sixDays, id: "s", request: "s", output: 20), modified: ago(6))
        try box.write(box.claude, "p/old.jsonl", claudeLine(fortyDays, id: "o", request: "o", output: 100), modified: ago(40))
        let history = box.history(prices)
        let weekStart = Date(timeIntervalSince1970: 1_799_452_800)
        expectEqual(UsagePeriod.week.start(now: now, calendar: calendar), weekStart)
        expectEqual(try require(await history.report(.today, now: now, calendar: calendar).tool(.claude)).tokens.output, 1)
        expectEqual(try require(await history.report(.week, now: now, calendar: calendar).tool(.claude)).tokens.output, 31)
        let all = try require(await history.report(.ninetyDays, now: now, calendar: calendar).tool(.claude))
        expectEqual(all.tokens.output, 131)
        let firstUse = Date(timeIntervalSince1970: 1_796_515_200)
        expectEqual(all.firstUse, firstUse)
        expectEqual(UsageSummary(report: await history.report(.ninetyDays, now: now, calendar: calendar)).firstUse, all.firstUse)
        // Switching back and forth opens nothing: files outside a period stay in the cache.
        for period in [UsagePeriod.today, .ninetyDays, .week, .ninetyDays] {
            _ = await history.report(period, now: now, calendar: calendar)
            expectTrue(await history.openedFiles().isEmpty)
        }
        let restarted = box.history(prices)
        expectEqual(try require(await restarted.report(.ninetyDays, now: now, calendar: calendar).tool(.claude)).tokens.output, 131)
        expectTrue(await restarted.openedFiles().isEmpty)
    }

    func testOldCountsAreDropped() async throws {
        let box = try Sandbox()
        let archiveURL = box.cacheURL.deletingLastPathComponent().appendingPathComponent("usage-history-archive.json")
        // A log from 100 days ago is outside every period and never opened.
        let ancientLine = claudeLine(-8_640_000, id: "x", request: "x", output: 1000)
        try box.write(box.claude, "p/ancient.jsonl", ancientLine, modified: ago(100))
        try box.write(box.claude, "p/live.jsonl", claudeLine(60, id: "l", request: "l", output: 1), modified: now)
        let history = box.history(prices)
        expectEqual(try require(await history.report(.ninetyDays, now: now, calendar: calendar).tool(.claude)).tokens.output, 1)
        expectFalse(await history.openedFiles().contains { $0.hasSuffix("ancient.jsonl") })
        // 91 days later the live log is too old: its counts leave memory and both saved files.
        let later = ago(-91)
        let nextLine = claudeLine(7_862_460, id: "n", request: "n", output: 2)
        try box.write(box.claude, "p/next.jsonl", nextLine, modified: later)
        expectEqual(try require(await history.report(.ninetyDays, now: later, calendar: calendar).tool(.claude)).tokens.output, 2)
        let recent = try require(try? String(contentsOf: box.cacheURL, encoding: .utf8))
        let archive = (try? String(contentsOf: archiveURL, encoding: .utf8)) ?? ""
        expectFalse(recent.contains("live.jsonl") || archive.contains("live.jsonl"))
        expectFalse(recent.contains("ancient.jsonl") || archive.contains("ancient.jsonl"))
    }

    func testDeletedLogsKeepCounting() async throws {
        let box = try Sandbox()
        let oldLine = claudeLine(-3_456_000, id: "o", request: "o", output: 100)
        let old = try box.write(box.claude, "p/old.jsonl", oldLine, modified: ago(40))
        try box.write(box.claude, "p/today.jsonl", claudeLine(60, id: "t", request: "t", output: 1), modified: now)
        expectEqual(try require(await box.history(prices).report(.ninetyDays, now: now, calendar: calendar).tool(.claude)).tokens.output, 101)
        // Claude Code deletes old logs; what was read stays, also after a restart.
        try FileManager.default.removeItem(at: old)
        let history = box.history(prices)
        expectEqual(try require(await history.report(.ninetyDays, now: now, calendar: calendar).tool(.claude)).tokens.output, 101)
        expectEqual(try require(await history.report(.today, now: now, calendar: calendar).tool(.claude)).tokens.output, 1)
        expectEqual(try require(await box.history(prices).report(.ninetyDays, now: now, calendar: calendar).tool(.claude)).tokens.output, 101)
    }

    func testArchiveFile() async throws {
        let box = try Sandbox()
        let archiveURL = box.cacheURL.deletingLastPathComponent().appendingPathComponent("usage-history-archive.json")
        let oldLine = claudeLine(-3_456_000, id: "o", request: "o", output: 100)
        let old = try box.write(box.claude, "p/old.jsonl", oldLine, modified: ago(40))
        let live = try box.write(box.claude, "p/live.jsonl", claudeLine(60, id: "a", request: "a", output: 1), modified: now.addingTimeInterval(-60))
        let history = box.history(prices)
        _ = await history.report(.ninetyDays, now: now, calendar: calendar)
        let archive = try require(try? String(contentsOf: archiveURL, encoding: .utf8))
        let recent = try require(try? String(contentsOf: box.cacheURL, encoding: .utf8))
        expectTrue(archive.contains(old.lastPathComponent) && !archive.contains(live.lastPathComponent))
        expectTrue(recent.contains(live.lastPathComponent) && !recent.contains(old.lastPathComponent))
        // A growing live log rewrites the small file only.
        try FileManager.default.setAttributes([.modificationDate: Date(timeIntervalSince1970: 1_000_000)], ofItemAtPath: archiveURL.path)
        try box.append(live, claudeLine(120, id: "b", request: "b", output: 2), modified: now)
        _ = await history.report(.ninetyDays, now: now, calendar: calendar)
        let archiveDate = try FileManager.default.attributesOfItem(atPath: archiveURL.path)[.modificationDate] as? Date
        expectEqual(archiveDate, Date(timeIntervalSince1970: 1_000_000))
        expectFalse(try require(try? String(contentsOf: box.cacheURL, encoding: .utf8)) == recent)
        // A restart reads both files.
        let restarted = box.history(prices)
        expectEqual(try require(await restarted.report(.ninetyDays, now: now, calendar: calendar).tool(.claude)).tokens.output, 103)
        expectTrue(await restarted.openedFiles().isEmpty)
    }

    func testBigReadIsSaved() async throws {
        let box = try Sandbox()
        for index in 0..<25 {
            let seconds = index - 3_456_000
            let line = claudeLine(seconds, id: "o\(index)", request: "o\(index)", output: 1)
            try box.write(box.claude, "p/old-\(index).jsonl", line, modified: ago(40))
        }
        try box.write(box.claude, "p/today.jsonl", claudeLine(60, id: "t", request: "t", output: 1), modified: now)
        // Today saves first, so the throttle is running when All time reads the old logs.
        let history = box.history(prices, saveInterval: 300)
        _ = await history.report(.today, now: now, calendar: calendar)
        _ = await history.report(.ninetyDays, now: now, calendar: calendar)
        let restarted = box.history(prices, saveInterval: 300)
        expectEqual(try require(await restarted.report(.ninetyDays, now: now, calendar: calendar).tool(.claude)).tokens.output, 26)
        expectTrue(await restarted.openedFiles().isEmpty)
    }

    func testTodayLeavesArchiveOnDisk() async throws {
        let box = try Sandbox()
        let archiveURL = box.cacheURL.deletingLastPathComponent().appendingPathComponent("usage-history-archive.json")
        let oldLine = claudeLine(-3_456_000, id: "o", request: "o", output: 100)
        try box.write(box.claude, "p/old.jsonl", oldLine, modified: ago(40))
        _ = await box.history(prices).report(.ninetyDays, now: now, calendar: calendar)
        // Today only, from a new launch: a live log is read today.
        try box.write(box.claude, "p/live.jsonl", claudeLine(60, id: "a", request: "a", output: 1), modified: now)
        let history = box.history(prices)
        _ = await history.report(.today, now: now, calendar: calendar)
        // Two days later a new log arrives. The live log is old now: it moves to the archive file,
        // which keeps what the all-time read saved.
        let later = ago(-2)
        let newLine = claudeLine(172_860, id: "n", request: "n", output: 2)
        try box.write(box.claude, "p/new.jsonl", newLine, modified: later)
        _ = await history.report(.today, now: later, calendar: calendar)
        let archive = try require(try? String(contentsOf: archiveURL, encoding: .utf8))
        let recent = try require(try? String(contentsOf: box.cacheURL, encoding: .utf8))
        expectTrue(archive.contains("old.jsonl") && archive.contains("live.jsonl"))
        expectFalse(recent.contains("live.jsonl") || recent.contains("old.jsonl"))
        // 7 days and All time read the archive, and open no log.
        expectEqual(try require(await history.report(.week, now: later, calendar: calendar).tool(.claude)).tokens.output, 3)
        expectTrue(await history.openedFiles().isEmpty)
        expectEqual(try require(await history.report(.ninetyDays, now: later, calendar: calendar).tool(.claude)).tokens.output, 103)
        expectTrue(await history.openedFiles().isEmpty)
    }

    func testArchivedCodexChats() async throws {
        let box = try Sandbox()
        let meta = codexMeta(-864_000, id: "chat")
        let turn = codexTurn(-863_999)
        let count = codexCount(-863_990, last: (100, 0, 7), total: (100, 0, 7))
        let text = meta + turn + count
        let live = try box.write(box.codex, "2027/01/05/rollout-chat.jsonl", text, modified: ago(10))
        // A chat archived before the app ever saw it.
        let other = box.codexArchived.appendingPathComponent("rollout-other.jsonl.zst")
        try FileManager.default.createDirectory(at: box.codexArchived, withIntermediateDirectories: true)
        let otherMeta = codexMeta(-1_728_000, id: "other")
        let otherTurn = codexTurn(-1_727_999)
        let otherCount = codexCount(-1_727_990, last: (50, 0, 3), total: (50, 0, 3))
        try zstd(otherMeta + otherTurn + otherCount).write(to: other)
        try FileManager.default.setAttributes([.modificationDate: ago(20)], ofItemAtPath: other.path)
        let history = box.history(prices)
        expectEqual(try require(await history.report(.ninetyDays, now: now, calendar: calendar).tool(.codex)).tokens.output, 10)
        // Archiving moves the chat's log and compresses it: it still counts once.
        let moved = box.codexArchived.appendingPathComponent("rollout-chat.jsonl.zst")
        try zstd(text).write(to: moved)
        try FileManager.default.setAttributes([.modificationDate: ago(10)], ofItemAtPath: moved.path)
        try FileManager.default.removeItem(at: live)
        expectEqual(try require(await history.report(.ninetyDays, now: now, calendar: calendar).tool(.codex)).tokens.output, 10)
        expectEqual(try require(await box.history(prices, persistent: false).report(.ninetyDays, now: now, calendar: calendar).tool(.codex)).tokens.output, 10)
    }

    func testStandardLocations() {
        let home = URL(fileURLWithPath: "/tmp/home")
        let standard = UsageHistory.Locations.standard(environment: [:], home: home)
        expectEqual(standard.claudeProjects.path, "/tmp/home/.claude/projects")
        expectEqual(standard.codexSessions.path, "/tmp/home/.codex/sessions")
        expectEqual(standard.codexArchived?.path, "/tmp/home/.codex/archived_sessions")
        let custom = UsageHistory.Locations.standard(environment: ["CODEX_HOME": "~/work/codex"], home: home)
        expectEqual(custom.codexArchived?.path, "/tmp/home/work/codex/archived_sessions")
    }

    func testResumeAfterLongLine() async throws {
        let box = try Sandbox()
        // A 1.5 MB line crosses the 1 MB read chunk; a restart of Codex's counters follows it.
        let long = "{\"type\":\"response_item\",\"payload\":{\"text\":\"\(noise(1_500_000))\"}}\n"
        let start = codexMeta(0, id: "long") + codexTurn(1) + long
            + codexCount(10, last: (10, 0, 1), total: (10, 0, 1)) + codexCount(20, last: (5, 0, 1), total: (15, 0, 2))
            + codexCount(30, last: (4, 0, 1), total: (4, 0, 1)) + codexCount(40, last: (3, 0, 1), total: (7, 0, 2))
        let url = try box.write(box.codex, "2027/01/15/rollout-long.jsonl", start, modified: now.addingTimeInterval(-60))
        expectEqual(try require(await box.history(prices).today(now: now, calendar: calendar).tool(.codex)).tokens.output, 4)
        // Each refresh is a new reader on the saved cache, as after an app restart.
        for step in 1...3 {
            try box.append(url, codexCount(40 + step * 10, last: (2, 0, 1), total: (7 + 2 * step, 0, 2 + step)), modified: now.addingTimeInterval(Double(step - 3)))
            let resumed = try require(await box.history(prices).today(now: now, calendar: calendar).tool(.codex))
            let fresh = try require(await box.history(prices, persistent: false).today(now: now, calendar: calendar).tool(.codex))
            expectEqual(resumed.tokens.output, 4 + step)
            expectEqual(resumed.tokens, fresh.tokens)
            expectEqual(resumed.models.first?.requests, 4 + step)
        }
    }

    func testCompressedExactBufferSize() async throws {
        let box = try Sandbox()
        // The unpacked text is exactly two of zstd's 131,072-byte output buffers, and its last line has no newline.
        let head = codexMeta(0, id: "exact") + codexTurn(1) + codexCount(10, last: (1, 0, 1), total: (1, 0, 1))
        let last = codexCount(20, last: (1, 0, 2), total: (2, 0, 3)).trimmingCharacters(in: .newlines)
        let fillerFrame = "{\"type\":\"response_item\",\"payload\":{\"text\":\"\"}}\n"
        let padding = 262_144 - head.utf8.count - last.utf8.count - fillerFrame.utf8.count
        let filler = "{\"type\":\"response_item\",\"payload\":{\"text\":\"\(noise(padding))\"}}\n"
        let text = head + filler + last
        expectEqual(text.utf8.count, 262_144)
        let url = box.codex.appendingPathComponent("2027/01/15/rollout-exact.jsonl.zst")
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try zstd(text).write(to: url)
        try FileManager.default.setAttributes([.modificationDate: now], ofItemAtPath: url.path)
        expectEqual(try require(await box.history(prices, persistent: false).today(now: now, calendar: calendar).tool(.codex)).tokens.output, 3)
    }
}
