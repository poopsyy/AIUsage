import Foundation

/// No XCTest dependency: this runs with both Xcode and standalone Command Line Tools.
@main
struct CheckRunner {
    static func main() async {
        let usage = UsageTests()
        let agents = AgentTests()
        let claude = ClaudeUsageTests()
        var checks: [(String, () async throws -> Void)] = [
            ("Account scopes and login URL restrictions", { agents.testScopesAndLoginURLs() }),
            ("Executable discovery", { try agents.testDiscovery() }),
            ("Claude reads the usage endpoint first", { try await agents.testClaudeReadsEndpointFirst() }),
            ("Claude falls back to get_usage", { try await agents.testClaudeFallsBackToGetUsage() }),
            ("Claude keeps free resets through the fallback", { try await agents.testClaudeKeepsFreeResetsThroughFallback() }),
            ("Claude keeps a reading when the second check crashes", { try await agents.testClaudeKeepsReadingWhenSecondCheckCrashes() }),
            ("Claude failures, deadline, and cancellation", { try await agents.testClaudeFailuresAndCancellation() }),
            ("Claude status line is the last fallback", { try await agents.testClaudeStatusLineIsLastFallback() }),
            ("Claude diagnostic omits private output", { try agents.testClaudeDiagnosticOmitsPrivateOutput() }),
            ("Codex account reads and browser sign-in", { try await agents.testCodexAccountAndBrowserLogin() }),
            ("Monitor serialization, pause, and late results", { try await agents.testMonitorSerializationPauseAndLateResults() }),
            ("Verified cache restoration and rate-limit cooldown", { try await agents.testVerifiedCacheAndRateLimitCooldown() }),
            ("Claude endpoint windows and per-model limit", { try claude.testEndpointWindowsAndPerModelLimit() }),
            ("Claude free resets follow t3code", { try claude.testFreeResetsFollowT3code() }),
            ("Claude with no usable free resets", { try claude.testNoUsableFreeResets() }),
            ("Claude get_usage reply", { try claude.testGetUsageShape() }),
            ("Claude limits list and bad input", { try claude.testLimitsListFillsMissingWindowsAndBadInput() }),
            ("Codex monthly window and free resets", { try claude.testCodexMonthlyWindowAndFreeResets() }),
            ("Older saved readings still decode", { try claude.testOlderSavedReadingsStillDecode() }),
            ("Claude status-line windows and privacy", { try usage.testClaudeSubscriptionWindows() }),
            ("Missing and invalid Claude fields", { try usage.testMissingAndInvalidClaudeFields() }),
            ("Unknown reset", { try usage.testPartialWindowHasUnknownReset() }),
            ("Codex legacy and durations", { try usage.testCodexLegacyUsesReportedDurations() }),
            ("Codex multiple buckets", { try usage.testCodexMultipleBucketsAndNoDuplicateLegacy() }),
            ("Codex invalid data", { usage.testCodexMissingLimitsAndInvalidPercent() }),
            ("Stale, future and expired readings", { usage.testStaleExpiredAndFutureSnapshots() }),
            ("Alert thresholds and persistence", { try usage.testAlertThresholdsAndPersistence() }),
            ("Alert deduplication and stale suppression", { try usage.testFirstHighReadingSuppressesLowerThresholdAndOldData() }),
            ("Alert deduplication across reset precision", { try usage.testAlertToleratesResetPrecision() }),
            ("Atomic capture and monotonic snapshots", { try await usage.testSnapshotProviderAndAtomicCapture() }),
            ("Settings restoration preserves edits", { try IntegrationTests().testInstallAndRestorePreserveOtherChanges() }),
            ("Fresh setup and idempotence", { try IntegrationTests().testFreshInstallIsIdempotentAndRestorable() }),
            ("Helper refresh after app updates", { try IntegrationTests().testHelperRefreshTracksAppUpdates() }),
            ("Changed status-line protection", { try IntegrationTests().testRefusesToOverwriteChangedStatusLine() }),
            ("Malformed settings protection", { try IntegrationTests().testMalformedSettingsAreUntouched() }),
            ("Shell quoting", { try IntegrationTests().testShellQuotingHandlesApostrophes() }),
            ("Codex JSON-RPC", { try await IntegrationTests().testCodexRPCHandshakeAndResponse() }),
            ("Codex authentication failure", { try await IntegrationTests().testCodexAuthErrorIsActionable() }),
            ("Missing Codex executable", { try await IntegrationTests().testMissingExecutableIsActionable() })
        ]
        checks += SystemStatsTests.checks
        checks += UsageHistoryTests.checks
        checks += UsageTextTests.checks
        checks += UpdateCheckTests.checks
        for (name, check) in checks {
            let before = CheckLog.failures
            do { try await check() }
            catch { fail("\(name): \(error)") }
            print("\(CheckLog.failures == before ? "PASS" : "FAIL") \(name)")
        }
        print("\(checks.count) checks, \(CheckLog.failures) failures")
        exit(CheckLog.failures == 0 ? 0 : 1)
    }
}
