import SwiftUI
import CoreText

/// House style: paper, ink, burnt orange. Dark follows the system.
struct Palette {
    let paper: Color
    let ink: Color
    let muted: Color
    let line: Color
    let accent: Color
    let track: Color
    let bar: Color

    static let light = Palette(
        paper: Color(hex: 0xFAF7F2), ink: Color(hex: 0x1F1B16), muted: Color(hex: 0x6D655B),
        line: Color(hex: 0xE6DFD4), accent: Color(hex: 0xC2410C), track: Color(hex: 0xECE5DA),
        bar: Color(hex: 0xC9BEAF))

    static let dark = Palette(
        paper: Color(hex: 0x15120F), ink: Color(hex: 0xF4EFE7), muted: Color(hex: 0xA99F93),
        line: Color(hex: 0x342E27), accent: Color(hex: 0xEA6A2A), track: Color(hex: 0x2B2620),
        bar: Color(hex: 0x5E544A))

    static func of(_ scheme: ColorScheme) -> Palette { scheme == .dark ? .dark : .light }
}

extension Color {
    init(hex: UInt32) {
        self.init(.sRGB,
                  red: Double((hex >> 16) & 0xFF) / 255,
                  green: Double((hex >> 8) & 0xFF) / 255,
                  blue: Double(hex & 0xFF) / 255,
                  opacity: 1)
    }
}

enum TallyFont {
    static let family = "Schibsted Grotesk"
    private static var registered = false

    /// Registers the bundled variable font for this process (app or widget extension).
    static func register() {
        guard !registered else { return }
        registered = true
        if let url = Bundle.main.url(forResource: "SchibstedGrotesk", withExtension: "ttf") {
            CTFontManagerRegisterFontsForURL(url as CFURL, .process, nil)
        }
    }

    static func ui(_ size: CGFloat, _ weight: Font.Weight = .regular) -> Font {
        .custom(family, size: size).weight(weight)
    }
}

struct WidgetBackground: View {
    @Environment(\.colorScheme) private var scheme
    var body: some View { Palette.of(scheme).paper }
}
