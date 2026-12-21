import Foundation

struct ScanRoot {
    let account: String
    let dir: URL
}

struct ScanStats {
    var filesSeen = 0
    var filesRead = 0
    var bytesRead: Int64 = 0
    var rows = 0
}

/// Reads Claude Code transcripts (`<config>/projects/**/*.jsonl`) incrementally:
/// each pass reads only bytes appended since the last one.
final class Scanner {
    let store: Store

    init(store: Store) {
        self.store = store
    }

    private struct Work {
        let account: String
        let path: String
        let inode: UInt64
        let size: Int64
        let mtime: Double
        let start: Int64
    }

    func scan(roots: [ScanRoot], progress: (Double) -> Void = { _ in }) -> ScanStats {
        let known = store.fileStates()
        var stats = ScanStats()
        var work: [Work] = []
        let fm = FileManager.default

        for root in roots {
            guard let walker = fm.enumerator(at: root.dir, includingPropertiesForKeys: nil, options: [.skipsHiddenFiles]) else { continue }
            for case let url as URL in walker where url.pathExtension == "jsonl" {
                var st = stat()
                guard stat(url.path, &st) == 0, (st.st_mode & S_IFMT) == S_IFREG else { continue }
                stats.filesSeen += 1
                let size = Int64(st.st_size)
                let inode = UInt64(st.st_ino)
                let mtime = Double(st.st_mtimespec.tv_sec) + Double(st.st_mtimespec.tv_nsec) / 1e9
                var start: Int64 = 0
                if let k = known[url.path] {
                    if k.inode == inode && k.size == size { continue }
                    // Same file grown: resume. Replaced or truncated: start over (dedupe makes that safe).
                    if k.inode == inode && size >= k.offset { start = k.offset }
                }
                work.append(Work(account: root.account, path: url.path, inode: inode, size: size, mtime: mtime, start: start))
            }
        }

        let total = max(work.reduce(Int64(0)) { $0 + ($1.size - $1.start) }, 1)
        let reportProgress = total > 256 << 20
        let lock = NSLock()
        var done: Int64 = 0
        var lastReported = 0.0
        var pendingRows: [UsageRow] = []
        var pendingFiles: [FileState] = []

        DispatchQueue.concurrentPerform(iterations: work.count) { i in
            let w = work[i]
            // One file's temporaries are freed before the next: this closure's threads never drain a pool.
            let (rows, offset, bytes) = autoreleasepool { parse(w) }
            lock.lock()
            pendingRows.append(contentsOf: rows)
            pendingFiles.append(FileState(path: w.path, inode: w.inode, size: w.size, mtime: w.mtime, offset: offset))
            stats.filesRead += 1
            stats.bytesRead += bytes
            stats.rows += rows.count
            done += bytes
            if pendingRows.count >= 20_000 || pendingFiles.count >= 250 {
                store.commit(rows: pendingRows, files: pendingFiles)
                pendingRows.removeAll(keepingCapacity: true)
                pendingFiles.removeAll(keepingCapacity: true)
            }
            let fraction = Double(done) / Double(total)
            if reportProgress && fraction - lastReported >= 0.01 {
                lastReported = fraction
                progress(fraction)
            }
            lock.unlock()
        }
        store.commit(rows: pendingRows, files: pendingFiles)
        return stats
    }

    private static let needleUsage = Array("\"usage\"".utf8)
    private static let needleAssistant = Array("\"assistant\"".utf8)

    /// Returns the usage rows found, the offset just past the last complete line, and bytes read.
    private func parse(_ w: Work) -> ([UsageRow], Int64, Int64) {
        var rows: [UsageRow] = []
        let (offset, bytes) = LineReader.read(path: w.path, from: w.start,
                                              needles: [Scanner.needleUsage, Scanner.needleAssistant]) { p, len, lineOffset in
            guard let obj = LineReader.jsonObject(p, len),
                  let row = Scanner.row(from: obj, fallbackKey: "\(w.path):\(lineOffset)", account: w.account) else { return }
            rows.append(row)
        }
        return (rows, offset, bytes)
    }

