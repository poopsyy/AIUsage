import Foundation

/// What the cache keeps for one log file. Records are kept (not totals) because copies of one request
/// can sit in several files and must count once.
struct CachedLogFile: Codable, Equatable, Sendable {
    var tool: ProviderID
    var size: Int64
    var modified: Double
    /// Bytes read up to the end of the last complete line. Unused for `.zst` files, which are read whole.
    var offset: Int64
    /// FNV-1a hash of the bytes just before `offset`, so a rewritten file is never resumed.
    var guardHash: UInt64?
    var guardLength: Int
    var codexState: CodexScanState?
    /// Records from complete lines, with copies inside this file merged.
    var records: [UsageRecord]
    /// Records from an unfinished last line. Read again next time, so never part of `offset`.
    var tailRecords: [UsageRecord]

    var allRecords: [UsageRecord] { tailRecords.isEmpty ? records : records + tailRecords }
}

/// Reads one log file, resuming from the cache where it can.
enum UsageLogReader {
    static let guardLength = 64
    static let chunkSize = 1 << 20

    static func isCompressed(_ url: URL) -> Bool { url.pathExtension == "zst" }

    /// Returns nil when the file can't be read; callers then keep what they had.
    static func read(_ url: URL, tool: ProviderID, size: Int64, modified: Double, cached: CachedLogFile?) -> CachedLogFile? {
        let usable = cached?.tool == tool ? cached : nil
        if let usable, usable.size == size, usable.modified == modified { return usable }
        if isCompressed(url) { return readCompressed(url, tool: tool, size: size, modified: modified) }

        // Only a file that grew may resume. Same size with a new time, or a smaller file, means new content.
        var start: Int64 = 0
        var state = tool == .codex ? CodexScanState() : nil
        var base: [UsageRecord] = []
        if let usable, size > usable.size, usable.offset > 0, usable.offset <= size,
           let hash = usable.guardHash, guardHash(url, before: usable.offset, length: usable.guardLength) == hash {
            start = usable.offset
            state = usable.codexState ?? state
            base = usable.records
        }

        guard let handle = try? FileHandle(forReadingFrom: url) else { return nil }
        defer { try? handle.close() }
        var parser = LineParser(tool: tool, state: state)
        do {
            try handle.seek(toOffset: UInt64(start))
            // Each chunk gets its own pool, so file data and parsed JSON are freed as the read goes.
            while try autoreleasepool(invoking: {
                guard let chunk = try handle.read(upToCount: chunkSize), !chunk.isEmpty else { return false }
                chunk.withUnsafeBytes { parser.feed($0) }
                return true
            }) {}
        } catch {
            return nil
        }
        let offset = start + parser.committedBytes
        let tail = parser.finishTail()
        return CachedLogFile(
            tool: tool, size: size, modified: modified, offset: offset,
            guardHash: guardHash(url, before: offset, length: guardLength), guardLength: min(guardLength, Int(offset)),
            codexState: parser.state, records: dedupeWithinFile(base + parser.records), tailRecords: tail
        )
    }

    /// A `.zst` log is a finished session: read it whole, once.
    static func readCompressed(_ url: URL, tool: ProviderID, size: Int64, modified: Double) -> CachedLogFile? {
        guard FileManager.default.isReadableFile(atPath: url.path) else { return nil }
        var parser = LineParser(tool: tool, state: tool == .codex ? CodexScanState() : nil)
        do {
            try ZstdStream.decompress(url) { parser.feed($0) }
            parser.finishFinal()
        } catch is ZstdStream.Failure {
            // Damaged data: keep the complete lines read so far, so the file isn't unpacked again on every refresh.
        } catch {
            // A read error may pass: keep the old entry and try again next time.
            return nil
        }
        return CachedLogFile(
            tool: tool, size: size, modified: modified, offset: 0, guardHash: nil, guardLength: 0,
            codexState: nil, records: dedupeWithinFile(parser.records), tailRecords: []
        )
    }

