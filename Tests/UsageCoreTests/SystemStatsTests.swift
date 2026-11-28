import Foundation
import UsageCore

final class SystemStatsTests {
    /// Registered in Runner.swift with one line, so other steps' test lists don't conflict with this one.
    static var checks: [(String, () async throws -> Void)] {
        let t = SystemStatsTests()
        return [
            ("System stats: CPU math", { t.testCPUMath() }),
            ("System stats: memory math", { t.testMemoryMath() }),
            ("System stats: network math", { try t.testNetworkMath() }),
            ("System stats: interface filter", { t.testInterfaceFilter() }),
            ("System stats: first reading is measuring", { t.testReadingNeedsTwoSamples() }),
            ("System stats: formatting", { t.testFormatting() }),
            ("System stats: sampler runs only while started", { try await t.testSamplerRunsOnlyWhileStarted() }),
            ("System stats: second sample comes soon after opening", { try await t.testSecondSampleComesSoon() }),
            ("System stats: real values are sane", { try await t.testRealValuesAreSane() })
        ]
    }

    let gib: UInt64 = 1_073_741_824

    func testCPUMath() {
        let old = CPUTicks(user: 100, system: 50, idle: 800, nice: 50)
        let new = CPUTicks(user: 150, system: 70, idle: 870, nice: 60)
        // busy 80 of 150
        expectEqual(CPUTicks.busyPercent(from: old, to: new).map { ($0 * 100).rounded() / 100 }, 53.33)
        expectNil(CPUTicks.busyPercent(from: old, to: old))
        // Counters near UInt32.max wrap around to small numbers.
        let nearMax = CPUTicks(user: UInt32.max - 9, system: 0, idle: UInt32.max - 29, nice: 0)
        let wrapped = CPUTicks(user: 10, system: 0, idle: 10, nice: 0)
        expectEqual(CPUTicks.busyPercent(from: nearMax, to: wrapped), 33.33333333333333)
        let allBusy = CPUTicks(user: 200, system: 50, idle: 800, nice: 50)
        expectEqual(CPUTicks.busyPercent(from: old, to: allBusy), 100)
    }

    func testMemoryMath() {
        let used = MemoryUsage.activityMonitorUsed(internalPages: 1_000, purgeable: 200, wired: 300, compressed: 100, pageSize: 16_384)
        expectEqual(used, 1_200 * 16_384)
        expectEqual(MemoryUsage.activityMonitorUsed(internalPages: 10, purgeable: 50, wired: 1, compressed: 0, pageSize: 4_096), 4_096)
        expectEqual(MemoryUsage(used: 10, total: 30).free, 20)
        expectEqual(MemoryUsage(used: 40, total: 30).free, 0)
    }

    func testNetworkMath() throws {
        let old = ["en0": InterfaceCounters(received: 1_000, sent: 500),
                   "en1": InterfaceCounters(received: 5_000, sent: 0)]
        let new = ["en0": InterfaceCounters(received: 3_000, sent: 1_500),
                   "en1": InterfaceCounters(received: 9_000, sent: 1_000)]
        expectEqual(try require(NetworkSpeed.between(old, new, seconds: 2)), NetworkSpeed(download: 3_000, upload: 1_000))
        expectNil(NetworkSpeed.between(old, new, seconds: 0))

        // A counter that went down (interface restarted) counts as zero, even from above 4 GB.
        let before = ["en0": InterfaceCounters(received: 3_000_000_000, sent: 9_000_000_000)]
        let reset = ["en0": InterfaceCounters(received: 10, sent: 10)]
        expectEqual(try require(NetworkSpeed.between(before, reset, seconds: 1)), NetworkSpeed(download: 0, upload: 0))

        // Fast links are not mistaken for resets: 10 GB in one step is fine.
        let fast = ["en0": InterfaceCounters(received: 13_000_000_000, sent: 9_000_000_000)]
        expectEqual(try require(NetworkSpeed.between(before, fast, seconds: 2)), NetworkSpeed(download: 5_000_000_000, upload: 0))

        // Interfaces that appear or disappear are skipped for that step.
        let appeared = ["en0": InterfaceCounters(received: 2_000, sent: 500),
                        "en5": InterfaceCounters(received: 900_000_000, sent: 900_000_000)]
        expectEqual(try require(NetworkSpeed.between(["en0": InterfaceCounters(received: 1_000, sent: 500),
                                                      "en1": InterfaceCounters(received: 7, sent: 7)],
                                                     appeared, seconds: 1)),
                    NetworkSpeed(download: 1_000, upload: 0))
        expectEqual(try require(NetworkSpeed.between([:], appeared, seconds: 1)), NetworkSpeed(download: 0, upload: 0))
    }

