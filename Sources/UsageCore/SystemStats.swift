import Darwin
import Foundation

// Whole-Mac CPU, memory and network for the popover's system row.
// Everything here is a plain value or a pure function, except `SystemStatsReader`
// (reads the kernel counters) and `SystemStatsSampler` (runs only while started).

// MARK: - Raw counters

/// CPU time counters summed over all cores, from `HOST_CPU_LOAD_INFO`.
/// The kernel keeps them as 32-bit values that wrap, so deltas use wrapping subtraction.
public struct CPUTicks: Equatable, Sendable {
    public var user: UInt32
    public var system: UInt32
    public var idle: UInt32
    public var nice: UInt32
    public init(user: UInt32, system: UInt32, idle: UInt32, nice: UInt32) {
        self.user = user; self.system = system; self.idle = idle; self.nice = nice
    }

    /// Percent of CPU time spent busy between two samples, or nil when no time passed.
    public static func busyPercent(from old: CPUTicks, to new: CPUTicks) -> Double? {
        let busy = UInt64(new.user &- old.user) + UInt64(new.system &- old.system) + UInt64(new.nice &- old.nice)
        let total = busy + UInt64(new.idle &- old.idle)
        guard total > 0 else { return nil }
        return min(100, max(0, Double(busy) / Double(total) * 100))
    }
}

/// Byte counters for one network interface. 64-bit, from `sysctl` `NET_RT_IFLIST2`
/// (`getifaddrs` only has 32-bit counters, which wrap every 4 GB).
public struct InterfaceCounters: Equatable, Sendable {
    public var received: UInt64
    public var sent: UInt64
    public init(received: UInt64, sent: UInt64) { self.received = received; self.sent = sent }
}

/// Memory in bytes.
public struct MemoryUsage: Equatable, Sendable {
    public var used: UInt64
    public var total: UInt64
    public init(used: UInt64, total: UInt64) { self.used = used; self.total = total }
    public var free: UInt64 { total > used ? total - used : 0 }

    /// Matches Activity Monitor's "Memory Used", which is App Memory + Wired + Compressed:
    /// - App Memory: anonymous pages owned by apps (`internal_page_count`) minus the
    ///   purgeable ones (`purgeable_count`), which macOS can drop at any time.
    /// - Wired: pages the kernel keeps in RAM (`wire_count`).
    /// - Compressed: pages the memory compressor occupies (`compressor_page_count`).
    /// File cache (`external_page_count`) and free pages don't count, so "used" stays
    /// well below the total on a Mac with plenty of cached files, as in Activity Monitor.
    public static func activityMonitorUsed(internalPages: UInt64, purgeable: UInt64, wired: UInt64,
                                           compressed: UInt64, pageSize: UInt64) -> UInt64 {
        let app = internalPages > purgeable ? internalPages - purgeable : 0
        return (app + wired + compressed) * pageSize
    }
}

/// Download and upload speed in bytes per second.
public struct NetworkSpeed: Equatable, Sendable {
    public var download: Double
    public var upload: Double
    public init(download: Double, upload: Double) { self.download = download; self.upload = upload }

    /// Speed between two samples, summed over interfaces present in both.
    /// An interface that appears or disappears between samples is skipped for that step,
    /// so plugging in an adapter never shows a jump. The counters are 64-bit and never wrap
    /// in practice, so one that went down means the interface restarted: that step counts as zero.
    public static func between(_ old: [String: InterfaceCounters], _ new: [String: InterfaceCounters],
                               seconds: Double) -> NetworkSpeed? {
        guard seconds > 0 else { return nil }
        var down: UInt64 = 0, up: UInt64 = 0
        for (name, now) in new {
            guard let before = old[name] else { continue }
            down += delta(before.received, now.received)
            up += delta(before.sent, now.sent)
        }
        return NetworkSpeed(download: Double(down) / seconds, upload: Double(up) / seconds)
    }

    static func delta(_ old: UInt64, _ new: UInt64) -> UInt64 {
        new >= old ? new - old : 0
    }
}

/// One set of raw readings taken at one moment. Any part can be missing if the kernel call failed.
public struct SystemSample: Equatable, Sendable {
    /// Seconds on a clock that only goes forward.
    public var time: TimeInterval
    public var cpu: CPUTicks?
    public var memory: MemoryUsage?
    public var interfaces: [String: InterfaceCounters]?
    public init(time: TimeInterval, cpu: CPUTicks?, memory: MemoryUsage?, interfaces: [String: InterfaceCounters]?) {
        self.time = time; self.cpu = cpu; self.memory = memory; self.interfaces = interfaces
    }
}

// MARK: - Reading shown to people

/// What the system row shows. A nil CPU or network value means "measuring": those need
/// two samples, so the first reading after start has none instead of a fake 0.
public struct SystemStatsReading: Equatable, Sendable {
    public var cpuPercent: Double?
    public var memory: MemoryUsage?
    public var network: NetworkSpeed?
    public init(cpuPercent: Double? = nil, memory: MemoryUsage? = nil, network: NetworkSpeed? = nil) {
        self.cpuPercent = cpuPercent; self.memory = memory; self.network = network
    }

