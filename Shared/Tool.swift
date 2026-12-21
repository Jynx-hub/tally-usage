import Foundation

/// A coding tool Tally reads, in the order its tabs appear.
///
/// To add one: a case here, a `UsageSource` in App/Sources, and its models in App/pricing.json.
enum Tool: String, Codable, CaseIterable, Identifiable {
    case claude, codex

    var id: String { rawValue }

    var name: String {
        switch self {
        case .claude: return "Claude"
        case .codex: return "Codex"
        }
    }
}
