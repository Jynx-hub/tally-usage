import Foundation

/// Gemini CLI chats: `~/.gemini/tmp/<project>/chats/**/*.jsonl`, or `.json` from older versions.
struct GeminiSource: UsageSource {
    let tool = Tool.gemini
    /// A folder to read instead of `~/.gemini/tmp`; the tests set this.
    var root: URL?

    func files() -> [SourceFile] {
        Sources.walk(root ?? Sources.home.appendingPathComponent(".gemini/tmp"), suffixes: [".jsonl", ".json"])
            .filter { $0.contains("/chats/") }
            .map { SourceFile(path: $0) }
    }

    private static let needles = [Array("\"tokens\"".utf8)]

    func read(_ file: SourceFile, from _: Int64) -> Reading {
        if file.path.hasSuffix(".jsonl") {
            // One message per line. An updated message is written again under the same ID.
            var rows: [UsageRow] = []
            let read = LineReader.read(path: file.path, from: 0, needles: Self.needles) { p, len, _ in
                guard let line = LineReader.jsonObject(p, len) else { return }
                // Changes to the whole chat repeat its messages inside "$set".
                let messages = line.dict("$set")?["messages"] as? [[String: Any]] ?? [line]
                rows += messages.compactMap(Self.row)
            }
            guard let read else { return Reading(failed: true) }
            return Reading(rows: rows, bytes: read.bytes)
        }
        guard let data = FileManager.default.contents(atPath: file.path) else { return Reading(failed: true) }
        let chat = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any]
        let messages = chat?["messages"] as? [[String: Any]] ?? []
        return Reading(rows: messages.compactMap(Self.row), bytes: Int64(data.count))
    }

    static func row(from message: [String: Any]) -> UsageRow? {
        guard message["type"] as? String == "gemini", let tokens = message.dict("tokens"),
              let id = message.string("id"), let model = message.string("model"),
              let ts = Timestamp.seconds(message.string("timestamp")) else { return nil }
        // Cached tokens are part of the input. Thinking is billed as output, tool results as input.
        let cached = tokens.int("cached")
        let input = max(tokens.int("input") - cached, 0) + tokens.int("tool")
        let output = tokens.int("output") + tokens.int("thoughts")
        guard input + output + cached > 0 else { return nil }
        return UsageRow(tool: .gemini, key: "gemini:\(id)", ts: ts, account: "main", model: model, speed: "standard",
                        input: input, output: output, cc5m: 0, cc1h: 0, cacheRead: cached, session: "", project: "")
    }
}
