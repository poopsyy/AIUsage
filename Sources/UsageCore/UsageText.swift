import Foundation

/// Today's usage, shaped for the popover: one total, a split by tool, the top models, and the
/// models that have no price. Built once per report, so views only read it.
public struct UsageSummary: Equatable, Sendable {
    public struct Model: Equatable, Sendable, Identifiable {
        public var id: String { "\(tool.rawValue)/\(name)" }
        public var tool: ProviderID
        /// The model name exactly as the log wrote it.
        public var name: String
        public var tokens: Int
        /// Nil when the price table doesn't list the model.
        public var cost: Double?
        public init(tool: ProviderID, name: String, tokens: Int, cost: Double?) {
            self.tool = tool; self.name = name; self.tokens = tokens; self.cost = cost
        }
    }

    /// Whether Claude Code or Codex logs exist on this Mac at all.
    public var logsFound: Bool
    public var tokens: Int
    public var sessions: Int
    /// Sum over priced models only.
    public var cost: Double
    /// Priced cost per tool, for the split bar. Tools with no priced usage are left out.
    public var costByTool: [ProviderID: Double]
    /// Up to five models: most expensive first, then models with no price by tokens.
    public var topModels: [Model]
    /// Every model with usage but no price, most tokens first.
    public var unpriced: [Model]
    /// Models after the top five, shown together as one "Other" row so the rows add up to the total.
    public var others: [Model]
    public var othersTokens: Int { others.reduce(0) { $0 + $1.tokens } }
    /// Nil when none of them has a price.
    public var othersCost: Double? { others.allSatisfy { $0.cost == nil } ? nil : others.compactMap(\.cost).reduce(0, +) }
    /// The earliest request counted, or nil when there is none.
    public var firstUse: Date?

    public init(logsFound: Bool, sessions: Int, models: [Model], firstUse: Date? = nil) {
        self.firstUse = firstUse
        let used = models.filter { $0.tokens > 0 || ($0.cost ?? 0) > 0 }
        let sorted = used.sorted { a, b in
            switch (a.cost, b.cost) {
            case let (x?, y?) where x != y: return x > y
            case (.some, nil): return true
            case (nil, .some): return false
            default: return a.tokens != b.tokens ? a.tokens > b.tokens : a.id < b.id
            }
        }
        self.logsFound = logsFound
        self.sessions = sessions
        tokens = used.reduce(0) { $0 + $1.tokens }
        cost = used.compactMap(\.cost).reduce(0, +)
        var byTool: [ProviderID: Double] = [:]
        for model in used { if let cost = model.cost, cost > 0 { byTool[model.tool, default: 0] += cost } }
        costByTool = byTool
        topModels = Array(sorted.prefix(5))
        others = Array(sorted.dropFirst(5))
        unpriced = sorted.filter { $0.cost == nil }
    }

    public init(report: UsageHistoryReport) {
        let models = report.tools.flatMap { tool in
            tool.models.map { Model(tool: $0.tool, name: $0.model, tokens: $0.tokens.total, cost: $0.cost) }
        }
        self.init(logsFound: report.tools.contains(where: \.logsFound),
                  sessions: report.tools.reduce(0) { $0 + $1.sessions }, models: models,
                  firstUse: report.tools.compactMap(\.firstUse).min())
    }
}

/// Plain-word labels for the popover. Kept here, apart from the views, so they can be tested.
public enum UsageText {
    /// "5-hour", "Weekly", "Fable weekly", "Monthly". Works from the window id and the title the server sent.
    public static func windowLabel(_ window: UsageWindow) -> String {
        if window.id == "five_hour" { return "5-hour" }
        if window.id == "seven_day" { return "Weekly" }
        let weeklyPrefix = "Weekly · "
        if window.title.hasPrefix(weeklyPrefix) { return "\(window.title.dropFirst(weeklyPrefix.count)) weekly" }
        // Codex: "5 hours" and "Pro · 5 hours" read as "5-hour".
        if let range = window.title.range(of: #"\b(\d+) hours?$"#, options: .regularExpression) {
            let hours = window.title[range].split(separator: " ")[0]
            return window.title.replacingCharacters(in: range, with: "\(hours)-hour")
        }
        return window.title
    }

    /// Percent used, rounded up so a nearly full limit never reads lower than it is. "64%".
    public static func percent(_ used: Double) -> String {
        guard used.isFinite else { return "–" }
        return "\(Int(min(100, max(0, used)).rounded(.up)))%"
    }

