import Foundation

/// Streams newline-delimited files from a byte offset, handing over only lines that contain the
/// needles, so huge lines (pasted images, tool output) are never JSON-parsed.
enum LineReader {
    enum Match { case all, any }

    /// Returns the offset just past the last complete line and the number of bytes read, or nil when
    /// the file can't be read. A trailing line without a newline counts once it is a complete JSON object.
    static func read(path: String, from start: Int64, needles: [[UInt8]], match: Match = .all,
                     body: (UnsafePointer<UInt8>, Int, Int64) -> Void) -> (offset: Int64, bytes: Int64)? {
        guard let fh = FileHandle(forReadingAtPath: path), (try? fh.seek(toOffset: UInt64(start))) != nil else { return nil }
        defer { try? fh.close() }
        var failed = false
        let result = read(from: start, needles: needles, match: match, next: {
            do { return try fh.read(upToCount: 8 << 20) } catch { failed = true; return nil }
        }, body: body)
        return failed ? nil : result
    }

    /// The same over any stream of chunks; `next` returns nil or nothing at the end.
    static func read(from start: Int64 = 0, needles: [[UInt8]], match: Match = .all, next: () -> Data?,
                     body: (UnsafePointer<UInt8>, Int, Int64) -> Void) -> (offset: Int64, bytes: Int64) {

        var carry = Data()
        var consumed = start
        var bytesRead: Int64 = 0

        func visit(_ p: UnsafePointer<UInt8>, _ len: Int, _ offset: Int64) {
            func found(_ needle: [UInt8]) -> Bool {
                needle.withUnsafeBufferPointer { memmem(p, len, $0.baseAddress, $0.count) != nil }
            }
            guard match == .all ? needles.allSatisfy(found) : needles.contains(where: found) else { return }
            body(p, len, offset)
        }

        // FileHandle hands back autoreleased Data, and nothing drains it while a scan's threads are
        // busy: without a pool per chunk, every chunk of a file stays in memory until the scan ends.
        var more = true
        while more {
            autoreleasepool {
                guard let chunk = next(), !chunk.isEmpty else { more = false; return }
                bytesRead += Int64(chunk.count)
                // One buffer, kept: a fresh copy per chunk leaves freed memory behind faster than macOS takes it back.
                carry.append(chunk)
                var lineStart = 0
                carry.withUnsafeBytes { (raw: UnsafeRawBufferPointer) in
                    guard let base = raw.bindMemory(to: UInt8.self).baseAddress else { return }
                    let n = raw.count
                    while lineStart < n {
                        guard let nl = memchr(base + lineStart, 0x0A, n - lineStart) else { break }
                        let lineEnd = base.distance(to: nl.assumingMemoryBound(to: UInt8.self))
                        visit(base + lineStart, lineEnd - lineStart, consumed + Int64(lineStart))
                        lineStart = lineEnd + 1
                    }
                }
                consumed += Int64(lineStart)
                carry.removeSubrange(0..<lineStart)
            }
        }

        if !carry.isEmpty, carry.last == UInt8(ascii: "}"), let brace = carry.firstIndex(of: UInt8(ascii: "{")),
           (try? JSONSerialization.jsonObject(with: carry.subdata(in: brace..<carry.count))) != nil {
            carry.withUnsafeBytes { (raw: UnsafeRawBufferPointer) in
                if let base = raw.bindMemory(to: UInt8.self).baseAddress { visit(base, raw.count, consumed) }
            }
            consumed += Int64(carry.count)
        }
        return (consumed, bytesRead)
    }

    /// Parses the JSON object starting at the line's first "{" (skips log prefixes).
    static func jsonObject(_ p: UnsafePointer<UInt8>, _ len: Int) -> [String: Any]? {
        guard let brace = memchr(p, Int32(UInt8(ascii: "{")), len) else { return nil }
        let skip = p.distance(to: brace.assumingMemoryBound(to: UInt8.self))
        let data = Data(bytesNoCopy: UnsafeMutableRawPointer(mutating: p + skip), count: len - skip, deallocator: .none)
        return (try? JSONSerialization.jsonObject(with: data)) as? [String: Any]
    }
}
