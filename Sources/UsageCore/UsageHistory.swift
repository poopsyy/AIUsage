import Foundation

/// Token counts for a model or a tool. `input` excludes cached and cache-write tokens.
public struct TokenCounts: Equatable, Sendable {
    public var input = 0
    public var cachedInput = 0
    public var cacheWrite = 0
    /// Includes reasoning tokens.
    public var output = 0
    public var total: Int { input + cachedInput + cacheWrite + output }

    public init(input: Int = 0, cachedInput: Int = 0, cacheWrite: Int = 0, output: Int = 0) {
        self.input = input
        self.cachedInput = cachedInput
        self.cacheWrite = cacheWrite
        self.output = output
    }

    mutating func add(_ record: UsageRecord) {
        input += record.input
        cachedInput += record.cachedInput
        cacheWrite += record.cacheWrite
        output += record.output
    }
}

public struct ModelUsage: Equatable, Sendable, Identifiable {
    public var id: String { "\(tool.rawValue)/\(model)" }
    public var tool: ProviderID
    /// The model name exactly as the log wrote it.
    public var model: String
    public var tokens: TokenCounts
    /// Estimated API price in US dollars, or nil when the price table doesn't list this model ("unpriced").
    public var cost: Double?
    public var sessions: Int
    public var requests: Int
}

public struct ToolUsage: Equatable, Sendable, Identifiable {
    public var id: ProviderID { tool }
    public var tool: ProviderID
    /// Whether the tool's log folder exists on this Mac.
    public var logsFound: Bool
    public var tokens: TokenCounts
    /// Sum over priced models. Nil when there is usage but none of it could be priced.
    public var cost: Double?
    /// Models with usage but no price. When not empty, `cost` covers only part of the usage.
    public var unpricedModels: [String]
    public var sessions: Int
    /// Most expensive first; unpriced models last, by tokens.
    public var models: [ModelUsage]
    /// The earliest request counted, or nil when there is none.
    public var firstUse: Date?
}

/// The stretch of time the popover's usage section covers.
public enum UsagePeriod: String, CaseIterable, Sendable {
    case today, week, ninetyDays

    /// The longest period. Saved counts older than this are dropped, as t3code does after 92 days.
    public static let longestDays = 90

    /// From local midnight today, or 6 or 89 days before it.
    public func start(now: Date = Date(), calendar: Calendar = .current) -> Date {
        let midnight = calendar.startOfDay(for: now)
        switch self {
        case .today: return midnight
        case .week: return calendar.date(byAdding: .day, value: -6, to: midnight) ?? midnight.addingTimeInterval(-6 * 86_400)
        case .ninetyDays:
            return calendar.date(byAdding: .day, value: 1 - Self.longestDays, to: midnight) ?? midnight.addingTimeInterval(-89 * 86_400)
        }
    }
}

public struct UsageHistoryReport: Equatable, Sendable {
    public var start: Date
    public var end: Date
    public var tools: [ToolUsage]

    public func tool(_ tool: ProviderID) -> ToolUsage? { tools.first { $0.tool == tool } }
}

