import CoreGraphics
import Foundation

/// Hippo's mark: the head of the reading hippo from the app icon (round glasses, dot pupils, arched nostrils).
/// One geometry for the app icon (`headPath`, icon-tile coordinates) and for the single-colour mark used as in-app
/// logo and menu bar template (`path(in:)`, glasses and pupils cut out).
public enum HippoMark {
    static func ellipse(_ cx: CGFloat, _ cy: CGFloat, _ rx: CGFloat, _ ry: CGFloat) -> CGPath {
        CGPath(ellipseIn: CGRect(x: cx - rx, y: cy - ry, width: 2 * rx, height: 2 * ry), transform: nil)
    }

    /// Head in icon-tile coordinates (0…1, y pointing down): one smooth outline, narrower dome, wide cheeks.
    public static func headPath() -> CGPath {
        let right: [CGPoint] = [(0.5, 0.115), (0.588, 0.124), (0.664, 0.158), (0.718, 0.218), (0.748, 0.298), (0.766, 0.388),
                                (0.784, 0.470), (0.786, 0.548), (0.742, 0.602), (0.632, 0.628)].map { CGPoint(x: $0.0, y: $0.1) }
        let bottom = CGPoint(x: 0.5, y: 0.634)
        let left = right.dropFirst().reversed().map { CGPoint(x: 1 - $0.x, y: $0.y) }
        return smoothClosedPath(right + [bottom] + left)
    }

    /// Closed Catmull-Rom spline through `pts`.
    static func smoothClosedPath(_ pts: [CGPoint]) -> CGPath {
        let n = pts.count
        let p = CGMutablePath()
        p.move(to: pts[0])
        for i in 0..<n {
            let p0 = pts[(i - 1 + n) % n], p1 = pts[i], p2 = pts[(i + 1) % n], p3 = pts[(i + 2) % n]
            p.addCurve(to: p2, control1: CGPoint(x: p1.x + (p2.x - p0.x) / 6, y: p1.y + (p2.y - p0.y) / 6),
                       control2: CGPoint(x: p2.x - (p3.x - p1.x) / 6, y: p2.y - (p3.y - p1.y) / 6))
        }
        p.closeSubpath()
        return p
    }

    /// The single-colour mark scaled into `rect` (y down). `detailed: false` drops the nostrils for tiny sizes.
    public static func path(in rect: CGRect, detailed: Bool = true) -> CGPath {
        // Head region of the icon (x 0.20…0.80, y 0.06…0.66) → rect.
        var t = CGAffineTransform(translationX: rect.minX, y: rect.minY)
            .scaledBy(x: rect.width / 0.60, y: rect.height / 0.60)
            .translatedBy(x: -0.20, y: -0.06)
        let base = tilePath(detailed: detailed)
        return base.copy(using: &t) ?? base
    }

    /// Mark in icon-tile coordinates.
    static func tilePath(detailed: Bool) -> CGPath {
        let silhouette = headPath()
            .union(ellipse(0.307, 0.165, 0.060, 0.058))
            .union(ellipse(0.693, 0.165, 0.060, 0.058))
        let rimWidth: CGFloat = detailed ? 0.022 : 0.03
        let rims = CGMutablePath()
        rims.addPath(ellipse(0.394, 0.327, 0.081, 0.081))
        rims.addPath(ellipse(0.606, 0.327, 0.081, 0.081))
        rims.move(to: CGPoint(x: 0.473, y: 0.318)); rims.addQuadCurve(to: CGPoint(x: 0.527, y: 0.318), control: CGPoint(x: 0.5, y: 0.296))
        var holes = rims.copy(strokingWithWidth: rimWidth, lineCap: .round, lineJoin: .round, miterLimit: 1)
            .union(ellipse(0.398, 0.334, 0.022, 0.022))
            .union(ellipse(0.602, 0.334, 0.022, 0.022))
        if detailed {
            let nostrils = CGMutablePath()
            for x in [0.423, 0.577] as [CGFloat] {
                nostrils.move(to: CGPoint(x: x - 0.030, y: 0.462)); nostrils.addQuadCurve(to: CGPoint(x: x + 0.030, y: 0.462), control: CGPoint(x: x, y: 0.428))
            }
            holes = holes.union(nostrils.copy(strokingWithWidth: 0.02, lineCap: .round, lineJoin: .round, miterLimit: 1))
        }
        return silhouette.subtracting(holes)
    }
}
