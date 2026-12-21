import SwiftUI
import WidgetKit

/// A tool's own logo, in its own colors. The art is in Shared/Logos.xcassets.
struct ToolLogo: View {
    let tool: Tool
    var size: CGFloat = 14

    var body: some View {
        image.scaledToFit().frame(width: size, height: size).accessibilityHidden(true)
    }

    @ViewBuilder private var image: some View {
        // Tinted widgets flatten a picture to its outline unless it opts to keep its shades.
        if #available(macOS 15, *) {
            Image(tool.logo).resizable().widgetAccentedRenderingMode(.desaturated)
        } else {
            Image(tool.logo).resizable()
        }
    }
}

/// A tool's logo and then a label, for rows where several tools sit together.
struct ToolLabel: View {
    let tool: Tool
    let text: String
    var logoSize: CGFloat = 14

    var body: some View {
        HStack(spacing: 5) {
            ToolLogo(tool: tool, size: logoSize)
            Text(text).lineLimit(1)
        }
    }
}