/// Tokens and estimated API cost from local Claude Code and Codex logs.
///
/// Logs are read like t3code (MIT) and ccusage do. Each file is read once and cached by path, size and
/// modified time: a `.zst` file is never opened again, and a plain `.jsonl` file is read from where the last
/// read stopped. Only files changed in the period asked for are opened. The cache keeps every file it has
/// read in the last 90 days, including logs deleted since (Claude Code removes logs older than 30 days by
/// default), so the 90-day total keeps them. Older entries are dropped, which caps memory and disk use.
public actor UsageHistory {
    public struct Locations: Sendable {
        public var claudeProjects: URL
        public var codexSessions: URL
        /// Where Codex moves the logs of archived chats.
        public var codexArchived: URL?

        public init(claudeProjects: URL, codexSessions: URL, codexArchived: URL? = nil) {
            self.claudeProjects = claudeProjects
            self.codexSessions = codexSessions
            self.codexArchived = codexArchived
        }

        /// `$CLAUDE_CONFIG_DIR/projects` or `~/.claude/projects`, and `sessions` and `archived_sessions`
        /// in `$CODEX_HOME` or `~/.codex`.
        public static func standard(environment: [String: String] = ProcessInfo.processInfo.environment,
                                    home: URL = FileManager.default.homeDirectoryForCurrentUser) -> Locations {
            func folder(_ variable: String, _ fallback: String) -> URL {
                let configured = environment[variable]?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
                guard !configured.isEmpty else { return home.appendingPathComponent(fallback, isDirectory: true) }
                let expanded = configured.hasPrefix("~/") ? home.appendingPathComponent(String(configured.dropFirst(2))).path : configured
                return URL(fileURLWithPath: expanded, isDirectory: true)
            }
            let codex = folder("CODEX_HOME", ".codex")
            return Locations(
                claudeProjects: folder("CLAUDE_CONFIG_DIR", ".claude").appendingPathComponent("projects", isDirectory: true),
                codexSessions: codex.appendingPathComponent("sessions", isDirectory: true),
                codexArchived: codex.appendingPathComponent("archived_sessions", isDirectory: true)
            )
        }
    }

    struct CacheDocument: Codable {
        // 2: offsets saved by version 1 could be short when a line crossed a read chunk.
        // A new version drops the saved usage of deleted logs: migrate the old document instead where possible.
        static let currentVersion = 2
        var version = currentVersion
        var files: [String: CachedLogFile] = [:]
    }

    /// A file last written this long before the period starts may still be included, for clock differences.
    static let modifiedSlack: TimeInterval = 3600

    public static var defaultCacheURL: URL {
        FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent("Library/Application Support/AI Usage/usage-history-cache.json")
    }

    private let locations: Locations
    private let cacheURL: URL?
    private let prices: ModelPrices
    private var cache: CacheDocument?
    /// Size and time of each entry in the archive file on disk, to skip rewriting it when nothing old changed.
    private var savedArchive: [String: String]?
    /// Whether the archive file's entries are in `cache`.
    private var archiveLoaded = false
    /// The disk copy is about 1 MB; with an active session a file changes on every scan, so write at most
    /// this often. The memory copy is always current; after a quit, the next launch re-reads from older offsets.
    private let saveInterval: TimeInterval
    private var lastSaved: Date?
    /// The memory copy has changes the disk copy doesn't.
    private var unsaved = false
    /// Files opened by the last scan. For tests and diagnostics.
    private(set) var lastOpened: [String] = []

    /// Pass `cacheURL: nil` to keep the cache in memory only.
    public init(locations: Locations = .standard(), cacheURL: URL? = UsageHistory.defaultCacheURL, prices: ModelPrices = .bundled(),
                saveInterval: TimeInterval = 300) {
        self.saveInterval = saveInterval
        self.locations = locations
        self.cacheURL = cacheURL
        self.prices = prices
    }

    /// From local midnight to `now`.
    public func today(now: Date = Date(), calendar: Calendar = .current) -> UsageHistoryReport {
        report(.today, now: now, calendar: calendar)
    }

    public func report(_ period: UsagePeriod, now: Date = Date(), calendar: Calendar = .current) -> UsageHistoryReport {
        report(from: period.start(now: now, calendar: calendar), to: now)
    }

    /// Files outside the period stay in the cache, so switching between periods opens nothing new.
    /// The first 90-day report reads those logs once; on a Mac with 8 GB of logs that takes about 30 s.
    public func report(from start: Date, to end: Date) -> UsageHistoryReport {
        var firstLoad = cache == nil
        var document = loadCache()
        // Today never needs the archive; 7 and 90 days do.
        if !archiveLoaded, start < Self.archiveCutoff(end) {
            loadArchive(into: &document)
            firstLoad = true
        }
        let startMs = Int64((start.timeIntervalSince1970 * 1000).rounded(.down))
        let endMs = Int64((end.timeIntervalSince1970 * 1000).rounded(.down))
        let since = start.addingTimeInterval(-Self.modifiedSlack).timeIntervalSince1970
        var opened: [String] = []
        var kept: [String: CachedLogFile] = [:]
        var changed = false
        var tools: [ToolUsage] = []

        let roots: [(ProviderID, [URL])] = [(.claude, [locations.claudeProjects]),
                                            (.codex, [locations.codexSessions] + [locations.codexArchived].compactMap { $0 })]
        for (tool, folders) in roots {
            let found = folders.contains { FileManager.default.fileExists(atPath: $0.path) }
            var files: [(path: String, entry: CachedLogFile)] = []
            var present = Set<String>()
            for candidate in folders.flatMap({ Self.logFiles(in: $0, tool: tool) }) {
                present.insert(candidate.path)
                let cached = document.files[candidate.path]
                guard candidate.modified >= since else {
                    // Older than the period: keep what a longer period read, without opening the file.
                    if let cached { kept[candidate.path] = cached }
                    continue
                }
                let entry: CachedLogFile?
                if let cached, cached.tool == tool, cached.size == candidate.size, cached.modified == candidate.modified {
                    entry = cached
                } else {
                    opened.append(candidate.path)
                    entry = UsageLogReader.read(URL(fileURLWithPath: candidate.path), tool: tool, size: candidate.size,
                                                modified: candidate.modified, cached: cached)
                    // A read failure keeps the old entry, so its usage isn't lost until the file changes.
                    if entry != nil { changed = true }
                }
                if let entry = entry ?? cached {
                    kept[candidate.path] = entry
                    files.append((candidate.path, entry))
                }
            }
            // Logs deleted after they were read keep counting.
            for (path, entry) in document.files where entry.tool == tool && !present.contains(path) {
                kept[path] = entry
                if entry.modified >= since { files.append((path, entry)) }
            }
            files.sort { $0.path < $1.path }
            tools.append(summarize(tool: tool, logsFound: found, files: files.map(\.entry), startMs: startMs, endMs: endMs))
        }

        // Nothing changed before the longest period can count again: drop it.
        let oldest = Self.retentionCutoff(end)
        kept = kept.filter { $0.value.modified >= oldest }
        let bigRead = opened.count > 20
        let heavy = firstLoad || bigRead
        let modified = changed || kept.count != document.files.count
        if modified || heavy {
            document.files = kept
            // Drop the other references first, so compacting can free the old copies.
            kept = [:]
            cache = nil
            if heavy { document = Self.compacted(document) }
            cache = document
        }
        if modified { unsaved = true }
        // A big read is saved at once, so quitting soon after doesn't repeat it. Other changes wait for the
        // interval; a change skipped by it is saved on a later call even if nothing else changes.
        if unsaved, bigRead || lastSaved.map({ Date().timeIntervalSince($0) >= saveInterval }) ?? true {
            if let kept = saveCache(document, now: end) { cache = kept }
            lastSaved = Date()
            unsaved = false
        }
        lastOpened = opened
        if heavy { malloc_zone_pressure_relief(nil, 0) }
        return UsageHistoryReport(start: start, end: end, tools: tools)
    }

    /// A copy in fresh memory, with each model and session name stored once. Reading the saved data or many
    /// logs leaves the long-lived record strings scattered between freed scratch memory, which macOS can't
    /// take back: on a Mac with 8 GB of logs that kept the app at about 170 MB instead of 45 MB.
    static func compacted(_ document: CacheDocument) -> CacheDocument {
        var shared: [String: String] = [:]
        func one(_ text: String) -> String {
            if let known = shared[text] { return known }
            let copy = fresh(text)
            shared[text] = copy
            return copy
        }
        func copy(_ records: [UsageRecord]) -> [UsageRecord] {
            var result: [UsageRecord] = []
            result.reserveCapacity(records.count)
            for record in records {
                var record = record
                record.model = one(record.model)
                record.sessionId = one(record.sessionId)
                record.key = record.key.map(fresh)
                result.append(record)
            }
            return result
        }
        var result = document
        result.files = Dictionary(minimumCapacity: document.files.count)
        for (path, entry) in document.files {
            var entry = entry
            entry.records = copy(entry.records)
            entry.tailRecords = copy(entry.tailRecords)
            result.files[fresh(path)] = entry
        }
        return result
    }

    /// A string in its own new storage.
    private static func fresh(_ text: String) -> String {
        let bytes = text.utf8
        return String(unsafeUninitializedCapacity: bytes.count) { buffer in buffer.initialize(from: bytes).1 }
    }

    /// Paths of files the last call opened.
    public func openedFiles() -> [String] { lastOpened }

    // MARK: Counting

    /// Counts each billed request once across all files, then totals the ones inside the period.
    func summarize(tool: ProviderID, logsFound: Bool, files: [CachedLogFile], startMs: Int64, endMs: Int64) -> ToolUsage {
        let records = Self.countedRecords(files)
        struct Bucket { var tokens = TokenCounts(); var cost = 0.0; var priced = true; var sessions = Set<String>(); var requests = 0 }
        var buckets: [String: Bucket] = [:]
        var toolSessions = Set<String>()
        var firstMs: Int64?
        for record in records where record.timestampMs >= startMs && record.timestampMs < endMs {
            firstMs = min(firstMs ?? record.timestampMs, record.timestampMs)
            var bucket = buckets[record.model] ?? Bucket()
            bucket.tokens.add(record)
            bucket.requests += 1
            if !record.sessionId.isEmpty {
                bucket.sessions.insert(record.sessionId)
                toolSessions.insert(record.sessionId)
            }
            // Price each request on its own: context tiers depend on one request's prompt size.
            if let cost = record.cost(prices) { bucket.cost += cost } else { bucket.priced = false }
            buckets[record.model] = bucket
        }
        let models = buckets.map { model, bucket in
            ModelUsage(tool: tool, model: model, tokens: bucket.tokens, cost: bucket.priced ? bucket.cost : nil,
                       sessions: bucket.sessions.count, requests: bucket.requests)
        }.sorted { a, b in
            switch (a.cost, b.cost) {
            case let (x?, y?) where x != y: return x > y
            case (.some, nil): return true
            case (nil, .some): return false
            default: return a.tokens.total != b.tokens.total ? a.tokens.total > b.tokens.total : a.model < b.model
            }
        }
        var tokens = TokenCounts()
        for model in models {
            tokens.input += model.tokens.input
            tokens.cachedInput += model.tokens.cachedInput
            tokens.cacheWrite += model.tokens.cacheWrite
            tokens.output += model.tokens.output
        }
        let priced = models.compactMap(\.cost)
        let unpriced = models.filter { $0.cost == nil }.map(\.model)
        return ToolUsage(tool: tool, logsFound: logsFound, tokens: tokens,
                         cost: models.isEmpty ? 0 : (priced.isEmpty ? nil : priced.reduce(0, +)),
                         unpricedModels: unpriced, sessions: toolSessions.count, models: models,
                         firstUse: firstMs.map { Date(timeIntervalSince1970: Double($0) / 1000) })
    }

    /// Ported from t3code's UsageService.ts (MIT). Keyed copies merge into the first one seen, which decides
    /// its time. Records outside the period stay in, so an old copy still claims its key.
    /// Codex can leave a session in two files (a live `.jsonl` and its later `.jsonl.zst`). For sessions found in
    /// more than one file, records without a response id get a key from session, time, model and counts, plus how
    /// many times that key appeared before in the same file: copies in other files collapse, real repeats stay.
    static func countedRecords(_ files: [CachedLogFile]) -> [UsageRecord] {
        let shared = sharedCodexSessions(files)
        var result: [UsageRecord] = []
        var index: [String: Int] = [:]
        for file in files {
            var occurrences: [String: Int] = [:]
            for var record in file.allRecords {
                if record.tool == .codex, record.key == nil, shared.contains(record.sessionId) {
                    let event = "codex\u{1F}\(record.sessionId)\u{1F}\(record.timestampMs)\u{1F}\(record.model)\u{1F}"
                        + "\(record.input),\(record.cachedInput),\(record.cacheWrite),\(record.output),\(record.reasoning)"
                    let occurrence = (occurrences[event] ?? 0) + 1
                    occurrences[event] = occurrence
                    record.key = "\(event):\(occurrence)"
                }
                if let key = record.key {
                    if let held = index[key] {
                        result[held] = result[held].merged(with: record)
                        continue
                    }
                    index[key] = result.count
                }
                result.append(record)
            }
        }
        return result
    }

    static func sharedCodexSessions(_ files: [CachedLogFile]) -> Set<String> {
        var firstFile: [String: Int] = [:]
        var shared = Set<String>()
        for (number, file) in files.enumerated() {
            var previous = ""
            for record in file.allRecords where record.tool == .codex && !record.sessionId.isEmpty && record.sessionId != previous {
                previous = record.sessionId
                if let first = firstFile[record.sessionId] {
                    if first != number { shared.insert(record.sessionId) }
                } else {
                    firstFile[record.sessionId] = number
                }
            }
        }
        return shared
    }

    // MARK: Files

    struct LogFile {
        var path: String
        var size: Int64
        var modified: Double
    }

    /// Every log file under `root`, sorted by path. Codex's dated folders are not trusted for age:
    /// a resumed old session keeps writing in its old folder.
    static func logFiles(in root: URL, tool: ProviderID) -> [LogFile] {
        let keys: [URLResourceKey] = [.isRegularFileKey, .fileSizeKey, .contentModificationDateKey]
        // The walk makes Foundation objects that are only freed when a pool drains, and Swift tasks have none.
        // Without this pool, each refresh kept about 1.6 MB for 2,000 logs.
        let files: [LogFile] = autoreleasepool {
            guard let walker = FileManager.default.enumerator(at: root, includingPropertiesForKeys: keys, options: [], errorHandler: { _, _ in true }) else { return [] }
            var files: [LogFile] = []
            for case let url as URL in walker {
                let name = url.lastPathComponent
                guard name.hasSuffix(".jsonl") || (tool == .codex && name.hasSuffix(".jsonl.zst")),
                      let values = try? url.resourceValues(forKeys: Set(keys)), values.isRegularFile == true,
                      let modified = values.contentModificationDate else { continue }
                files.append(LogFile(path: url.path, size: Int64(values.fileSize ?? 0), modified: modified.timeIntervalSince1970))
            }
            return files
        }
        return files.sorted { $0.path < $1.path }
    }

    // MARK: Cache

    /// Logs last changed before yesterday go in a second file, written only when that set changes.
    /// With 90-day totals it holds most of the data (about 30 MB for 8 GB of logs), so the
    /// file written every few minutes stays small.
    private var archiveURL: URL? {
        cacheURL.map { $0.deletingLastPathComponent().appendingPathComponent("usage-history-archive.json") }
    }

    /// Entries for logs last changed before this are dropped: the start of the 90 days, less the slack.
    static func retentionCutoff(_ now: Date) -> Double {
        UsagePeriod.ninetyDays.start(now: now).timeIntervalSince1970 - modifiedSlack
    }

    /// Logs last changed before this belong in the archive: the start of yesterday.
    static func archiveCutoff(_ now: Date) -> Date {
        let calendar = Calendar.current
        return calendar.date(byAdding: .day, value: -1, to: calendar.startOfDay(for: now)) ?? now.addingTimeInterval(-86_400)
    }

    /// The recent file only. The archive is read when a period reaches back past yesterday.
    private func loadCache() -> CacheDocument {
        if let cache { return cache }
        var document = CacheDocument()
        if let recent = Self.readDocument(cacheURL) { document = recent }
        if archiveURL == nil { archiveLoaded = true }
        cache = document
        return document
    }

    private func loadArchive(into document: inout CacheDocument) {
        archiveLoaded = true
        guard let archive = Self.readDocument(archiveURL) else { savedArchive = nil; return }
        savedArchive = Self.signature(archive.files)
        // The recent file is written more often, so its copy of an entry wins.
        document.files.merge(archive.files) { recent, _ in recent }
    }

    /// Writes the recent file and, when old entries changed, the archive. Returns what to keep in memory
    /// when that changed: without the archive loaded, entries that got old move to it and leave memory.
    private func saveCache(_ document: CacheDocument, now: Date) -> CacheDocument? {
        guard let cacheURL, let archiveURL else { return nil }
        let cutoff = Self.archiveCutoff(now).timeIntervalSince1970
        var recent = CacheDocument(), old = CacheDocument()
        for (path, entry) in document.files {
            if entry.modified < cutoff { old.files[path] = entry } else { recent.files[path] = entry }
        }
        if archiveLoaded {
            let signature = Self.signature(old.files)
            if signature != savedArchive, Self.writeDocument(old, to: archiveURL) { savedArchive = signature }
            Self.writeDocument(recent, to: cacheURL)
            return nil
        }
        guard !old.files.isEmpty else {
            Self.writeDocument(recent, to: cacheURL)
            return nil
        }
        // About once a day: add the entries that got old to the archive file without keeping it in memory.
        var archive = Self.readDocument(archiveURL) ?? CacheDocument()
        archive.files.merge(old.files) { _, newer in newer }
        let oldest = Self.retentionCutoff(now)
        archive.files = archive.files.filter { $0.value.modified >= oldest }
        let moved = Self.writeDocument(archive, to: archiveURL)
        archive = CacheDocument()
        malloc_zone_pressure_relief(nil, 0)
        guard moved else {
            Self.writeDocument(document, to: cacheURL)
            return nil
        }
        Self.writeDocument(recent, to: cacheURL)
        return recent
    }

    private static func signature(_ files: [String: CachedLogFile]) -> [String: String] {
        files.mapValues { "\($0.size):\($0.modified)" }
    }

    private static func readDocument(_ url: URL?) -> CacheDocument? {
        guard let url, let data = try? Data(contentsOf: url),
              let saved = try? JSONDecoder().decode(CacheDocument.self, from: data), saved.version == CacheDocument.currentVersion else { return nil }
        return saved
    }

    /// Writes one entry at a time, so a 25 MB file never sits in memory whole. Encoding it in one go
    /// left about 100 MB that macOS didn't take back.
    @discardableResult
    private static func writeDocument(_ document: CacheDocument, to url: URL) -> Bool {
        let folder = url.deletingLastPathComponent()
        let temporary = folder.appendingPathComponent(".\(url.lastPathComponent).\(UUID().uuidString)")
        do {
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
            guard FileManager.default.createFile(atPath: temporary.path, contents: nil, attributes: [.posixPermissions: 0o600]) else {
                return false
            }
            let handle = try FileHandle(forWritingTo: temporary)
            do {
                let encoder = JSONEncoder()
                var buffer = Data("{\"version\":\(document.version),\"files\":{".utf8)
                var first = true
                for (path, entry) in document.files {
                    try autoreleasepool {
                        if !first { buffer.append(UInt8(ascii: ",")) }
                        first = false
                        buffer.append(try encoder.encode(path))
                        buffer.append(UInt8(ascii: ":"))
                        buffer.append(try encoder.encode(entry))
                        if buffer.count >= 1 << 20 {
                            try handle.write(contentsOf: buffer)
                            buffer.removeAll(keepingCapacity: true)
                        }
                    }
                }
                buffer.append(contentsOf: Array("}}".utf8))
                try handle.write(contentsOf: buffer)
                try handle.close()
            } catch {
                try? handle.close()
                throw error
            }
            guard rename(temporary.path, url.path) == 0 else { throw CocoaError(.fileWriteUnknown) }
            return true
        } catch {
            // The cache only saves time; counting still works without it.
            try? FileManager.default.removeItem(at: temporary)
            return false
        }
    }
}
