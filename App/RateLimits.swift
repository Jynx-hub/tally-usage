import Foundation

/// `rate-limits.json`: the last limits Claude Code reported to its status line.
///
/// Claude Code only shares them with a status line command, so `Tally --statusline` sits in that
/// spot, saves them here, and then runs the user's own status line if there is one.
enum RateLimitFile {
    /// Merges a status line payload into the file. A window the payload leaves out keeps its last
    /// reading, and a payload with no limits (API key billing) changes nothing. Readings an idle
    /// session is only repeating are skipped; see `LimitWindow.replaces`.
    static func record(payload: Data, to url: URL, now: Date = Date()) throws {
        guard let obj = (try? JSONSerialization.jsonObject(with: payload)) as? [String: Any],
              let fresh = obj["rate_limits"] as? [String: Any] else { return }
        let stored = Dictionary(windows(in: url).map { ($0.kind, $0) }, uniquingKeysWith: { a, _ in a })
        var windows = (try? Data(contentsOf: url))
            .flatMap { try? JSONSerialization.jsonObject(with: $0) as? [String: Any] }
            .flatMap { $0["rate_limits"] as? [String: Any] } ?? [:]
        var changed = false
        for (kind, value) in fresh {
            guard let w = value as? [String: Any], let used = w["used_percentage"] as? NSNumber,
                  let resets = w["resets_at"] as? NSNumber, let seconds = LimitWindow.seconds(for: kind),
                  resets.doubleValue > now.timeIntervalSince1970 else { continue }
            let reading = LimitWindow(kind: kind, usedPercent: used.doubleValue,
                                      resetsAt: Date(timeIntervalSince1970: resets.doubleValue),
                                      windowSeconds: seconds, capturedAt: now)
            if let old = stored[kind], !reading.replaces(old) { continue }
            windows[kind] = ["used_percentage": used, "resets_at": resets, "captured_at": now.timeIntervalSince1970]
            changed = true
        }
        guard changed else { return }
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try JSONSerialization.data(withJSONObject: ["rate_limits": windows], options: [.sortedKeys])
            .write(to: url, options: .atomic)
    }

    static func windows(in url: URL) -> [LimitWindow] {
        guard let data = try? Data(contentsOf: url) else { return [] }
        return windows(from: data)
    }

    static func windows(from data: Data, capturedAt fallback: Date = .distantPast) -> [LimitWindow] {
        guard let obj = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any],
              let limits = obj["rate_limits"] as? [String: Any] else { return [] }
        return limits.compactMap { kind, value -> LimitWindow? in
            guard let w = value as? [String: Any],
                  let seconds = LimitWindow.seconds(for: kind),
                  let used = (w["used_percentage"] as? NSNumber)?.doubleValue,
                  let resets = (w["resets_at"] as? NSNumber)?.doubleValue else { return nil }
            let captured = (w["captured_at"] as? NSNumber).map { Date(timeIntervalSince1970: $0.doubleValue) }
            return LimitWindow(kind: kind, usedPercent: used, resetsAt: Date(timeIntervalSince1970: resets),
                               windowSeconds: seconds, capturedAt: captured ?? fallback)
        }
    }
}

/// `Tally --statusline [-- command args…]`, called by Claude Code with its session JSON on stdin.
enum Statusline {
    static func run(_ args: [String]) -> Never {
        let payload = FileHandle.standardInput.readDataToEndOfFile()
        try? RateLimitFile.record(payload: payload, to: TallyFiles.rateLimits)

        if let split = args.firstIndex(of: "--"), let argv = arguments(for: Array(args[(split + 1)...])) {
            handOff(to: argv, stdin: payload)
        }
        print(line(for: payload))
        exit(0)
    }

    /// The line shown when the user has no status line of their own: "Opus 5.6 · week 62% · 5h 12%".
    static func line(for payload: Data) -> String {
        let obj = (try? JSONSerialization.jsonObject(with: payload)) as? [String: Any]
        let model = (obj?["model"] as? [String: Any])?["display_name"] as? String
        let limits = RateLimitFile.windows(from: payload)
        func part(_ kind: String, _ label: String) -> String? {
            limits.first { $0.kind == kind }.map { "\(label) \(Fmt.percent($0.usedPercent))" }
        }
        return [model, part("seven_day", "week"), part("five_hour", "5h")].compactMap { $0 }.joined(separator: " · ")
    }

    /// What to run for the words after `--`: a script and its arguments, or one quoted string of
    /// shell. Nil when there's no command, because a bare `env` would print the environment.
    static func arguments(for command: [String]) -> [String]? {
        guard command.contains(where: { !$0.isEmpty }) else { return nil }
        if command.count == 1, !FileManager.default.isExecutableFile(atPath: command[0]) {
            return ["/bin/sh", "-c", command[0]]
        }
        guard command.contains(where: { !$0.contains("=") }) else { return nil }
        return ["/usr/bin/env"] + command
    }

    /// Becomes the user's own status line command, with the same JSON on stdin. Replacing the
    /// process keeps its output, exit code and cancellation exactly as if Tally weren't there.
    private static func handOff(to command: [String], stdin payload: Data) -> Never {
        if let file = tmpfile() {
            payload.withUnsafeBytes { _ = fwrite($0.baseAddress, 1, $0.count, file) }
            fflush(file)
            lseek(fileno(file), 0, SEEK_SET)
            dup2(fileno(file), STDIN_FILENO)
        }
        var argv: [UnsafeMutablePointer<CChar>?] = command.map { strdup($0) }
        argv.append(nil)
        execv(command[0], argv)
        perror("tally: could not run the status line command")
        exit(127)
    }
}
