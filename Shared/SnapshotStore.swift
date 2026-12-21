import Foundation

/// Tally's data folder: `~/Library/Application Support/Tally`.
///
/// The app writes here and the widget reads. The widget is sandboxed, so its entitlements carry a
/// read-only exception for exactly this folder. That works with ad hoc signing, unlike an app
/// group, which needs an Apple developer team.
enum TallyFiles {
    /// `TALLY_DATA_DIR` points command-line runs at another folder, to try something out without
    /// touching your real history.
    static let dir: URL = ProcessInfo.processInfo.environment["TALLY_DATA_DIR"].map { URL(fileURLWithPath: $0) }
        ?? home.appendingPathComponent("Library/Application Support/Tally")

    static var snapshot: URL { dir.appendingPathComponent("snapshot.json") }
    static var database: URL { dir.appendingPathComponent("usage.sqlite") }
    static var priceOverrides: URL { dir.appendingPathComponent("price-overrides.json") }
    static var rateLimits: URL { dir.appendingPathComponent("rate-limits.json") }

    /// Inside the sandbox NSHomeDirectory() is the widget's own container, so ask the user database.
    private static var home: URL {
        if ProcessInfo.processInfo.environment["APP_SANDBOX_CONTAINER_ID"] != nil,
           let entry = getpwuid(getuid()), let path = entry.pointee.pw_dir {
            return URL(fileURLWithPath: String(cString: path))
        }
        return URL(fileURLWithPath: NSHomeDirectory())
    }
}

/// Reads and writes the snapshot that the popover and the widget draw.
enum SnapshotStore {
    static func load() -> Snapshot? {
        guard let data = try? Data(contentsOf: TallyFiles.snapshot) else { return nil }
        return try? decoder.decode(Snapshot.self, from: data)
    }

    static func save(_ snapshot: Snapshot) throws {
        try FileManager.default.createDirectory(at: TallyFiles.dir, withIntermediateDirectories: true)
        try encoder.encode(snapshot).write(to: TallyFiles.snapshot, options: .atomic)
    }

    static let encoder: JSONEncoder = {
        let e = JSONEncoder()
        e.dateEncodingStrategy = .secondsSince1970
        e.outputFormatting = [.sortedKeys]
        return e
    }()

    static let decoder: JSONDecoder = {
        let d = JSONDecoder()
        d.dateDecodingStrategy = .secondsSince1970
        return d
    }()
}
