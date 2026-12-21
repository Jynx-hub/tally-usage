import Foundation

struct ScanStats {
    var filesSeen = 0
    var filesRead = 0
    var bytesRead: Int64 = 0
    var rows = 0
}

/// Runs every source over its files, reading only those that changed since the last pass.
final class Scanner {
    let store: Store

    init(store: Store) {
        self.store = store
    }

    private struct Work {
        let source: UsageSource
        let file: SourceFile
        let print: Fingerprint
        let start: Int64
        /// Bytes that are new to Tally, for the progress shown on a first pass.
        let fresh: Int64
    }

    func scan(sources: [UsageSource], progress: (Double) -> Void = { _ in }) -> ScanStats {
        let known = store.fileStates()
        var stats = ScanStats()
        var work: [Work] = []

        for source in sources {
            for file in source.files() {
                guard let print = source.fingerprint(file.path) else { continue }
                stats.filesSeen += 1
                var start: Int64 = 0
                if let k = known[file.path], k.inode == print.inode {
                    // A growing file is unchanged when its size is. One that gets rewritten may not be.
                    if k.size == print.size && (source.resumes || k.mtime == print.mtime) { continue }
                    // Same file grown: resume. Replaced or truncated: start over (dedupe makes that safe).
                    if !source.resumes || print.size >= k.offset { start = k.offset }
                }
                let isRepeat = !source.resumes && known[file.path] != nil
                work.append(Work(source: source, file: file, print: print, start: start,
                                 fresh: isRepeat ? 0 : max(print.size - start, 0)))
            }
        }

        let total = max(work.reduce(Int64(0)) { $0 + $1.fresh }, 1)
        let reportProgress = total > 256 << 20
        let lock = NSLock()
        var done: Int64 = 0
        var lastReported = 0.0
        var pendingRows: [UsageRow] = []
        var pendingFiles: [FileState] = []
        var pendingLimits: [LimitWindow] = []

        DispatchQueue.concurrentPerform(iterations: work.count) { i in
            let w = work[i]
            // One file's temporaries are freed before the next: this closure's threads never drain a pool.
            let reading = autoreleasepool { w.source.read(w.file, from: w.start) }
            lock.lock()
            pendingRows.append(contentsOf: reading.rows)
            pendingLimits.append(contentsOf: reading.limits)
            if !reading.failed {
                pendingFiles.append(FileState(path: w.file.path, inode: w.print.inode, size: w.print.size,
                                              mtime: w.print.mtime, offset: reading.offset))
            }
            stats.filesRead += 1
            stats.bytesRead += reading.bytes
            stats.rows += reading.rows.count
            done += w.fresh
            if pendingRows.count >= 20_000 || pendingFiles.count >= 250 {
                store.commit(rows: pendingRows, files: pendingFiles, limits: pendingLimits)
                pendingRows.removeAll(keepingCapacity: true)
                pendingFiles.removeAll(keepingCapacity: true)
                pendingLimits.removeAll(keepingCapacity: true)
            }
            let fraction = Double(done) / Double(total)
            if reportProgress && fraction - lastReported >= 0.01 {
                lastReported = fraction
                progress(fraction)
            }
            lock.unlock()
        }
        store.commit(rows: pendingRows, files: pendingFiles, limits: pendingLimits)
        return stats
    }
}