    func testInterfaceFilter() {
        let up = UInt32(IFF_UP | IFF_RUNNING)
        expectTrue(SystemStatsReader.isPhysical(name: "en0", flags: up, type: 0x06))
        expectTrue(SystemStatsReader.isPhysical(name: "en7", flags: up, type: 0x06))
        expectFalse(SystemStatsReader.isPhysical(name: "lo0", flags: up | UInt32(IFF_LOOPBACK), type: 0x18))
        expectFalse(SystemStatsReader.isPhysical(name: "en9", flags: up | UInt32(IFF_LOOPBACK), type: 0x06))
        expectFalse(SystemStatsReader.isPhysical(name: "utun3", flags: up, type: 0x01))
        expectFalse(SystemStatsReader.isPhysical(name: "awdl0", flags: up, type: 0x06))
        expectFalse(SystemStatsReader.isPhysical(name: "llw0", flags: up, type: 0x06))
        expectFalse(SystemStatsReader.isPhysical(name: "bridge0", flags: up, type: 0xd1))
        expectFalse(SystemStatsReader.isPhysical(name: "vmenet0", flags: up, type: 0x06))
        expectFalse(SystemStatsReader.isPhysical(name: "feth1", flags: up, type: 0x06))
        expectFalse(SystemStatsReader.isPhysical(name: "anpi0", flags: up, type: 0x06))
    }

    func testReadingNeedsTwoSamples() {
        let memory = MemoryUsage(used: 18 * gib, total: 36 * gib)
        let first = SystemSample(time: 10, cpu: CPUTicks(user: 0, system: 0, idle: 0, nice: 0), memory: memory,
                                 interfaces: ["en0": InterfaceCounters(received: 0, sent: 0)])
        let start = SystemStatsReading(previous: nil, current: first)
        expectNil(start.cpuPercent)
        expectNil(start.network)
        expectEqual(start.memory, memory)
        expectEqual(start.cpuText, "measuring")
        expectEqual(start.downloadText, "measuring")
        expectEqual(start.memoryText, "18 of 36 GB")

        let second = SystemSample(time: 12, cpu: CPUTicks(user: 23, system: 0, idle: 77, nice: 0), memory: memory,
                                  interfaces: ["en0": InterfaceCounters(received: 4_200_000, sent: 680_000)])
        let next = SystemStatsReading(previous: first, current: second)
        expectEqual(next.cpuText, "23%")
        expectEqual(next.downloadText, "2.1 MB/s")
        expectEqual(next.uploadText, "340 KB/s")

        // A failed kernel read stays "measuring" rather than showing 0.
        let broken = SystemStatsReading(previous: first, current: SystemSample(time: 12, cpu: nil, memory: nil, interfaces: nil))
        expectEqual(broken.cpuText, "measuring")
        expectEqual(broken.memoryText, "measuring")
        expectEqual(broken.uploadText, "measuring")
    }

    func testFormatting() {
        expectEqual(SystemStatsFormat.percent(23.4), "23%")
        expectEqual(SystemStatsFormat.percent(99.6), "100%")
        expectEqual(SystemStatsFormat.percent(-3), "0%")
        expectEqual(SystemStatsFormat.percent(.nan), "measuring")
        expectEqual(SystemStatsFormat.memory(MemoryUsage(used: 18 * gib, total: 36 * gib)), "18 of 36 GB")
        expectEqual(SystemStatsFormat.memory(MemoryUsage(used: 7_945_689_498, total: 16 * gib)), "7.4 of 16 GB")
        expectEqual(SystemStatsFormat.speed(0), "0 B/s")
        expectEqual(SystemStatsFormat.speed(512), "512 B/s")
        expectEqual(SystemStatsFormat.speed(340_000), "340 KB/s")
        expectEqual(SystemStatsFormat.speed(999_400), "999 KB/s")
        expectEqual(SystemStatsFormat.speed(999_600), "1.0 MB/s")
        expectEqual(SystemStatsFormat.speed(2_100_000), "2.1 MB/s")
        expectEqual(SystemStatsFormat.speed(12_400_000), "12 MB/s")
        expectEqual(SystemStatsFormat.speed(1_260_000_000), "1.3 GB/s")
        expectEqual(SystemStatsFormat.speed(.infinity), "measuring")
    }

