import Foundation
import UsageCore

final class UsageTextTests {
    /// Registered in Runner.swift with one line, like the other step lists.
    static var checks: [(String, () async throws -> Void)] {
        let t = UsageTextTests()
        return [
            ("Popover text: limit labels", { t.testWindowLabels() }),
            ("Popover text: reset times", { t.testResetTimes() }),
            ("Popover text: free resets and plans", { t.testFreeResetsAndPlans() }),
            ("Popover text: money and tokens", { t.testMoneyAndTokens() }),
            ("Popover text: model names", { t.testModelNames() }),
            ("Popover text: last reading", { t.testLastReading() }),
            ("Usage summary: totals, top models, no price", { t.testUsageSummary() }),
            ("Popover open and close start and stop system stats", { try await t.testPopoverOpenAndClose() })
        ]
    }

    let gb = Locale(identifier: "en_GB")
    let utc = TimeZone(identifier: "UTC")!
    // Friday 27 November 2026, 10:00 UTC.
    let now = Date(timeIntervalSince1970: 1_795_773_600)

    func testWindowLabels() {
        func label(_ id: String, _ title: String) -> String { UsageText.windowLabel(UsageWindow(id: id, title: title, usedPercent: 1, resetsAt: nil)) }
        expectEqual(label("five_hour", "Session"), "5-hour")
        expectEqual(label("seven_day", "Weekly"), "Weekly")
        expectEqual(label("seven_day_fable", "Weekly · Fable"), "Fable weekly")
        expectEqual(label("codex.primary", "5 hours"), "5-hour")
        expectEqual(label("codex.secondary", "Weekly"), "Weekly")
        expectEqual(label("codex.secondary", "Monthly"), "Monthly")
        expectEqual(label("pro.primary", "Pro · 5 hours"), "Pro · 5-hour")
        expectEqual(label("x", "90 min"), "90 min")
        expectEqual(UsageText.percent(63.2), "64%")
        expectEqual(UsageText.percent(0), "0%")
        expectEqual(UsageText.percent(140), "100%")
    }

    func testResetTimes() {
        func reset(_ seconds: TimeInterval) -> String { UsageText.reset(now.addingTimeInterval(seconds), now: now, locale: gb, timeZone: utc) }
        expectEqual(reset(110 * 60), "resets in 1 h 50 min")
        expectEqual(reset(25 * 60), "resets in 25 min")
        expectEqual(reset(20), "resets in 1 min")
        expectEqual(reset(-5), "just reset")
        expectEqual(reset(6 * 3600), "resets 16:00")
        expectEqual(reset(15 * 3600), "resets Sat 01:00")
        expectEqual(reset(19 * 86400), "resets 16 Dec")
        expectEqual(UsageText.reset(nil, now: now), "")
        expectEqual(UsageText.updated(now.addingTimeInterval(-30), now: now), "Updated just now")
        expectEqual(UsageText.updated(now.addingTimeInterval(-61), now: now), "Updated 1 min ago")
        expectEqual(UsageText.updated(now.addingTimeInterval(-7300), now: now), "Updated 2 h ago")
    }

    func testFreeResetsAndPlans() {
        let deadline = now.addingTimeInterval(19 * 86400)
        let one = FreeResets(availableCount: 1, nextExpiresAt: deadline, resets: [FreeReset(id: "a", label: nil, count: 1, expiresAt: deadline, kind: "full")])
        let line = UsageText.freeResets(one, now: now, locale: gb, timeZone: utc)
        expectEqual(line?.count, "1 free full reset")
        expectEqual(line?.deadline, "use by 16 Dec")
        let mixed = FreeResets(availableCount: 3, nextExpiresAt: nil, resets: [
            FreeReset(id: "a", label: nil, count: 2, expiresAt: nil, kind: "session"),
            FreeReset(id: "b", label: nil, count: 1, expiresAt: nil, kind: "weekly")
        ])
        expectEqual(UsageText.freeResets(mixed, now: now)?.count, "3 free resets")
        expectNil(UsageText.freeResets(mixed, now: now)?.deadline)
        expectNil(UsageText.freeResets(FreeResets(availableCount: 0, nextExpiresAt: nil), now: now))
        expectNil(UsageText.freeResets(nil, now: now))
        // An old reading can list a reset that has run out since.
        expectNil(UsageText.freeResets(one, now: deadline.addingTimeInterval(60)))
        expectEqual(UsageText.plan("max"), "Max")
        expectEqual(UsageText.plan("plus"), "Plus")
        expectEqual(UsageText.plan("team_premium"), "Team Premium")
        expectNil(UsageText.plan(" "))
    }