    public init(previous: SystemSample?, current: SystemSample) {
        memory = current.memory
        guard let previous else { return }
        if let old = previous.cpu, let new = current.cpu {
            cpuPercent = CPUTicks.busyPercent(from: old, to: new)
        }
        if let old = previous.interfaces, let new = current.interfaces {
            network = NetworkSpeed.between(old, new, seconds: current.time - previous.time)
        }
    }

    public var cpuText: String { cpuPercent.map(SystemStatsFormat.percent) ?? SystemStatsFormat.measuring }
    public var memoryText: String { memory.map(SystemStatsFormat.memory) ?? SystemStatsFormat.measuring }
    public var downloadText: String { network.map { SystemStatsFormat.speed($0.download) } ?? SystemStatsFormat.measuring }
    public var uploadText: String { network.map { SystemStatsFormat.speed($0.upload) } ?? SystemStatsFormat.measuring }
}

/// Short labels. Numbers use "." as the decimal point on every Mac, to keep the row narrow and predictable.
public enum SystemStatsFormat {
    public static let measuring = "measuring"

    /// "23%"
    public static func percent(_ value: Double) -> String {
        guard value.isFinite else { return measuring }
        return "\(Int(min(100, max(0, value)).rounded()))%"
    }

    /// "18 of 36 GB", or "7.4 of 16 GB" below 10 GB. Uses 1 GB = 1024^3 bytes, as Activity Monitor does.
    public static func memory(_ usage: MemoryUsage) -> String {
        let gib = 1_073_741_824.0
        let used = Double(usage.used) / gib
        let total = Double(usage.total) / gib
        return "\(oneDecimalBelowTen(used)) of \(Int(total.rounded())) GB"
    }

    /// "340 KB/s", "2.1 MB/s", "12 MB/s". Uses 1 KB = 1000 bytes, as Activity Monitor does for network.
    public static func speed(_ bytesPerSecond: Double) -> String {
        guard bytesPerSecond.isFinite else { return measuring }
        let value = max(0, bytesPerSecond)
        if value < 1_000 { return "\(Int(value.rounded())) B/s" }
        if value < 999_500 { return "\(Int((value / 1_000).rounded())) KB/s" }
        if value < 999_500_000 { return "\(oneDecimalBelowTen(value / 1_000_000)) MB/s" }
        return "\(oneDecimalBelowTen(value / 1_000_000_000)) GB/s"
    }

    static func oneDecimalBelowTen(_ value: Double) -> String {
        if value < 9.95 { return String(format: "%.1f", locale: Locale(identifier: "en_US_POSIX"), value) }
        return "\(Int(value.rounded()))"
    }
}

// MARK: - Reading the kernel

public enum SystemStatsReader {
    // One send right, reused. Calling `mach_host_self()` per sample leaks a port reference each time.
    private static let host = mach_host_self()

    public static func sample() -> SystemSample {
        SystemSample(time: ProcessInfo.processInfo.systemUptime, cpu: cpuTicks(),
                     memory: memory(), interfaces: interfaces())
    }

    public static func cpuTicks() -> CPUTicks? {
        var info = host_cpu_load_info()
        var count = mach_msg_type_number_t(MemoryLayout<host_cpu_load_info_data_t>.stride / MemoryLayout<integer_t>.stride)
        let result = withUnsafeMutablePointer(to: &info) {
            $0.withMemoryRebound(to: integer_t.self, capacity: Int(count)) {
                host_statistics(host, HOST_CPU_LOAD_INFO, $0, &count)
            }
        }
        guard result == KERN_SUCCESS else { return nil }
        let ticks = info.cpu_ticks // CPU_STATE_USER, SYSTEM, IDLE, NICE
        return CPUTicks(user: ticks.0, system: ticks.1, idle: ticks.2, nice: ticks.3)
    }

    public static func memory() -> MemoryUsage? {
        var stats = vm_statistics64()
        var count = mach_msg_type_number_t(MemoryLayout<vm_statistics64_data_t>.stride / MemoryLayout<integer_t>.stride)
        let result = withUnsafeMutablePointer(to: &stats) {
            $0.withMemoryRebound(to: integer_t.self, capacity: Int(count)) {
                host_statistics64(host, HOST_VM_INFO64, $0, &count)
            }
        }
        var pageSize: vm_size_t = 0
        guard result == KERN_SUCCESS, host_page_size(host, &pageSize) == KERN_SUCCESS, pageSize > 0 else { return nil }
        let used = MemoryUsage.activityMonitorUsed(
            internalPages: UInt64(stats.internal_page_count), purgeable: UInt64(stats.purgeable_count),
            wired: UInt64(stats.wire_count), compressed: UInt64(stats.compressor_page_count),
            pageSize: UInt64(pageSize))
        return MemoryUsage(used: used, total: ProcessInfo.processInfo.physicalMemory)
    }

