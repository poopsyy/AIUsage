import Foundation

/// One Codex usage counter block (`last_token_usage`, `total_token_usage` or a request's `usage`).
struct CodexTokenUsage: Codable, Equatable, Sendable {
    var input: Int
    var cached: Int
    var cacheWrite: Int
    var output: Int
    var reasoning: Int
    var total: Int

    static let fields: [WritableKeyPath<CodexTokenUsage, Int>] = [\.input, \.cached, \.cacheWrite, \.output, \.reasoning, \.total]
    static let zero = CodexTokenUsage(input: 0, cached: 0, cacheWrite: 0, output: 0, reasoning: 0, total: 0)

    /// Codex counts cached and cache-write tokens inside `input`, and reasoning inside `output`.
    var isValid: Bool {
        Self.fields.allSatisfy { self[keyPath: $0] >= 0 }
            && cached + cacheWrite <= input && reasoning <= output && total >= input + output
    }

    static func read(_ value: Any?) -> CodexTokenUsage? {
        guard let raw = value as? LogJSON.Object,
              let input = LogJSON.wholeCount(raw["input_tokens"]), let output = LogJSON.wholeCount(raw["output_tokens"]) else { return nil }
        func optional(_ key: String, _ fallback: Int) -> Int? {
            raw.keys.contains(key) ? LogJSON.wholeCount(raw[key]) : fallback
        }
        guard let cached = optional("cached_input_tokens", 0), let cacheWrite = optional("cache_write_input_tokens", 0),
              let reasoning = optional("reasoning_output_tokens", 0), let total = optional("total_tokens", input + output) else { return nil }
        return CodexTokenUsage(input: input, cached: cached, cacheWrite: cacheWrite, output: output, reasoning: reasoning, total: total).validated
    }

    var validated: CodexTokenUsage? { isValid ? self : nil }

    func combined(with other: CodexTokenUsage, _ operation: (Int, Int) -> Int) -> CodexTokenUsage {
        var result = self
        for field in Self.fields { result[keyPath: field] = operation(self[keyPath: field], other[keyPath: field]) }
        return result
    }

    var hasTokens: Bool { input + output > 0 }
}

/// Codex session logs (`~/.codex/sessions/**/*.jsonl` and `.jsonl.zst`).
/// Ported from t3code's codexUsage.ts (MIT). Its malformed-line counts and its lookup of service tiers
/// in Codex's own history database are left out.
struct CodexScanState: Codable, Equatable, Sendable {
    struct Pending: Codable, Equatable, Sendable {
        var timestampMs: Int64
        var model: String
        var speed: UsageSpeed
        var usage: CodexTokenUsage
    }
    struct SequenceStart: Codable, Equatable, Sendable {
        var timestampMs: Int64
        var usage: CodexTokenUsage
    }

    /// `token_count` events carry no model or tier: the model comes from the latest `turn_context`,
    /// the tier from the latest `thread_settings_applied`.
    var model = ""
    var speed = UsageSpeed.standard
    var sessionId = ""
    var lastUsageSignature: CodexTokenUsage?
    var lastCumulativeUsage: CodexTokenUsage?
    var sequenceStart: SequenceStart?
    var latestCumulativeAtMs: Int64?
    /// `token_usage_record` usage since the last cumulative snapshot, one entry per record.
    var unreportedRequests: [Pending]?
    var requestLedgerActive = false
    var sawSessionMeta = false
    var suppressingForkCopies = false
    var forkCopyAnchorMs: Int64 = 0

    static let markers = ["\"token_count\"", "\"token_usage_record\"", "\"turn_context\"", "\"thread_settings_applied\"", "\"session_meta\""].map { Data($0.utf8) }
    /// Forks copy and restamp parent history in a burst (0 to 40 ms apart); real child usage follows a model turn.
    static let forkCopyMaxGapMs: Int64 = 1000

