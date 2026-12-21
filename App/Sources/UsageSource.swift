import Foundation

/// Reads one tool's local files into usage rows.
///
/// Rows are deduplicated on their key, so reading a file twice is always safe.
protocol UsageSource {
    var tool: Tool { get }
    /// True when files only ever grow, so a pass can pick up where the last one stopped.
    /// Otherwise a changed file is read again from the start.
    var resumes: Bool { get }
    func files() -> [SourceFile]
    func fingerprint(_ path: String) -> Fingerprint?
    /// `offset` is what the last pass returned for this file, or 0.
    func read(_ file: SourceFile, from offset: Int64) -> Reading
}

struct SourceFile {
    var path: String
    var account = "main"
}

/// What a file looked like, to tell whether it has changed since the last pass.
struct Fingerprint {
    var inode: UInt64
    var size: Int64
    var mtime: Double

    init?(_ path: String) {
        var st = stat()
        guard stat(path, &st) == 0, (st.st_mode & S_IFMT) == S_IFREG else { return nil }
        inode = UInt64(st.st_ino)
        size = Int64(st.st_size)
        mtime = Double(st.st_mtimespec.tv_sec) + Double(st.st_mtimespec.tv_nsec) / 1e9
    }
}

struct Reading {
    var rows: [UsageRow] = []
    var limits: [LimitWindow] = []
    /// Where the next pass should start. Sources that read whole files leave it at 0.
    var offset: Int64 = 0
    var bytes: Int64 = 0
    /// Set when the file couldn't be read, so the next pass tries again.
    var failed = false
}

extension UsageSource {
    var resumes: Bool { false }
    func fingerprint(_ path: String) -> Fingerprint? { Fingerprint(path) }
}

enum Sources {
    static let all: [UsageSource] = [ClaudeSource(), CodexSource(), GeminiSource(), OpenCodeSource(), CopilotSource()]

    static var home: URL { URL(fileURLWithPath: NSHomeDirectory()) }

    /// `~/<name>` and every `~/<name>-*`, the usual way to keep several accounts apart.
    static func homes(_ name: String) -> [(account: String, dir: URL)] {
        let extra = ((try? FileManager.default.contentsOfDirectory(atPath: home.path)) ?? [])
            .filter { $0.hasPrefix(name + "-") }.sorted()
        return [("main", home.appendingPathComponent(name))]
            + extra.map { (String($0.dropFirst(name.count + 1)), home.appendingPathComponent($0)) }
    }

    /// Every file under `dir` whose name ends in one of `suffixes`. Empty when `dir` doesn't exist.
    static func walk(_ dir: URL, suffixes: [String]) -> [String] {
        guard let walker = FileManager.default.enumerator(at: dir, includingPropertiesForKeys: nil, options: [.skipsHiddenFiles]) else { return [] }
        return walker.compactMap { ($0 as? URL)?.path }.filter { path in suffixes.contains { path.hasSuffix($0) } }
    }
}

/// Loose reads from parsed JSON: logs change between versions, so a missing or odd value is 0 or nil.
extension Dictionary where Key == String, Value == Any {
    func int(_ key: String) -> Int64 { Swift.max((self[key] as? NSNumber)?.int64Value ?? 0, 0) }
    func double(_ key: String) -> Double? { (self[key] as? NSNumber)?.doubleValue }
    func dict(_ key: String) -> [String: Any]? { self[key] as? [String: Any] }
    func string(_ key: String) -> String? {
        guard let s = self[key] as? String, !s.isEmpty else { return nil }
        return s
    }
}