    /// Copies of one keyed request inside a file merge into the first copy.
    static func dedupeWithinFile(_ records: [UsageRecord]) -> [UsageRecord] {
        var kept: [UsageRecord] = []
        var firstIndex: [String: Int] = [:]
        kept.reserveCapacity(records.count)
        for record in records {
            if let key = record.key {
                if let index = firstIndex[key] {
                    kept[index] = kept[index].merged(with: record)
                    continue
                }
                firstIndex[key] = kept.count
            }
            kept.append(record)
        }
        return kept
    }

    static func guardHash(_ url: URL, before offset: Int64, length: Int) -> UInt64? {
        let count = min(Int64(length), offset)
        guard count > 0, let handle = try? FileHandle(forReadingFrom: url) else { return nil }
        defer { try? handle.close() }
        guard (try? handle.seek(toOffset: UInt64(offset - count))) != nil,
              let bytes = try? handle.read(upToCount: Int(count)), bytes.count == Int(count) else { return nil }
        var hash: UInt64 = 0xcbf2_9ce4_8422_2325
        for byte in bytes {
            hash ^= UInt64(byte)
            hash = hash &* 0x0000_0100_0000_01b3
        }
        return hash
    }
}

/// Splits a byte stream into lines and turns the lines that may hold usage into records.
struct LineParser {
    let tool: ProviderID
    var state: CodexScanState?
    var records: [UsageRecord] = []
    /// Bytes of complete lines, newline included.
    private(set) var committedBytes: Int64 = 0
    private var pending = Data()
    private let markers: [Data]

    init(tool: ProviderID, state: CodexScanState?) {
        self.tool = tool
        self.state = state
        markers = tool == .claude ? ClaudeUsageLog.markers : CodexScanState.markers
    }

    mutating func feed(_ chunk: UnsafeRawBufferPointer) {
        guard let base = chunk.baseAddress, chunk.count > 0 else { return }
        let tool = tool, markers = markers
        var start = 0
        while start < chunk.count {
            guard let newline = memchr(base + start, 0x0A, chunk.count - start) else {
                pending.append(base.assumingMemoryBound(to: UInt8.self) + start, count: chunk.count - start)
                return
            }
            let end = base.distance(to: UnsafeRawPointer(newline))
            if pending.isEmpty {
                Self.handle(UnsafeRawBufferPointer(start: base + start, count: end - start), tool: tool, markers: markers, into: &records, state: &state)
            } else {
                // The part of this line held over from earlier chunks counts toward the offset too.
                committedBytes += Int64(pending.count)
                pending.append(base.assumingMemoryBound(to: UInt8.self) + start, count: end - start)
                let line = pending
                line.withUnsafeBytes { Self.handle($0, tool: tool, markers: markers, into: &records, state: &state) }
                pending.removeAll(keepingCapacity: true)
            }
            committedBytes += Int64(end - start + 1)
            start = end + 1
        }
    }

    /// Parses an unfinished last line against a copy of the state, so the next read can start before it.
    mutating func finishTail() -> [UsageRecord] {
        guard !pending.isEmpty else { return [] }
        var tail: [UsageRecord] = []
        var copy = state
        let tool = tool, markers = markers
        pending.withUnsafeBytes { Self.handle($0, tool: tool, markers: markers, into: &tail, state: &copy) }
        return tail
    }

    /// A finished file's last line counts even without a newline.
    mutating func finishFinal() {
        guard !pending.isEmpty else { return }
        let line = pending, tool = tool, markers = markers
        line.withUnsafeBytes { Self.handle($0, tool: tool, markers: markers, into: &records, state: &state) }
        pending.removeAll()
    }

    private static func handle(_ line: UnsafeRawBufferPointer, tool: ProviderID, markers: [Data], into output: inout [UsageRecord], state: inout CodexScanState?) {
        guard let base = line.baseAddress, line.count > 1 else { return }
        let matches = markers.contains { marker in
            marker.withUnsafeBytes { memmem(base, line.count, $0.baseAddress, $0.count) != nil }
        }
        guard matches else { return }
        let data = Data(bytesNoCopy: UnsafeMutableRawPointer(mutating: base), count: line.count, deallocator: .none)
        guard let object = LogJSON.object(data) else { return }
        if tool == .claude {
            output += ClaudeUsageLog.records(object)
        } else if state != nil {
            output += state!.records(object)
        }
    }
}
