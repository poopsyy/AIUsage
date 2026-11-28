import Foundation
import UsageCore

final class UpdateCheckTests {
    /// Registered in Runner.swift with one line, like the other step lists.
    static var checks: [(String, () async throws -> Void)] {
        let t = UpdateCheckTests()
        return [
            ("Update check: version comparison", { t.testVersionComparison() }),
            ("Update check: newer release only", { t.testNewerReleaseOnly() }),
            ("Update check: once a day", { t.testOncePerDay() }),
            ("Update check: errors stay silent", { try await t.testErrorsStaySilent() })
        ]
    }

    func release(_ tag: String, extra: String = "") -> Data {
        Data("{\"tag_name\":\"\(tag)\",\"html_url\":\"https://example.invalid/x\"\(extra)}".utf8)
    }
    func response(_ status: Int) -> HTTPURLResponse {
        HTTPURLResponse(url: UpdateCheck.latestReleaseURL, statusCode: status, httpVersion: nil, headerFields: nil)!
    }

    func testVersionComparison() {
        let old = AppVersion("0.3.0")!
        expectTrue(AppVersion("0.3.1")! > old)
        expectTrue(AppVersion("v0.4.0")! > old)
        expectTrue(AppVersion("1.0.0")! > old)
        expectTrue(AppVersion("0.10.0")! > AppVersion("0.9.0")!)
        expectFalse(AppVersion("0.2.9")! > old)
        expectEqual(AppVersion("0.3")!, AppVersion("0.3.0")!)
        expectEqual(AppVersion("v0.3.1")!.description, "0.3.1")
        expectNil(AppVersion("0.3.1-beta"))
        expectNil(AppVersion("latest"))
        expectNil(AppVersion(""))
        expectNil(AppVersion("1"))
        expectNil(AppVersion("1.2.3.4.5"))
    }

    func testNewerReleaseOnly() {
        let update = UpdateCheck.newerRelease(in: release("v0.3.1"), than: "0.3.0")
        expectEqual(update?.version, "0.3.1")
        // The link comes from the tag, never from the reply.
        expectEqual(update?.url.absoluteString, "https://github.com/poopsyy/ouralabs-AIUsage/releases/tag/v0.3.1")
        expectNil(UpdateCheck.newerRelease(in: release("v0.3.0"), than: "0.3.0"))
        expectNil(UpdateCheck.newerRelease(in: release("v0.2.0"), than: "0.3.0"))
        expectNil(UpdateCheck.newerRelease(in: release("v0.4.0", extra: ",\"draft\":true"), than: "0.3.0"))
        expectNil(UpdateCheck.newerRelease(in: release("v0.4.0", extra: ",\"prerelease\":true"), than: "0.3.0"))
        expectNil(UpdateCheck.newerRelease(in: release("v0.4.0-rc1"), than: "0.3.0"))
        expectNil(UpdateCheck.newerRelease(in: release("v0.4.0"), than: "not a version"))
        expectNil(UpdateCheck.newerRelease(in: Data("{\"message\":\"Not Found\"}".utf8), than: "0.3.0"))
        expectNil(UpdateCheck.newerRelease(in: Data("[]".utf8), than: "0.3.0"))
        expectNil(UpdateCheck.newerRelease(in: Data("nonsense".utf8), than: "0.3.0"))
    }

    func testOncePerDay() {
        let now = Date(timeIntervalSince1970: 1_800_000_000)
        let hourAgo = now.addingTimeInterval(-3600)
        let almostDay = now.addingTimeInterval(-86_000)
        let dayAgo = now.addingTimeInterval(-86_400)
        let inFuture = now.addingTimeInterval(3600)
        expectTrue(UpdateCheck.isDue(lastChecked: nil, now: now))
        expectFalse(UpdateCheck.isDue(lastChecked: hourAgo, now: now))
        expectFalse(UpdateCheck.isDue(lastChecked: almostDay, now: now))
        expectTrue(UpdateCheck.isDue(lastChecked: dayAgo, now: now))
        // A clock that moved back does not block checks for days.
        expectTrue(UpdateCheck.isDue(lastChecked: inFuture, now: now))
    }

    func testErrorsStaySilent() async throws {
        let found = release("v0.3.1")
        let good = response(200)
        let missing = response(404)
        let limited = response(403)
        let page = Data("<html>".utf8)
        let found200 = await UpdateCheck.check(current: "0.3.0") { _ in (found, good) }
        expectEqual(found200?.version, "0.3.1")
        let upToDate = await UpdateCheck.check(current: "0.3.1") { _ in (found, good) }
        expectNil(upToDate)
        let notFound = await UpdateCheck.check(current: "0.3.0") { _ in (found, missing) }
        expectNil(notFound)
        let rateLimited = await UpdateCheck.check(current: "0.3.0") { _ in (found, limited) }
        expectNil(rateLimited)
        let offline = await UpdateCheck.check(current: "0.3.0") { _ in throw URLError(.notConnectedToInternet) }
        expectNil(offline)
        let garbage = await UpdateCheck.check(current: "0.3.0") { _ in (page, good) }
        expectNil(garbage)
    }
}
