import Foundation

/// A coding tool Tally reads, in the order its tabs appear.
///
/// To add one: a case here, its logo in Shared/Logos.xcassets, a `UsageSource` in App/Sources,
/// and its models in App/pricing.json.
enum Tool: String, Codable, CaseIterable, Identifiable {
    case claude, codex, gemini, opencode, copilot

    var id: String { rawValue }

    var name: String {
        switch self {
        case .claude: return "Claude"
        case .codex: return "Codex"
        case .gemini: return "Gemini"
        case .opencode: return "OpenCode"
        case .copilot: return "Copilot"
        }
    }

    /// The image's name in Shared/Logos.xcassets.
    var logo: String { "logo-" + rawValue }
}