    public static func interfaces() -> [String: InterfaceCounters]? {
        var mib: [Int32] = [CTL_NET, PF_ROUTE, 0, 0, NET_RT_IFLIST2, 0]
        var buffer: [UInt8] = []
        var length = 0
        // The list can grow between the size query and the read, so retry a few times.
        for _ in 0..<3 {
            guard sysctl(&mib, 6, nil, &length, nil, 0) == 0 else { return nil }
            length += 1_024
            buffer = [UInt8](repeating: 0, count: length)
            if sysctl(&mib, 6, &buffer, &length, nil, 0) == 0 { break }
            guard errno == ENOMEM else { return nil }
            length = 0
        }
        guard length > 0 else { return nil }
        var result: [String: InterfaceCounters] = [:]
        buffer.withUnsafeBytes { bytes in
            var offset = 0
            while offset + MemoryLayout<if_msghdr>.size <= length {
                let header = bytes.loadUnaligned(fromByteOffset: offset, as: if_msghdr.self)
                let size = Int(header.ifm_msglen)
                guard size > 0, offset + size <= length else { break }
                defer { offset += size }
                guard Int32(header.ifm_type) == RTM_IFINFO2, size >= MemoryLayout<if_msghdr2>.size else { continue }
                let info = bytes.loadUnaligned(fromByteOffset: offset, as: if_msghdr2.self)
                var nameBuffer = [CChar](repeating: 0, count: Int(IF_NAMESIZE) + 1)
                guard if_indextoname(UInt32(info.ifm_index), &nameBuffer) != nil else { continue }
                let name = String(cString: nameBuffer)
                guard isPhysical(name: name, flags: UInt32(bitPattern: info.ifm_flags), type: info.ifm_data.ifi_type) else { continue }
                result[name] = InterfaceCounters(received: info.ifm_data.ifi_ibytes, sent: info.ifm_data.ifi_obytes)
            }
        }
        return result
    }

    /// Wi-Fi, Ethernet, USB or Thunderbolt adapters and iPhone tethering: all `en*` with
    /// Ethernet type. Everything else carries traffic that already passes through one of
    /// those, or none: loopback, VPN tunnels (`utun*`), bridges, VM and ZeroTier links
    /// (`vmenet*`, `vnic*`, `feth*`) and Apple's peer-to-peer links (`awdl*`, `llw*`, `ap*`).
    public static func isPhysical(name: String, flags: UInt32, type: UInt8) -> Bool {
        let ethernetType: UInt8 = 0x06 // IFT_ETHER
        return flags & UInt32(IFF_LOOPBACK) == 0 && type == ethernetType && name.hasPrefix("en")
    }
}

// MARK: - Sampler

/// Samples every `interval` seconds between `start()` and `stop()`. While stopped it has no
/// timer and no task, so it costs nothing. Call `start()` when the popover opens and `stop()`
/// when it closes. The first reading arrives right away; CPU and network need a second sample,
/// taken `firstInterval` later. Until then they show the last numbers, or "measuring" the first time.
@MainActor
public final class SystemStatsSampler {
    public private(set) var reading = SystemStatsReading()
    public var onReading: ((SystemStatsReading) -> Void)?
    public var isRunning: Bool { task != nil }

    private let interval: Duration
    private let firstInterval: Duration
    private let source: () -> SystemSample
    private var previous: SystemSample?
    private var task: Task<Void, Never>?

    public init(interval: Duration = .milliseconds(1500), firstInterval: Duration = .milliseconds(300),
                source: @escaping () -> SystemSample = { SystemStatsReader.sample() }) {
        self.interval = interval
        self.firstInterval = min(firstInterval, interval)
        self.source = source
    }

    public func start() {
        guard task == nil else { return }
        previous = nil
        let interval = interval, firstInterval = firstInterval
        task = Task { [weak self] in
            var wait = firstInterval
            while !Task.isCancelled {
                // The tolerance lets macOS group this wake-up with others.
                try? await Task.sleep(for: wait, tolerance: wait / 4)
                wait = interval
                guard !Task.isCancelled, let self else { return }
                self.tick()
            }
        }
        // After `task` is set, so an `onReading` handler that calls stop() or start() behaves.
        tick()
    }

    /// Keeps the last reading, so the next open shows it instead of "measuring".
    public func stop() {
        task?.cancel()
        task = nil
        previous = nil
    }

    /// Takes one sample and publishes the reading. `start()` and the timer call it; tests may too.
    public func tick() {
        let current = source()
        var next = SystemStatsReading(previous: previous, current: current)
        if previous == nil {
            // A first sample has no CPU or network yet: keep the last ones rather than blank them.
            next.cpuPercent = next.cpuPercent ?? reading.cpuPercent
            next.network = next.network ?? reading.network
        }
        reading = next
        previous = current
        onReading?(reading)
    }
}
