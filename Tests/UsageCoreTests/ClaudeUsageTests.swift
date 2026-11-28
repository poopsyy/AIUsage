import Foundation
import UsageCore

/// Synthetic bodies shaped like Anthropic's usage endpoint and Claude Code's get_usage reply.
/// Ids, labels, names and numbers are made up.
enum ClaudeFixtures {
    // 2027-01-15 08:00:00 UTC
    static let now = Date(timeIntervalSince1970: 1_800_000_000)
    static let endpoint = """
    {"five_hour":{"utilization":42.5,"resets_at":"2027-01-15T10:30:00.250000+00:00","limit_dollars":null},
     "seven_day":{"utilization":120,"resets_at":"2027-01-20T08:00:00Z"},
     "seven_day_sonnet":null,
     "extra_usage":{"is_enabled":true,"monthly_limit":10000,"used_credits":2550,"utilization":25.5,"currency":"USD","decimal_places":2},
     "spend":{"used":{"amount_minor":2550,"currency":"USD","exponent":2},"limit":{"amount_minor":10000,"currency":"USD","exponent":2},"enabled":true},
     "limits":[
       {"kind":"session","percent":43,"resets_at":"2027-01-15T10:30:00.250000+00:00","scope":null},
       {"kind":"weekly_all","percent":100,"resets_at":"2027-01-20T08:00:00Z","scope":null},
       {"kind":"weekly_scoped","percent":64,"resets_at":"2027-01-19T08:00:00.000001+00:00","scope":{"model":{"id":null,"display_name":"Zephyr"},"surface":null}},
       {"kind":"weekly_scoped","percent":5,"resets_at":"2027-01-19T08:00:00Z","scope":{"model":null,"surface":{"display_name":"Somewhere"}}}
     ],
     "cedar_ember":{"eligible":true,"next_grant_id":"grant-soon","grants":[
       {"id":"grant-soon","label":"Sample reset","resets_left":1,"ends_at":"2027-02-01T04:59:00+00:00","paused":false,"usable_now":true,"type":"full","clears":["five_hour","seven_day"],"gives_back_weekly":false},
       {"id":"grant-model","label":"Sample model reset","resets_left":2,"ends_at":"2027-01-16T00:00:00Z","paused":false,"usable_now":true,"type":"full","gives_back_weekly":true},
       {"id":"grant-old","label":"Old","resets_left":1,"ends_at":"2027-01-01T00:00:00Z","paused":false,"usable_now":true},
       {"id":"grant-paused","resets_left":1,"ends_at":"2027-03-01T00:00:00Z","paused":true,"usable_now":true},
       {"id":"grant-later","resets_left":1,"ends_at":"2027-03-01T00:00:00Z","paused":false,"usable_now":false},
       {"id":"grant-used","resets_left":0,"ends_at":"2027-03-01T00:00:00Z","paused":false,"usable_now":true},
       {"id":"Bad Id!","resets_left":5,"paused":false,"usable_now":true}
     ]},
     "seven_day_breakdown":{"rows":[{"key":"private-surface","display_name":"Surface","percent":1}]}}
    """
    static let getUsage = """
    {"five_hour":{"utilization":10,"resets_at":"2027-01-15T10:30:00.250000+00:00"},
     "seven_day":{"utilization":20,"resets_at":"2027-01-20T08:00:00Z"},
     "cedar_ember":null,
     "extra_usage":{"is_enabled":true,"monthly_limit":5000,"used_credits":1234,"utilization":24.68,"currency":"USD","decimal_places":2},
     "limits":[{"kind":"session","percent":10,"resets_at":"2027-01-15T10:30:00Z","scope":null}],
     "model_scoped":[{"display_name":"Zephyr","utilization":30,"resets_at":"2027-01-19T08:00:00Z"}]}
    """
}

final class ClaudeUsageTests {
    let now = ClaudeFixtures.now
    func data(_ string: String) -> Data { Data(string.utf8) }
    func body(_ string: String) throws -> [String: Any] { try JSONSerialization.jsonObject(with: data(string)) as! [String: Any] }

