import SwiftUI

/// Tally's mark: four strokes and a slash, the way you count to five on paper. Drawn on a 24×24 grid.
struct TallyMark: Shape {
    static let bars: [CGFloat] = [4.5, 9.5, 14.5, 19.5]

    func path(in rect: CGRect) -> Path {
        let s = min(rect.width, rect.height) / 24
        let transform = CGAffineTransform(translationX: rect.midX - 12 * s, y: rect.midY - 12 * s).scaledBy(x: s, y: s)
        var lines = Path()
        for x in Self.bars {
            lines.move(to: CGPoint(x: x, y: 3.5))
            lines.addLine(to: CGPoint(x: x, y: 20.5))
        }
        lines.move(to: CGPoint(x: 1.5, y: 16.5))
        lines.addLine(to: CGPoint(x: 22.5, y: 7.5))
        return lines.strokedPath(StrokeStyle(lineWidth: 2.2, lineCap: .round)).applying(transform)
    }
}