    /// When a limit resets: "resets in 1 h 50 min" for the next few hours, then "resets Sat 1:00", then "resets Dec 16".
    public static func reset(_ date: Date?, now: Date, locale: Locale = .current, timeZone: TimeZone = .current) -> String {
        guard let date else { return "" }
        let seconds = Int(date.timeIntervalSince(now))
        if seconds <= 0 { return "just reset" }
        if seconds < 5 * 3600 {
            let hours = seconds / 3600, minutes = max(1, (seconds % 3600) / 60)
            return hours > 0 ? "resets in \(hours) h \(minutes) min" : "resets in \(minutes) min"
        }
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = timeZone
        if calendar.isDate(date, inSameDayAs: now) { return "resets \(format(date, "jmm", locale, timeZone))" }
        if seconds < 6 * 86400 { return "resets \(format(date, "EEEjmm", locale, timeZone))" }
        return "resets \(format(date, "MMMd", locale, timeZone))"
    }

    /// "Updated just now", "Updated 4 min ago", "Updated 2 h ago".
    public static func updated(_ date: Date, now: Date) -> String {
        let seconds = max(0, Int(now.timeIntervalSince(date)))
        if seconds < 60 { return "Updated just now" }
        if seconds < 3600 { return "Updated \(seconds / 60) min ago" }
        if seconds < 86400 { return "Updated \(seconds / 3600) h ago" }
        let days = seconds / 86400
        return days == 1 ? "Updated yesterday" : "Updated \(days) days ago"
    }

    /// "16:20" today, "yesterday 18:40", or "Nov 25 18:40".
    public static func readingTime(_ date: Date, now: Date, locale: Locale = .current, timeZone: TimeZone = .current) -> String {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = timeZone
        let time = format(date, "jmm", locale, timeZone)
        if calendar.isDate(date, inSameDayAs: now) { return time }
        if let yesterday = calendar.date(byAdding: .day, value: -1, to: now), calendar.isDate(date, inSameDayAs: yesterday) {
            return "yesterday \(time)"
        }
        return format(date, "MMMdjmm", locale, timeZone)
    }

    /// "Last reading 12% 5-hour · 34% weekly · yesterday 18:40".
    public static func lastReading(_ snapshot: UsageSnapshot, now: Date, locale: Locale = .current, timeZone: TimeZone = .current) -> String? {
        let parts = snapshot.windows.prefix(2).map { "\(percent($0.usedPercent)) \(lowercasedLabel($0))" }
        guard !parts.isEmpty else { return nil }
        return "Last reading \(parts.joined(separator: " · ")) · \(readingTime(snapshot.observedAt, now: now, locale: locale, timeZone: timeZone))"
    }

    private static func lowercasedLabel(_ window: UsageWindow) -> String {
        let label = windowLabel(window)
        // "Weekly" and "Monthly" read better inside a sentence; model names keep their capital.
        return ["Weekly", "Monthly"].contains(label) ? label.lowercased() : label
    }

    /// "Max", "Plus", "Team". Plan names come from the server; this only tidies their case.
    public static func plan(_ raw: String?) -> String? {
        guard let raw = raw?.trimmingCharacters(in: .whitespacesAndNewlines), !raw.isEmpty else { return nil }
        let words = raw.replacingOccurrences(of: "_", with: " ").split(separator: " ")
        return words.map { $0.prefix(1).uppercased() + $0.dropFirst() }.joined(separator: " ")
    }

    /// "1 free full reset" and "use by Dec 16". Nil when none are left, or when the soonest one has run out
    /// (an old reading can still list it).
    public static func freeResets(_ resets: FreeResets?, now: Date, locale: Locale = .current, timeZone: TimeZone = .current) -> (count: String, deadline: String?)? {
        guard let resets, resets.availableCount > 0 else { return nil }
        if let deadline = resets.nextExpiresAt, deadline <= now { return nil }
        let kinds = Set(resets.resets.compactMap(\.kind))
        var kindWord = ""
        if kinds.count == 1, let kind = kinds.first {
            switch kind {
            case "full": kindWord = "full "
            case "session": kindWord = "5-hour "
            case "weekly": kindWord = "weekly "
            default: break
            }
        }
        let count = "\(resets.availableCount) free \(kindWord)reset\(resets.availableCount == 1 ? "" : "s")"
        return (count, resets.nextExpiresAt.map { "use by \(format($0, "MMMd", locale, timeZone))" })
    }

    /// "$10", "$10.50". Whole amounts drop the cents. US dollars always read "$", to match today's cost.
    public static func money(_ amount: Double, currency: String?, locale: Locale = .current) -> String {
        let code = (currency ?? "USD").uppercased()
        let whole = amount == amount.rounded()
        let style = code == "USD" ? Locale(identifier: "en_US") : locale
        return amount.formatted(.currency(code: code).locale(style).precision(.fractionLength(whole ? 0 : 2)))
    }