    func testEndpointWindowsAndPerModelLimit() throws {
        let snapshot = try ClaudeUsageParser.snapshot(data: data(ClaudeFixtures.endpoint), plan: "max", at: now)
        expectEqual(snapshot.windows.map(\.id), ["five_hour", "seven_day", "seven_day_zephyr"])
        expectEqual(snapshot.windows.map(\.title), ["Session", "Weekly", "Weekly · Zephyr"])
        expectEqual(snapshot.windows[0].usedPercent, 42.5)
        // Six-digit fractions and both zone forms parse.
        expectEqual(snapshot.windows[0].resetsAt, Date(timeIntervalSince1970: 1_800_009_000.25))
        expectEqual(snapshot.windows[1].usedPercent, 100) // Clamped.
        expectEqual(snapshot.windows[2].usedPercent, 64)
        expectEqual(snapshot.plan, "max")
        expectEqual(snapshot.extraUsage, ExtraUsage(isEnabled: true, used: 25.5, monthlyLimit: 100, currency: "USD"))
        // A null block is unknown, not off.
        expectNil(try ClaudeUsageParser.snapshot(body(#"{"five_hour":{"utilization":1},"extra_usage":null}"#), at: now).extraUsage)
        let encoded = String(decoding: try JSONEncoder().encode(snapshot), as: UTF8.self)
        expectFalse(encoded.contains("private-surface"))
        expectFalse(encoded.contains("Somewhere"))
    }
    func testFreeResetsFollowT3code() throws {
        let resets = try require(try ClaudeUsageParser.snapshot(data: data(ClaudeFixtures.endpoint), at: now).freeResets)
        // Counted: grant-soon (1) and grant-model (2). Not: expired, paused, not usable now, none left, bad id.
        expectEqual(resets.availableCount, 3)
        expectEqual(resets.resets.map(\.id), ["grant-soon", "grant-model"])
        expectEqual(resets.resets.map(\.kind), ["full", "model"])
        expectEqual(resets.resets.first?.label, "Sample reset")
        // The deadline is the next grant's, not the soonest of all.
        expectEqual(resets.nextExpiresAt, Date(timeIntervalSince1970: 1_801_457_940))
    }
    func testNoUsableFreeResets() throws {
        func resets(_ cedar: String) throws -> FreeResets? {
            try ClaudeUsageParser.snapshot(body(#"{"five_hour":{"utilization":1},"cedar_ember":"# + cedar + "}"), at: now).freeResets
        }
        expectEqual(try resets(#"{"eligible":true,"grants":[],"next_grant_id":null}"#), FreeResets(availableCount: 0, nextExpiresAt: nil))
        // The next grant has expired, so nothing counts, even with another live grant.
        expectEqual(try resets(#"{"eligible":true,"next_grant_id":"gone","grants":[{"id":"gone","resets_left":1,"ends_at":"2027-01-01T00:00:00Z","usable_now":true},{"id":"live","resets_left":1,"ends_at":"2027-06-01T00:00:00Z","usable_now":true}]}"#)?.availableCount, 0)
        expectEqual(try resets(#"{"eligible":true,"next_grant_id":"x","grants":[{"id":"x","resets_left":1,"ends_at":"not a date","usable_now":true}]}"#)?.availableCount, 0)
        // A grant with no end date never expires.
        expectEqual(try resets(#"{"eligible":true,"next_grant_id":"x","grants":[{"id":"x","resets_left":2,"ends_at":null,"usable_now":true}]}"#)?.availableCount, 2)
        expectNil(try resets(#"{"eligible":false,"grants":[{"id":"x","resets_left":1,"usable_now":true}],"next_grant_id":"x"}"#))
        expectNil(try ClaudeUsageParser.snapshot(body(#"{"five_hour":{"utilization":1}}"#), at: now).freeResets)
    }
    func testGetUsageShape() throws {
        let snapshot = try ClaudeUsageParser.snapshot(body(ClaudeFixtures.getUsage), at: now)
        // The per-model limit gets the same id from either list.
        expectEqual(snapshot.windows.map(\.id), ["five_hour", "seven_day", "seven_day_zephyr"])
        expectEqual(snapshot.windows[2].usedPercent, 30)
        expectNil(snapshot.freeResets)
        let extra = try require(snapshot.extraUsage)
        expectTrue(extra.isEnabled)
        expectEqual(extra.used, 12.34); expectEqual(extra.monthlyLimit, 50); expectEqual(extra.currency, "USD")
        // Without decimal_places, amounts are still cents.
        let plain = try require(try ClaudeUsageParser.snapshot(body(#"{"five_hour":{"utilization":1},"extra_usage":{"is_enabled":true,"used_credits":1234,"monthly_limit":5000,"currency":"USD"}}"#), at: now).extraUsage)
        expectEqual(plain.used, 12.34); expectEqual(plain.monthlyLimit, 50)
        let yen = try require(try ClaudeUsageParser.snapshot(body(#"{"five_hour":{"utilization":1},"extra_usage":{"is_enabled":false,"used_credits":500,"monthly_limit":null,"currency":"JPY","decimal_places":0}}"#), at: now).extraUsage)
        expectEqual(yen.used, 500); expectNil(yen.monthlyLimit); expectFalse(yen.isEnabled)
    }
    func testLimitsListFillsMissingWindowsAndBadInput() throws {
        let snapshot = try ClaudeUsageParser.snapshot(body("""
        {"five_hour":null,"seven_day":{"utilization":null},"limits":[{"kind":"session","percent":7},{"kind":"weekly_all","percent":8,"resets_at":"2027-01-20T08:00:00Z"},
         {"kind":"weekly_scoped","percent":9,"scope":{"model":{"display_name":"Nimbus 2.0"}}},{"kind":"weekly_scoped","percent":9,"scope":{"model":{"display_name":"!!!"}}}]}
        """), at: now)
        expectEqual(snapshot.windows.map(\.id), ["five_hour", "seven_day", "seven_day_nimbus_2_0"])
        expectNil(snapshot.windows[0].resetsAt)
        expectEqual(snapshot.windows[2].title, "Weekly · Nimbus 2.0")
        for bad in ["{}", #"{"five_hour":{"utilization":"high"}}"#, #"{"limits":[{"kind":"weekly_scoped","percent":5,"scope":{"surface":{}}}]}"#, "[]"] {
            expectThrows(try ClaudeUsageParser.snapshot(data: self.data(bad), at: self.now))
        }
        let odd = try ClaudeUsageParser.snapshot(body(#"{"five_hour":{"utilization":5,"resets_at":"2027-01-15 10:30"}}"#), at: now)
        expectNil(odd.windows[0].resetsAt)
    }
    func testCodexMonthlyWindowAndFreeResets() throws {
        let snapshot = try UsageParser.codex(data("""
        {"result":{"rateLimits":{"primary":{"usedPercent":12,"windowDurationMins":43200,"resetsAt":1802592000},"planType":"free"},
         "rateLimitResetCredits":{"availableCount":2,"credits":[
           {"id":"c1","status":"available","expiresAt":1801000000,"grantedAt":1799000000,"resetType":"sample","title":"Sample credit"},
           {"id":"c2","status":"available","expiresAt":1800500000,"grantedAt":1799000000,"resetType":"sample"},
           {"id":"c3","status":"redeemed","expiresAt":1800100000,"grantedAt":1799000000,"resetType":"sample"}]}}}
        """), at: now)
        expectEqual(snapshot.windows.first?.title, "Monthly")
        let resets = try require(snapshot.freeResets)
        expectEqual(resets.availableCount, 2)
        expectEqual(resets.nextExpiresAt, Date(timeIntervalSince1970: 1_800_500_000))
        expectEqual(resets.resets.map(\.id), ["c1", "c2"])
        expectEqual(resets.resets.first?.label, "Sample credit")
        let summaryOnly = try UsageParser.codex(data(#"{"rateLimits":{"primary":{"usedPercent":1,"windowDurationMins":300}},"rateLimitResetCredits":{"availableCount":1,"credits":null}}"#), at: now)
        expectEqual(summaryOnly.freeResets, FreeResets(availableCount: 1, nextExpiresAt: nil))
        expectEqual(summaryOnly.windows.first?.title, "5 hours")
        expectNil(try UsageParser.codex(data(#"{"rateLimits":{"primary":{"usedPercent":1}}}"#), at: now).freeResets)
        let huge = try UsageParser.codex(data(#"{"rateLimits":{"primary":{"usedPercent":1}},"rateLimitResetCredits":{"availableCount":1e19}}"#), at: now)
        expectEqual(huge.freeResets?.availableCount, 1_000_000)
    }
    func testOlderSavedReadingsStillDecode() throws {
        // A 0.2.0 reading has no extra-usage or free-reset fields.
        let old = #"{"provider":"claude","observedAt":0,"windows":[{"id":"five_hour","title":"Session","usedPercent":5}]}"#
        let snapshot = try JSONDecoder().decode(UsageSnapshot.self, from: data(old))
        expectNil(snapshot.freeResets); expectNil(snapshot.extraUsage)
    }
}