    func testMoneyAndTokens() {
        let us = Locale(identifier: "en_US")
        expectEqual(UsageText.money(10, currency: "USD", locale: us), "$10")
        expectEqual(UsageText.money(10.5, currency: "USD", locale: us), "$10.50")
        expectEqual(UsageText.money(40, currency: nil, locale: us), "$40")
        expectEqual(UsageText.totalCost(24.6), "$25")
        expectEqual(UsageText.totalCost(0.4), "$0.40")
        expectEqual(UsageText.totalCost(0), "$0")
        expectEqual(UsageText.modelCost(nil), "–")
        expectEqual(UsageText.modelCost(15.7), "$16")
        expectEqual(UsageText.modelCost(0.423), "$0.42")
        expectEqual(UsageText.modelCost(0.001), "<$0.01")
        expectEqual(UsageText.totalCost(0.004), "<$0.01")
        expectEqual(UsageText.tokens(4_100_000), "4.1M")
        expectEqual(UsageText.tokens(12_400_000), "12M")
        expectEqual(UsageText.tokens(999_960), "1.0M")
        expectEqual(UsageText.tokens(380_200), "380K")
        expectEqual(UsageText.tokens(950), "950")
        // All-time sizes.
        expectEqual(UsageText.totalCost(5_950.4), "$5,950")
        expectEqual(UsageText.modelCost(4_498.6), "$4,499")
        expectEqual(UsageText.tokens(12_776_000_000), "13B")
        expectEqual(UsageText.tokens(1_427_000_000), "1.4B")
        expectEqual(UsageText.tokens(999_600_000), "1.0B")
        expectEqual(UsageText.tokens(999_400_000), "999M")
        expectEqual(UsageText.tokens(999_499), "999K")
        expectEqual(UsageText.grouped(1_722), "1,722")
        expectEqual(UsageText.since(Date(timeIntervalSince1970: 1_766_102_400), locale: Locale(identifier: "en_GB"), timeZone: TimeZone(identifier: "UTC")!),
                    "Since 19 Dec 2025")
    }

    func testModelNames() {
        expectEqual(UsageText.modelName("claude-opus-4-5-20251101"), "Claude Opus 4.5")
        expectEqual(UsageText.modelName("claude-fable-5-2"), "Claude Fable 5.2")
        expectEqual(UsageText.modelName("claude-sonnet-4-5[1m]"), "Claude Sonnet 4.5")
        expectEqual(UsageText.modelName("claude-3-5-haiku-20241022"), "Claude 3.5 Haiku")
        expectEqual(UsageText.modelName("gpt-5.1-codex-max"), "GPT-5.1 Codex Max")
        expectEqual(UsageText.modelName("gpt-5"), "GPT-5")
        expectEqual(UsageText.modelName("gpt-4o-mini"), "GPT-4o Mini")
        expectEqual(UsageText.modelName("codex-auto-review"), "Codex Auto Review")
        expectEqual(UsageText.modelName("o3"), "o3")
    }

    func testLastReading() {
        // 15 h 20 min before `now`: yesterday 18:40. Kept as one constant because
        // CI's older Swift can't type-check the inline arithmetic in time.
        let age: TimeInterval = 55_200
        let snapshot = UsageSnapshot(provider: .codex, observedAt: now.addingTimeInterval(-age), windows: [
            UsageWindow(id: "codex.primary", title: "5 hours", usedPercent: 12, resetsAt: nil),
            UsageWindow(id: "codex.secondary", title: "Weekly", usedPercent: 34, resetsAt: nil),
            UsageWindow(id: "codex.extra", title: "Monthly", usedPercent: 3, resetsAt: nil)
        ])
        expectEqual(UsageText.lastReading(snapshot, now: now, locale: gb, timeZone: utc),
                    "Last reading 12% 5-hour · 34% weekly · yesterday 18:40")
        expectEqual(UsageText.readingTime(now.addingTimeInterval(-3600), now: now, locale: gb, timeZone: utc), "09:00")
        expectNil(UsageText.lastReading(UsageSnapshot(provider: .codex, observedAt: now, windows: []), now: now))
    }

