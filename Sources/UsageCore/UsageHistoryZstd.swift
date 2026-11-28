import Foundation
import libzstd

/// Streams a `.zst` file through zstd's decoder in fixed-size chunks, so a large log never sits in memory whole.
enum ZstdStream {
    struct Failure: Error, CustomStringConvertible {
        let description: String
    }

    /// Calls `consume` with each decompressed chunk, in order. Handles files made of several frames.
    static func decompress(_ url: URL, consume: (UnsafeRawBufferPointer) throws -> Void) throws {
        let handle = try FileHandle(forReadingFrom: url)
        defer { try? handle.close() }
        guard let stream = ZSTD_createDStream() else { throw Failure(description: "zstd could not start") }
        defer { ZSTD_freeDStream(stream) }

        let outputSize = ZSTD_DStreamOutSize()
        let output = UnsafeMutableRawPointer.allocate(byteCount: outputSize, alignment: 16)
        defer { output.deallocate() }
        var lastResult = 0
        var sawInput = false
        // Each chunk gets its own pool, so read buffers and what `consume` builds are freed as the read goes.
        while try autoreleasepool(invoking: { () throws -> Bool in
            let chunk = try handle.read(upToCount: ZSTD_DStreamInSize()) ?? Data()
            if chunk.isEmpty { return false }
            sawInput = true
            try chunk.withUnsafeBytes { (raw: UnsafeRawBufferPointer) in
                var input = ZSTD_inBuffer(src: raw.baseAddress, size: raw.count, pos: 0)
                var outputFull = false
                // Keep going while input is left, or while a full output buffer means the decoder may hold more.
                repeat {
                    var out = ZSTD_outBuffer(dst: output, size: outputSize, pos: 0)
                    let result = ZSTD_decompressStream(stream, &out, &input)
                    if ZSTD_isError(result) != 0 {
                        throw Failure(description: String(cString: ZSTD_getErrorName(result)))
                    }
                    lastResult = result
                    if out.pos > 0 { try consume(UnsafeRawBufferPointer(start: output, count: out.pos)) }
                    outputFull = out.pos == outputSize
                // A full buffer at the very end of a frame (result 0) has nothing more to give.
                } while input.pos < input.size || (outputFull && lastResult != 0)
            }
            return true
        }) {}
        // Zero means the last frame ended cleanly; anything else means the file was cut off.
        if sawInput && lastResult != 0 { throw Failure(description: "zstd file ends mid-frame") }
    }
}
