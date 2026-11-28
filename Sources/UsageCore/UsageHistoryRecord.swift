import Foundation

public struct UsageHistoryError: LocalizedError {
    public let message: String
    public init(_ message: String) { self.message = message }
    public var errorDescription: String? { message }
}

/// One billed model request read from a local log. Ported from t3code's `UsageRecord` (MIT).
struct UsageRecord: Codable, Equatable, Sendable {
    var tool: ProviderID
    var timestampMs: Int64
    var model: String
    var sessionId: String
    /// Input tokens that were neither read from nor written to the cache.
    var input: Int
    var cachedInput: Int
    var cacheWrite: Int
    /// The part of `cacheWrite` kept for 1 hour, billed at its own rate.
    var cacheWrite1h: Int
    /// Includes reasoning tokens.
    var output: Int
    var reasoning: Int
    var speed: UsageSpeed
    /// Copies of one billed request share this key and count once.
    var key: String?

    enum CodingKeys: String, CodingKey {
        case tool = "p", timestampMs = "t", model = "m", sessionId = "s", input = "i", cachedInput = "cr"
        case cacheWrite = "cw", cacheWrite1h = "cw1", output = "o", reasoning = "r", speed = "sp", key = "k"
    }

    var promptTokens: Int { input + cachedInput + cacheWrite }

    /// Partial copies of one request: keep each count's maximum, and the first copy's time, model, session and speed.
    func merged(with copy: UsageRecord) -> UsageRecord {
        var result = self
        result.input = max(input, copy.input)
        result.cachedInput = max(cachedInput, copy.cachedInput)
        result.cacheWrite = max(cacheWrite, copy.cacheWrite)
        result.cacheWrite1h = max(cacheWrite1h, copy.cacheWrite1h)
        result.output = max(output, copy.output)
        result.reasoning = max(reasoning, copy.reasoning)
        return result
    }

    /// Dollars at API prices, or nil when the table has no price for this model.
    func cost(_ prices: ModelPrices) -> Double? {
        guard let rate = prices.rate(for: model) else { return nil }
        let rates = rate.rates(speed: speed, promptTokens: promptTokens)
        let oneHour = min(cacheWrite1h, cacheWrite)
        return Double(input) * rates.input
            + Double(cachedInput) * rates.cacheRead
            + Double(cacheWrite - oneHour) * rates.cacheWrite + Double(oneHour) * rates.cacheWrite1h
            + Double(output) * rates.output
    }
}

/// Small helpers for reading `JSONSerialization` output the way t3code reads parsed JSON.
enum LogJSON {
    typealias Object = [String: Any]

    static func object(_ line: Data) -> Object? {
        (try? JSONSerialization.jsonObject(with: line)) as? Object
    }

    /// A JSON number, never a boolean (`JSONSerialization` returns both as NSNumber).
    static func number(_ value: Any?) -> Double? {
        guard let number = value as? NSNumber, CFGetTypeID(number) != CFBooleanGetTypeID() else { return nil }
        let double = number.doubleValue
        return double.isFinite ? double : nil
    }

    /// A positive count, cut to a whole number; anything else is 0.
    static func tokenCount(_ value: Any?) -> Int {
        guard let double = number(value), double > 0, double < 9e15 else { return 0 }
        return Int(double)
    }

    /// A whole number of at least 0, or nil.
    static func wholeCount(_ value: Any?) -> Int? {
        guard let double = number(value), double >= 0, double < 9e15, double.rounded(.towardZero) == double else { return nil }
        return Int(double)
    }

    static func string(_ value: Any?) -> String? { value as? String }

    private static let fractional: ISO8601DateFormatter = {
        let formatter = ISO8601DateFormatter()
        formatter.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        return formatter
    }()
    private static let whole = ISO8601DateFormatter()
    private static let lock = NSLock()

    /// Milliseconds since 1970 for an ISO 8601 time such as `2026-11-27T09:15:02.123Z`.
    static func timestampMs(_ value: Any?) -> Int64? {
        guard let text = value as? String else { return nil }
        if let fast = fastTimestampMs(text) { return fast }
        lock.lock(); defer { lock.unlock() }
        guard let date = fractional.date(from: text) ?? whole.date(from: text) else { return nil }
        return Int64((date.timeIntervalSince1970 * 1000).rounded(.down))
    }