    /// Today's total in whole dollars, or cents below $1: "$25", "$0.42", "$0".
    public static func totalCost(_ cost: Double) -> String {
        guard cost.isFinite, cost > 0 else { return "$0" }
        if cost < 1 { return modelCost(cost) }
        return "$" + grouped(Int(cost.rounded()))
    }

    /// The placeholder for a value with nothing to show: no use in the period, or no public price.
    public static let none = "–"

    /// One model's cost: "$16", "$0.42", "<$0.01", or "–" when the model has no public price.
    public static func modelCost(_ cost: Double?) -> String {
        guard let cost, cost.isFinite else { return none }
        if cost >= 1 { return "$" + grouped(Int(cost.rounded())) }
        if cost >= 0.01 { return String(format: "$%.2f", locale: Locale(identifier: "en_US_POSIX"), cost) }
        return cost > 0 ? "<$0.01" : "$0"
    }

    /// "12B", "4.1M", "380K", "950".
    public static func tokens(_ count: Int) -> String {
        let value = Double(max(0, count))
        if value >= 999_500_000 { return oneDecimal(value / 1_000_000_000) + "B" }
        if value >= 999_500 { return oneDecimal(value / 1_000_000) + "M" }
        if value >= 1_000 { return "\(Int((value / 1_000).rounded()))K" }
        return "\(Int(value))"
    }

    /// A readable model name from the log name, by rule, not by a list of models:
    /// "claude-opus-4-5-20251101" reads "Claude Opus 4.5", "gpt-5.1-codex" reads "GPT-5.1 Codex".
    public static func modelName(_ raw: String) -> String {
        var name = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        if let bracket = name.firstIndex(of: "[") { name = String(name[..<bracket]) }
        var parts = name.split(separator: "-").map(String.init)
        if let last = parts.last, last.count == 8, last.allSatisfy(\.isNumber) { parts.removeLast() }
        guard !parts.isEmpty else { return raw }
        var words: [String] = []
        var index = 0
        while index < parts.count {
            let part = parts[index]
            if part.allSatisfy(\.isNumber), part.count <= 2 {
                // Version numbers split by dashes: "4-5" is 4.5.
                var version = part
                while index + 1 < parts.count, parts[index + 1].allSatisfy(\.isNumber), parts[index + 1].count <= 2 {
                    version += "." + parts[index + 1]; index += 1
                }
                if words.last == "GPT" { words[words.count - 1] = "GPT-" + version } else { words.append(version) }
            } else if part.lowercased() == "gpt" {
                words.append("GPT")
            } else if words.last == "GPT", let first = part.first, first.isNumber {
                words[words.count - 1] = "GPT-" + part
            } else if part.allSatisfy(\.isLetter) {
                words.append(part.prefix(1).uppercased() + part.dropFirst())
            } else {
                words.append(part)
            }
            index += 1
        }
        return words.joined(separator: " ")
    }

    /// Models left out of the total because they have no public price: "Not in total: Codex Auto Review".
    public static func unpricedNote(_ models: [UsageSummary.Model]) -> String? {
        guard !models.isEmpty else { return nil }
        var list = models.prefix(3).map { modelName($0.name) }.joined(separator: ", ")
        if models.count > 3 { list += " +\(models.count - 3) more" }
        return "Not in total: \(list)"
    }

    /// "1,722". The app's text is English, so the separator doesn't follow the Mac's region.
    public static func grouped(_ value: Int) -> String {
        value.formatted(.number.grouping(.automatic).locale(Locale(identifier: "en_US")))
    }

    /// "Since 19 Dec 2025", for the 90-day total when logs start later.
    public static func since(_ date: Date, locale: Locale = .current, timeZone: TimeZone = .current) -> String {
        let formatter = DateFormatter()
        formatter.locale = locale
        formatter.timeZone = timeZone
        formatter.setLocalizedDateFormatFromTemplate("d MMM yyyy")
        return "Since " + formatter.string(from: date)
    }

    private static func oneDecimal(_ value: Double) -> String {
        value < 9.95 ? String(format: "%.1f", locale: Locale(identifier: "en_US_POSIX"), value) : "\(Int(value.rounded()))"
    }

    private static func format(_ date: Date, _ template: String, _ locale: Locale, _ timeZone: TimeZone) -> String {
        let formatter = DateFormatter()
        formatter.locale = locale
        formatter.timeZone = timeZone
        formatter.setLocalizedDateFormatFromTemplate(template)
        return formatter.string(from: date)
    }
}