    mutating func records(_ record: LogJSON.Object) -> [UsageRecord] {
        guard let payload = record["payload"] as? LogJSON.Object else { return [] }
        let type = record["type"] as? String
        let payloadType = payload["type"] as? String

        if type == "session_meta" {
            // Only the first meta names this session; copied ancestor metas would misattribute later records.
            if sawSessionMeta { return [] }
            sawSessionMeta = true
            let id = (payload["id"].flatMap { $0 is NSNull ? nil : $0 }) ?? payload["session_id"]
            if let id = id as? String { sessionId = id }
            if let timestampMs = LogJSON.timestampMs(record["timestamp"]), Self.isForked(payload) {
                suppressingForkCopies = true
                forkCopyAnchorMs = timestampMs
            }
            return []
        }

        if type == "turn_context" {
            requestLedgerActive = false
            if let model = payload["model"] as? String { self.model = model }
            return []
        }

        // Request ledgers include spending that context snapshots can leave out.
        if type == "token_usage_record" {
            guard let timestampMs = LogJSON.timestampMs(record["timestamp"]),
                  let usage = CodexTokenUsage.read(payload["usage"]), !model.isEmpty else { return [] }
            // Copied history is already billed in the parent.
            if isForkCopy(timestampMs) { return [] }
            if let responseId = payload["response_id"] as? String, !responseId.isEmpty {
                let pending = unreportedRequests ?? []
                requestLedgerActive = true
                for request in pending { lastCumulativeUsage = Self.advance(lastCumulativeUsage, request.usage) }
                lastCumulativeUsage = Self.advance(lastCumulativeUsage, usage)
                dateBaseline(timestampMs)
                unreportedRequests = nil
                var keyed = usageRecord(usage, attribution(timestampMs))
                keyed.key = "codex\u{1F}\(sessionId)\u{1F}\(responseId)"
                return pending.map { usageRecord($0.usage, $0) } + [keyed]
            }
            requestLedgerActive = false
            unreportedRequests = (unreportedRequests ?? []) + [attribution(timestampMs, usage: usage)]
            return []
        }

        if payloadType == "thread_settings_applied" {
            if let settings = payload["thread_settings"] as? LogJSON.Object {
                speed = Self.speed(settings["service_tier"])
            }
            return []
        }

        guard payloadType == "token_count", let info = payload["info"] as? LogJSON.Object else { return [] }
        // Codex may send these counters again once the model or time is known.
        guard let timestampMs = LogJSON.timestampMs(record["timestamp"]), !model.isEmpty else { return [] }

        let last = CodexTokenUsage.read(info["last_token_usage"])
        let rawCumulative = info["total_token_usage"]
        let hasCumulative = rawCumulative != nil && !(rawCumulative is NSNull)
        let cumulative = hasCumulative ? CodexTokenUsage.read(rawCumulative) : nil

        if isForkCopy(timestampMs) {
            // Copied history is already billed in the parent, but sets the child's starting point.
            if let cumulative { rebase(cumulative, timestampMs) }
            else if !hasCumulative, let last, last != lastUsageSignature {
                lastCumulativeUsage = Self.advance(lastCumulativeUsage, last)
                dateBaseline(timestampMs)
            }
            lastUsageSignature = last
            return []
        }

        // Context snapshots can rewind on resume and miss compaction spending; identified requests win.
        if requestLedgerActive {
            if let cumulative { rebase(cumulative, timestampMs) }
            return []
        }

        let previous = lastCumulativeUsage
        let latestCumulativeAtMs = self.latestCumulativeAtMs
        let pending = unreportedRequests
        // A valid snapshot stays the next starting point even when its paired request is malformed.
        if let cumulative { rebase(cumulative, timestampMs) }
        guard let last, !(hasCumulative && cumulative == nil) else { return [] }

        // Counters with no input or output report context size, not a request.
        if !last.hasTokens {
            lastUsageSignature = nil
            return []
        }
        if let cumulative, let previous, cumulative == previous { return [] }
        if last.total != last.input + last.output { return [] }

        var unreported: [Pending] = []
        if let cumulative {
            // A session resumed in a new Codex process restarts its cumulative counters at this request.
            let restarted = cumulative == last
            let start = SequenceStart(timestampMs: timestampMs, usage: last)
            // Only the same event is a replay; a later request can restart with identical counters.
            if restarted && start == sequenceStart {
                lastCumulativeUsage = previous
                if latestCumulativeAtMs == nil { self.latestCumulativeAtMs = nil }
                return []
            }
            // Forks and continuations can inherit totals without a counter snapshot, and a later request can
            // continue from an earlier snapshot. Bill only the latest request, and require the unseen part to be valid.
            let lowered = previous.map { previous in CodexTokenUsage.fields.contains { cumulative[keyPath: $0] < previous[keyPath: $0] } } ?? false
            let rewound = lowered && latestCumulativeAtMs.map { timestampMs > $0 } == true
            let reconciled: Bool
            if let previous, !rewound {
                reconciled = CodexTokenUsage.fields.allSatisfy { cumulative[keyPath: $0] - previous[keyPath: $0] == last[keyPath: $0] }
            } else {
                reconciled = cumulative.combined(with: last, -).isValid
            }
            if !restarted && !reconciled {
                guard let bridged = Self.bridge(previous, cumulative, last, pending) else {
                    // A rejected snapshot from before the starting point's time is a replay, not the next starting point.
                    let replayed = latestCumulativeAtMs.map { latest in
                        timestampMs < latest || (timestampMs == latest && lowered && cumulative.hasTokens)
                    } ?? false
                    if replayed {
                        lastCumulativeUsage = previous
                        if pending != nil { unreportedRequests = pending }
                    }
                    return []
                }
                unreported = bridged
            }
            if restarted { sequenceStart = start }
        } else {
            if last == lastUsageSignature { return [] }
            // Move the expected totals forward so a later cumulative copy reads as stale.
            guard let advanced = Self.advance(previous, last) else { return [] }
            lastCumulativeUsage = advanced
            dateBaseline(timestampMs)
        }
        lastUsageSignature = last
        return unreported.map { usageRecord($0.usage, $0) } + [usageRecord(last, attribution(timestampMs))]
    }