    /// Parses `YYYY-MM-DDTHH:MM:SS[.fraction](Z|±HH:MM)` without a formatter, which is slow for millions of lines.
    static func fastTimestampMs(_ text: String) -> Int64? {
        let bytes = Array(text.utf8)
        guard bytes.count >= 20 else { return nil }
        func digits(_ start: Int, _ count: Int) -> Int? {
            var value = 0
            for index in start..<(start + count) {
                guard index < bytes.count, bytes[index] >= 48, bytes[index] <= 57 else { return nil }
                value = value * 10 + Int(bytes[index] - 48)
            }
            return value
        }
        guard let year = digits(0, 4), bytes[4] == 45, let month = digits(5, 2), bytes[7] == 45, let day = digits(8, 2),
              bytes[10] == 84 || bytes[10] == 116, let hour = digits(11, 2), bytes[13] == 58, let minute = digits(14, 2),
              bytes[16] == 58, let second = digits(17, 2),
              (1...12).contains(month), (1...31).contains(day), hour < 24, minute < 60, second < 61 else { return nil }
        var index = 19
        var millis = 0
        if index < bytes.count, bytes[index] == 46 {
            index += 1
            var places = 0
            while index < bytes.count, bytes[index] >= 48, bytes[index] <= 57 {
                if places < 3 { millis = millis * 10 + Int(bytes[index] - 48) }
                places += 1
                index += 1
            }
            guard places > 0 else { return nil }
            if places < 3 { for _ in places..<3 { millis *= 10 } }
        }
        guard index < bytes.count else { return nil }
        var offsetSeconds = 0
        switch bytes[index] {
        case 90, 122: index += 1
        case 43, 45:
            guard let offsetHour = digits(index + 1, 2), index + 3 < bytes.count, bytes[index + 3] == 58,
                  let offsetMinute = digits(index + 4, 2) else { return nil }
            offsetSeconds = (offsetHour * 3600 + offsetMinute * 60) * (bytes[index] == 45 ? -1 : 1)
            index += 6
        default: return nil
        }
        guard index == bytes.count else { return nil }
        // Days from 1970-01-01 to the civil date (Howard Hinnant's algorithm).
        let shiftedYear = month <= 2 ? year - 1 : year
        let era = (shiftedYear >= 0 ? shiftedYear : shiftedYear - 399) / 400
        let yearOfEra = shiftedYear - era * 400
        let dayOfYear = (153 * (month + (month > 2 ? -3 : 9)) + 2) / 5 + day - 1
        let dayOfEra = yearOfEra * 365 + yearOfEra / 4 - yearOfEra / 100 + dayOfYear
        let days = era * 146_097 + dayOfEra - 719_468
        let seconds = Int64(days) * 86_400 + Int64(hour * 3600 + minute * 60 + second) - Int64(offsetSeconds)
        return seconds * 1000 + Int64(millis)
    }
}

/// Claude Code transcripts (`~/.claude/projects/**/*.jsonl`). Ported from t3code's claudeUsage.ts (MIT).
enum ClaudeUsageLog {
    /// Claude Code uses this model name for local placeholders that never reached the API.
    static let syntheticModel = "<synthetic>"
    /// Only lines containing this text can hold usage; others skip JSON parsing.
    static let markers = [Data("\"usage\"".utf8)]

    /// Claude Code repeats a message's key for each content block, and a block can move from stream start
    /// to final usage, so callers count each key once with the maximum of each count.
    static func records(_ record: LogJSON.Object) -> [UsageRecord] {
        guard record["type"] as? String == "assistant",
              let message = record["message"] as? LogJSON.Object,
              let usage = message["usage"] as? LogJSON.Object,
              let timestampMs = LogJSON.timestampMs(record["timestamp"]),
              let model = message["model"] as? String, !model.isEmpty, model != syntheticModel else { return [] }
        let messageId = message["id"] as? String
        let requestId = record["requestId"] as? String
        let key = messageId == nil && requestId == nil ? nil : "\(messageId ?? ""):\(requestId ?? "")"
        let speed: UsageSpeed = usage["speed"] as? String == "fast" ? .fast : .standard
        let sessionId = record["sessionId"] as? String ?? ""

        func make(_ fields: LogJSON.Object, model: String, key: String?) -> UsageRecord {
            let split = fields["cache_creation"] as? LogJSON.Object
            return UsageRecord(
                tool: .claude, timestampMs: timestampMs, model: model, sessionId: sessionId,
                input: LogJSON.tokenCount(fields["input_tokens"]),
                cachedInput: LogJSON.tokenCount(fields["cache_read_input_tokens"]),
                cacheWrite: LogJSON.tokenCount(fields["cache_creation_input_tokens"]),
                cacheWrite1h: LogJSON.tokenCount(split?["ephemeral_1h_input_tokens"]),
                // Anthropic folds thinking into output and does not report it apart.
                output: LogJSON.tokenCount(fields["output_tokens"]), reasoning: 0,
                speed: speed, key: key
            )
        }

        // Top-level usage is the main model's alone. Advisor calls run on another model at its own prices
        // and appear only in `iterations`, so each one is its own record under that model.
        var records = [make(usage, model: model, key: key)]
        for (index, item) in ((usage["iterations"] as? [Any]) ?? []).enumerated() {
            guard let advisor = item as? LogJSON.Object, advisor["type"] as? String == "advisor_message",
                  let advisorModel = advisor["model"] as? String, !advisorModel.isEmpty, advisorModel != syntheticModel else { continue }
            records.append(make(advisor, model: advisorModel, key: key.map { "\($0):advisor:\(index)" }))
        }
        return records
    }
}