    @MainActor
    func testSamplerRunsOnlyWhileStarted() async throws {
        let counter = SampleCounter()
        let sampler = SystemStatsSampler(interval: .milliseconds(20)) { counter.next() }
        var published: [SystemStatsReading] = []
        sampler.onReading = { published.append($0) }
        expectFalse(sampler.isRunning)
        expectEqual(counter.count, 0)

        sampler.start()
        expectTrue(sampler.isRunning)
        expectEqual(counter.count, 1)
        expectEqual(published.first?.cpuText, "measuring")
        sampler.start() // a second start does nothing
        expectEqual(counter.count, 1)

        for _ in 0..<100 where counter.count < 3 { try await Task.sleep(for: .milliseconds(10)) }
        expectTrue(counter.count >= 3)
        expectEqual(sampler.reading.cpuText, "50%")
        expectEqual(sampler.reading.downloadText, "1 KB/s")

        sampler.stop()
        expectFalse(sampler.isRunning)
        // The last numbers stay, so the next open doesn't flash "measuring".
        expectEqual(sampler.reading.cpuText, "50%")
        let stoppedAt = counter.count
        try await Task.sleep(for: .milliseconds(100))
        expectEqual(counter.count, stoppedAt)

        // Restarting begins a fresh baseline but shows the last numbers until the second sample.
        sampler.start()
        expectEqual(sampler.reading.cpuText, "50%")
        // Stop and start again at once, while the old task is still asleep: only one loop keeps running.
        sampler.stop()
        sampler.start()
        let restartedAt = counter.count
        try await Task.sleep(for: .milliseconds(200))
        expectTrue(counter.count - restartedAt <= 12)
        sampler.stop()
    }

    @MainActor
    func testSecondSampleComesSoon() async throws {
        let counter = SampleCounter()
        let sampler = SystemStatsSampler(interval: .seconds(30), firstInterval: .milliseconds(20)) { counter.next() }
        sampler.start()
        expectEqual(sampler.reading.cpuText, "measuring")
        for _ in 0..<100 where counter.count < 2 { try await Task.sleep(for: .milliseconds(10)) }
        // Real numbers after the short first wait, not after the full 30 s interval.
        expectEqual(counter.count, 2)
        expectEqual(sampler.reading.cpuText, "50%")
        sampler.stop()
    }

    func testRealValuesAreSane() async throws {
        let first = SystemStatsReader.sample()
        try await Task.sleep(for: .milliseconds(300))
        let second = SystemStatsReader.sample()
        let reading = SystemStatsReading(previous: first, current: second)
        let cpu = try require(reading.cpuPercent)
        expectTrue(cpu >= 0 && cpu <= 100)
        let memory = try require(reading.memory)
        expectEqual(memory.total, ProcessInfo.processInfo.physicalMemory)
        expectTrue(memory.used > 0 && memory.used < memory.total)
        let network = try require(reading.network)
        expectTrue(network.download >= 0 && network.download < 10_000_000_000)
        expectTrue(network.upload >= 0 && network.upload < 10_000_000_000)
        expectTrue(second.interfaces?.keys.contains("lo0") == false)
    }
}

/// Fake counters: each sample adds 50 busy and 50 idle ticks and 1,500 received bytes over 1.5 s.
final class SampleCounter: @unchecked Sendable {
    private let lock = NSLock()
    private var n = 0
    var count: Int { lock.withLock { n } }
    func next() -> SystemSample {
        lock.withLock {
            n += 1
            let k = UInt32(n)
            return SystemSample(time: Double(n) * 1.5,
                                cpu: CPUTicks(user: 50 * k, system: 0, idle: 50 * k, nice: 0),
                                memory: MemoryUsage(used: 1, total: 2),
                                interfaces: ["en0": InterfaceCounters(received: 1_500 * UInt64(k), sent: 0)])
        }
    }
}