    // MARK: Helpers

    /// Every move of the starting point dates it, so an older snapshot sent again later is never a rewind.
    private mutating func dateBaseline(_ timestampMs: Int64) {
        latestCumulativeAtMs = max(latestCumulativeAtMs ?? timestampMs, timestampMs)
    }

    /// A zeroed starting point resets the counters, so the sequence start measured against it is forgotten.
    private mutating func rebase(_ cumulative: CodexTokenUsage, _ timestampMs: Int64) {
        lastCumulativeUsage = cumulative
        dateBaseline(timestampMs)
        unreportedRequests = nil
        if !cumulative.hasTokens { sequenceStart = nil }
    }

    /// The first usage line after the copied burst ends suppression for the rest of the log.
    private mutating func isForkCopy(_ timestampMs: Int64) -> Bool {
        guard suppressingForkCopies else { return false }
        if timestampMs - forkCopyAnchorMs < Self.forkCopyMaxGapMs {
            forkCopyAnchorMs = timestampMs
            return true
        }
        suppressingForkCopies = false
        lastUsageSignature = nil
        return false
    }

    static func advance(_ previous: CodexTokenUsage?, _ last: CodexTokenUsage) -> CodexTokenUsage? {
        (previous ?? .zero).combined(with: last, +).validated
    }

    /// An interrupted turn can end before a snapshot reports its last request. Bill those requests only when
    /// the `token_usage_record`s since the previous snapshot explain the whole gap; `last` is the final one.
    static func bridge(_ previous: CodexTokenUsage?, _ cumulative: CodexTokenUsage, _ last: CodexTokenUsage, _ pending: [Pending]?) -> [Pending]? {
        guard let previous, let pending, let final = pending.last else { return nil }
        let sum = pending.reduce(CodexTokenUsage.zero) { $0.combined(with: $1.usage, +) }
        guard cumulative.combined(with: previous, -) == sum,
              let remainder = final.usage.combined(with: last, -).validated else { return nil }
        var bridged = pending
        bridged[bridged.count - 1].usage = remainder
        return bridged.filter { $0.usage.hasTokens }
    }

    private func attribution(_ timestampMs: Int64, usage: CodexTokenUsage = .zero) -> Pending {
        Pending(timestampMs: timestampMs, model: model, speed: speed, usage: usage)
    }

    private func usageRecord(_ usage: CodexTokenUsage, _ attribution: Pending) -> UsageRecord {
        UsageRecord(
            tool: .codex, timestampMs: attribution.timestampMs, model: attribution.model, sessionId: sessionId,
            input: usage.input - usage.cached - usage.cacheWrite, cachedInput: usage.cached, cacheWrite: usage.cacheWrite,
            cacheWrite1h: 0, output: usage.output, reasoning: usage.reasoning, speed: attribution.speed, key: nil
        )
    }

    /// Missing, default and standard tiers bill as standard; "fast" is another name for priority.
    static func speed(_ tier: Any?) -> UsageSpeed {
        switch tier as? String {
        case "priority", "fast": return .fast
        case "ultrafast": return .ultrafast
        default: return .standard
        }
    }

    static func isForked(_ payload: LogJSON.Object) -> Bool {
        if payload["forked_from_id"] is String { return true }
        let spawn = ((payload["source"] as? LogJSON.Object)?["subagent"] as? LogJSON.Object)?["thread_spawn"] as? LogJSON.Object
        return spawn?["parent_thread_id"] is String
    }
}