    func testUsageSummary() {
        let summary = UsageSummary(logsFound: true, sessions: 38, models: [
            .init(tool: .claude, name: "claude-sonnet", tokens: 500_000, cost: 1),
            .init(tool: .codex, name: "codex-auto-review", tokens: 300_000, cost: nil),
            .init(tool: .claude, name: "claude-opus", tokens: 2_600_000, cost: 16),
            .init(tool: .codex, name: "gpt-6", tokens: 400_000, cost: 5),
            .init(tool: .claude, name: "claude-fable", tokens: 300_000, cost: 3),
            .init(tool: .codex, name: "other", tokens: 100_000, cost: 0.5),
            .init(tool: .claude, name: "empty", tokens: 0, cost: 0)
        ])
        expectEqual(summary.tokens, 4_200_000)
        expectEqual(summary.cost, 25.5)
        expectEqual(summary.costByTool[.claude], 20)
        expectEqual(summary.costByTool[.codex], 5.5)
        expectEqual(summary.topModels.map(\.name), ["claude-opus", "gpt-6", "claude-fable", "claude-sonnet", "other"])
        expectEqual(summary.unpriced.map(\.name), ["codex-auto-review"])
        expectEqual(UsageText.unpricedNote(summary.unpriced),
                    "Not in total: Codex Auto Review")
        let none = UsageSummary(logsFound: false, sessions: 0, models: [])
        expectEqual(none.cost, 0)
        expectTrue(none.topModels.isEmpty)
        expectTrue(none.costByTool.isEmpty)
        expectNil(UsageText.unpricedNote([]))

        // More than five models: the rest go in one row, so the rows add up to the total.
        expectEqual(summary.others.map(\.name), ["codex-auto-review"])
        expectEqual(summary.othersTokens, 300_000)
        expectNil(summary.othersCost)
        let many = UsageSummary(logsFound: true, sessions: 1, models: (1...8).map { .init(tool: .codex, name: "m\($0)", tokens: $0 * 10, cost: Double($0)) })
        expectEqual(many.topModels.map(\.name), ["m8", "m7", "m6", "m5", "m4"])
        expectEqual(many.others.count, 3)
        expectEqual(many.othersTokens, 60)
        expectEqual(many.othersCost, 6)
        expectEqual(many.topModels.compactMap(\.cost).reduce(0, +) + (many.othersCost ?? 0), many.cost)
    }

    /// The same calls the popover window makes when it opens and closes.
    @MainActor
    func testPopoverOpenAndClose() async throws {
        let counter = SampleCounter()
        let sampler = SystemStatsSampler(interval: .milliseconds(20)) { counter.next() }
        let popover = PopoverActivity(sampler: sampler)
        var opens = 0
        popover.onOpen = { opens += 1 }
        expectFalse(sampler.isRunning)

        popover.setOpen(true)
        expectTrue(popover.isOpen)
        expectTrue(sampler.isRunning)
        expectEqual(opens, 1)
        popover.setOpen(true) // the window reports "visible" again: nothing changes
        expectEqual(opens, 1)
        for _ in 0..<100 where counter.count < 3 { try await Task.sleep(for: .milliseconds(10)) }
        expectTrue(counter.count >= 3)

        popover.setOpen(false)
        expectFalse(popover.isOpen)
        expectFalse(sampler.isRunning)
        let closedAt = counter.count
        try await Task.sleep(for: .milliseconds(100))
        expectEqual(counter.count, closedAt)
        popover.setOpen(false)
        expectFalse(sampler.isRunning)

        popover.setOpen(true)
        expectTrue(sampler.isRunning)
        expectEqual(opens, 2)
        popover.setOpen(false)
        expectFalse(sampler.isRunning)

        // Preview has no sampler; opening and closing still works.
        let preview = PopoverActivity(sampler: nil)
        preview.setOpen(true)
        expectTrue(preview.isOpen)
        preview.setOpen(false)
        expectFalse(preview.isOpen)
    }
}