    static func row(from obj: [String: Any], fallbackKey: String, account: String) -> UsageRow? {
        guard obj["type"] as? String == "assistant",
              let msg = obj["message"] as? [String: Any],
              let usage = msg["usage"] as? [String: Any],
              let model = msg["model"] as? String, model != "<synthetic>",
              let ts = parseTimestamp(obj["timestamp"] as? String) else { return nil }

        var counts = tokenCounts(usage)
        // A request with server-side steps (compaction, fallback) itemizes each step.
        if let iterations = usage["iterations"] as? [[String: Any]], iterations.count > 1 {
            counts = (0, 0, 0, 0, 0)
            for step in iterations {
                let c = tokenCounts(step)
                counts.0 += c.0
                counts.1 += c.1
                counts.2 += c.2
                counts.3 += c.3
                counts.4 += c.4
            }
        }
        let (input, output, read, cc5m, cc1h) = counts
        guard input + output + read + cc5m + cc1h > 0 else { return nil }

        let key: String
        let id = msg["id"] as? String
        let request = obj["requestId"] as? String
        if let id, let request { key = "\(id):\(request)" } else if let id { key = id } else { key = fallbackKey }

        return UsageRow(key: key, ts: ts, account: account, model: model,
                        speed: usage["speed"] as? String ?? "standard",
                        input: input, output: output, cc5m: cc5m, cc1h: cc1h, cacheRead: read,
                        session: obj["sessionId"] as? String ?? "", project: obj["cwd"] as? String ?? "")
    }

    /// (input, output, cache read, cache write 5m, cache write 1h)
    private static func tokenCounts(_ u: [String: Any]) -> (Int64, Int64, Int64, Int64, Int64) {
        func int(_ d: [String: Any], _ k: String) -> Int64 { (d[k] as? NSNumber)?.int64Value ?? 0 }
        let create = int(u, "cache_creation_input_tokens")
        var cc5m = create
        var cc1h: Int64 = 0
        if let split = u["cache_creation"] as? [String: Any] {
            let e5 = int(split, "ephemeral_5m_input_tokens")
            let e1 = int(split, "ephemeral_1h_input_tokens")
            if e5 + e1 > 0 {
                cc1h = e1
                cc5m = create >= e1 ? create - e1 : e5
            }
        }
        return (int(u, "input_tokens"), int(u, "output_tokens"), int(u, "cache_read_input_tokens"), cc5m, cc1h)
    }

    /// "2026-12-21T08:05:18.749Z" → unix seconds (fraction dropped).
    static func parseTimestamp(_ s: String?) -> Int64? {
        guard let s else { return nil }
        let u = Array(s.utf8)
        guard u.count >= 19 else { return nil }
        func num(_ a: Int, _ b: Int) -> Int? {
            var v = 0
            for i in a..<b {
                let c = u[i]
                guard c >= 48 && c <= 57 else { return nil }
                v = v * 10 + Int(c - 48)
            }
            return v
        }
        guard let year = num(0, 4), let month = num(5, 7), let day = num(8, 10),
              let hour = num(11, 13), let minute = num(14, 16), let second = num(17, 19) else { return nil }
        var t = tm()
        t.tm_year = Int32(year - 1900)
        t.tm_mon = Int32(month - 1)
        t.tm_mday = Int32(day)
        t.tm_hour = Int32(hour)
        t.tm_min = Int32(minute)
        t.tm_sec = Int32(second)
        var secs = Int64(timegm(&t))
        // Honor an explicit "+HH:MM" / "-HH:MM" offset; "Z" needs nothing.
        var i = 19
        while i < u.count, u[i] != UInt8(ascii: "+"), u[i] != UInt8(ascii: "-"), u[i] != UInt8(ascii: "Z") { i += 1 }
        if i + 5 < u.count, u[i] != UInt8(ascii: "Z"), let oh = num(i + 1, i + 3), let om = num(i + 4, i + 6) {
            let offset = Int64(oh * 3600 + om * 60)
            secs += u[i] == UInt8(ascii: "+") ? -offset : offset
        }
        return secs
    }
}
