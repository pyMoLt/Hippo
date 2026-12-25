import SwiftUI

/// Poses of Hippo's hand-drawn, anime-inspired vector mascot (consistent with AppIcon_1024.png).
public enum HippoMascotPose {
    /// Friendly welcome with open study book, golden bookmark and soft sparkles.
    case welcome
    /// Curious pose holding a round magnifying glass for zero-result states.
    case searching
    /// Reading pose behind an open study book with small book stack beside it.
    case reading
}

/// Drawn, anime-inspired cute Hippo mascot vector artwork (warm taupe coat, glossy eyes,
/// rosy cheeks, round wire glasses, hand-drawn espresso outlines, soft accent halo).
public struct HippoMascotView: View {
    public var pose: HippoMascotPose
    public var size: CGFloat
    @Environment(\.flowTheme) private var theme

    public init(pose: HippoMascotPose = .welcome, size: CGFloat = 96) {
        self.pose = pose
        self.size = size
    }

    public var body: some View {
        Canvas { ctx, canvasSize in
            let s = min(canvasSize.width, canvasSize.height) / 100.0
            let ox = (canvasSize.width - 100 * s) / 2
            let oy = (canvasSize.height - 100 * s) / 2
            ctx.translateBy(x: ox, y: oy)
            ctx.scaleBy(x: s, y: s)

            let outline = Color(red: 0.34, green: 0.27, blue: 0.24)
            let coatLight = Color(red: 0.80, green: 0.75, blue: 0.73)
            let coatMid = Color(red: 0.74, green: 0.68, blue: 0.66)
            let snoutFill = Color(red: 0.90, green: 0.85, blue: 0.83)
            let earInner = Color(red: 0.86, green: 0.72, blue: 0.72)
            let blush = Color(red: 0.94, green: 0.58, blue: 0.62, opacity: 0.42)
            let paper = Color(red: 0.98, green: 0.92, blue: 0.78)
            let paperShade = Color(red: 0.93, green: 0.84, blue: 0.66)
            let bookmark = Color(red: 0.92, green: 0.67, blue: 0.28)
            let stroke = StrokeStyle(lineWidth: 2.5, lineCap: .round, lineJoin: .round)

            // 1. Soft pastel halo circle behind mascot
            let haloRect = CGRect(x: 6, y: 6, width: 88, height: 88)
            let halo = Path(ellipseIn: haloRect)
            ctx.fill(
                halo,
                with: .radialGradient(
                    Gradient(colors: [theme.accent.opacity(0.24), theme.companion.opacity(0.11), theme.accent.opacity(0.02)]),
                    center: CGPoint(x: 50, y: 48),
                    startRadius: 8,
                    endRadius: 46
                )
            )
            ctx.stroke(halo, with: .color(theme.accent.opacity(0.16)), lineWidth: 1.0)

            // 2. Cute round ears
            for (cx, cy, rot) in [(31.5, 22.5, -0.35), (68.5, 22.5, 0.35)] {
                ctx.drawLayer { layer in
                    layer.translateBy(x: cx, y: cy)
                    layer.rotate(by: .radians(rot))
                    let ear = Path(ellipseIn: CGRect(x: -7.5, y: -7.0, width: 15, height: 14))
                    layer.fill(ear, with: .color(coatMid))
                    layer.stroke(ear, with: .color(outline), style: stroke)
                    let inner = Path(ellipseIn: CGRect(x: -4.0, y: -3.5, width: 8, height: 7))
                    layer.fill(inner, with: .color(earInner))
                }
            }

            // 3. Soft pear-shaped anime Hippo head & upper body
            var head = Path()
            head.move(to: CGPoint(x: 50, y: 17))
            head.addCurve(to: CGPoint(x: 74, y: 40), control1: CGPoint(x: 66, y: 17), control2: CGPoint(x: 72, y: 27))
            head.addCurve(to: CGPoint(x: 77, y: 61), control1: CGPoint(x: 77, y: 49), control2: CGPoint(x: 79, y: 55))
            head.addCurve(to: CGPoint(x: 50, y: 74), control1: CGPoint(x: 75, y: 70), control2: CGPoint(x: 64, y: 74))
            head.addCurve(to: CGPoint(x: 23, y: 61), control1: CGPoint(x: 36, y: 74), control2: CGPoint(x: 25, y: 70))
            head.addCurve(to: CGPoint(x: 26, y: 40), control1: CGPoint(x: 21, y: 55), control2: CGPoint(x: 23, y: 49))
            head.addCurve(to: CGPoint(x: 50, y: 17), control1: CGPoint(x: 28, y: 27), control2: CGPoint(x: 34, y: 17))
            head.closeSubpath()

            ctx.fill(
                head,
                with: .linearGradient(
                    Gradient(colors: [coatLight, coatMid]),
                    startPoint: CGPoint(x: 50, y: 18),
                    endPoint: CGPoint(x: 50, y: 74)
                )
            )
            ctx.stroke(head, with: .color(outline), style: stroke)

            // 4. Lighter soft snout cushion
            let snout = Path(roundedRect: CGRect(x: 28, y: 43, width: 44, height: 24), cornerRadius: 12)
            ctx.fill(snout, with: .color(snoutFill))

            // 5. Rosy anime cheeks
            ctx.fill(Path(ellipseIn: CGRect(x: 26.5, y: 45.5, width: 10, height: 6)), with: .color(blush))
            ctx.fill(Path(ellipseIn: CGRect(x: 63.5, y: 45.5, width: 10, height: 6)), with: .color(blush))

            // 6. Big glossy anime eyes (slightly tilted inward with bright specular highlights)
            let eyePositions: [CGPoint] = [CGPoint(x: 40, y: 37.5), CGPoint(x: 60, y: 37.5)]
            for pos in eyePositions {
                let iris = Path(ellipseIn: CGRect(x: pos.x - 3.6, y: pos.y - 4.1, width: 7.2, height: 8.2))
                ctx.fill(iris, with: .color(outline))
                // Primary anime highlight
                let hi1 = Path(ellipseIn: CGRect(x: pos.x - 1.9, y: pos.y - 2.7, width: 2.5, height: 2.5))
                ctx.fill(hi1, with: .color(.white))
                // Secondary micro-sparkle highlight
                let hi2 = Path(ellipseIn: CGRect(x: pos.x + 0.6, y: pos.y + 0.6, width: 1.3, height: 1.3))
                ctx.fill(hi2, with: .color(.white.opacity(0.85)))
            }

            // 7. Round wire glasses (signature Hippo detail)
            let lensL = Path(ellipseIn: CGRect(x: 31, y: 29, width: 17.5, height: 17.5))
            let lensR = Path(ellipseIn: CGRect(x: 51.5, y: 29, width: 17.5, height: 17.5))
            ctx.fill(lensL, with: .color(.white.opacity(0.18)))
            ctx.fill(lensR, with: .color(.white.opacity(0.18)))
            ctx.stroke(lensL, with: .color(outline), style: StrokeStyle(lineWidth: 2.1, lineCap: .round))
            ctx.stroke(lensR, with: .color(outline), style: StrokeStyle(lineWidth: 2.1, lineCap: .round))

            // Bridge & temple arms
            var bridge = Path()
            bridge.move(to: CGPoint(x: 48.3, y: 36.8))
            bridge.addQuadCurve(to: CGPoint(x: 51.7, y: 36.8), control: CGPoint(x: 50.0, y: 34.4))
            bridge.move(to: CGPoint(x: 31.0, y: 36.5))
            bridge.addLine(to: CGPoint(x: 27.2, y: 35.4))
            bridge.move(to: CGPoint(x: 69.0, y: 36.5))
            bridge.addLine(to: CGPoint(x: 72.8, y: 35.4))
            ctx.stroke(bridge, with: .color(outline), style: StrokeStyle(lineWidth: 2.0, lineCap: .round))

            // 8. Cute arched nostrils & tiny smile
            var nose = Path()
            nose.move(to: CGPoint(x: 40.5, y: 52.5))
            nose.addQuadCurve(to: CGPoint(x: 45.5, y: 52.5), control: CGPoint(x: 43.0, y: 49.0))
            nose.move(to: CGPoint(x: 54.5, y: 52.5))
            nose.addQuadCurve(to: CGPoint(x: 59.5, y: 52.5), control: CGPoint(x: 57.0, y: 49.0))
            ctx.stroke(nose, with: .color(outline), style: StrokeStyle(lineWidth: 2.2, lineCap: .round))

            var smile = Path()
            smile.move(to: CGPoint(x: 46.5, y: 57.0))
            smile.addQuadCurve(to: CGPoint(x: 53.5, y: 57.0), control: CGPoint(x: 50.0, y: 60.2))
            ctx.stroke(smile, with: .color(outline.opacity(0.85)), style: StrokeStyle(lineWidth: 1.7, lineCap: .round))

            // 9. Pose-specific props & paws
            switch pose {
            case .welcome, .reading:
                drawOpenBook(in: &ctx, paper: paper, paperShade: paperShade, bookmark: bookmark, outline: outline, stroke: stroke)
                drawPaws(in: &ctx, coatMid: coatMid, outline: outline, stroke: stroke)
                if pose == .welcome {
                    drawSparkle(in: &ctx, center: CGPoint(x: 84, y: 20), radius: 5.5, color: theme.accent)
                    drawSparkle(in: &ctx, center: CGPoint(x: 16, y: 28), radius: 3.8, color: bookmark)
                } else {
                    // Little stacked mini books accent on side
                    let b1 = Path(roundedRect: CGRect(x: 76, y: 74, width: 15, height: 5.5), cornerRadius: 2)
                    let b2 = Path(roundedRect: CGRect(x: 78, y: 68.5, width: 12, height: 5.5), cornerRadius: 2)
                    ctx.fill(b1, with: .color(theme.accent.opacity(0.75)))
                    ctx.stroke(b1, with: .color(outline), lineWidth: 1.6)
                    ctx.fill(b2, with: .color(bookmark.opacity(0.9)))
                    ctx.stroke(b2, with: .color(outline), lineWidth: 1.6)
                }

            case .searching:
                // Left paw resting, right paw holding a cute round magnifying glass
                let leftPaw = Path(ellipseIn: CGRect(x: 22, y: 65, width: 13, height: 15))
                ctx.fill(leftPaw, with: .color(coatMid))
                ctx.stroke(leftPaw, with: .color(outline), style: stroke)

                // Magnifying glass handle & lens
                var handle = Path()
                handle.move(to: CGPoint(x: 74, y: 72))
                handle.addLine(to: CGPoint(x: 84, y: 84))
                ctx.stroke(handle, with: .color(outline), style: StrokeStyle(lineWidth: 4.5, lineCap: .round))
                ctx.stroke(handle, with: .color(bookmark), style: StrokeStyle(lineWidth: 2.0, lineCap: .round))

                let glass = Path(ellipseIn: CGRect(x: 56, y: 54, width: 22, height: 22))
                ctx.fill(glass, with: .color(theme.accent.opacity(0.18)))
                ctx.stroke(glass, with: .color(outline), style: stroke)

                var glint = Path()
                glint.move(to: CGPoint(x: 61, y: 61))
                glint.addQuadCurve(to: CGPoint(x: 66, y: 58), control: CGPoint(x: 62.5, y: 58))
                ctx.stroke(glint, with: .color(.white.opacity(0.9)), style: StrokeStyle(lineWidth: 1.8, lineCap: .round))

                let rightPaw = Path(ellipseIn: CGRect(x: 67, y: 68, width: 12.5, height: 13.5))
                ctx.fill(rightPaw, with: .color(coatMid))
                ctx.stroke(rightPaw, with: .color(outline), style: stroke)

                drawSparkle(in: &ctx, center: CGPoint(x: 19, y: 24), radius: 4.2, color: theme.accent)
            }
        }
        .frame(width: size, height: size)
        .accessibilityHidden(true)
    }

    private func drawOpenBook(
        in ctx: inout GraphicsContext,
        paper: Color,
        paperShade: Color,
        bookmark: Color,
        outline: Color,
        stroke: StrokeStyle
    ) {
        var leftPage = Path()
        leftPage.move(to: CGPoint(x: 50, y: 65))
        leftPage.addQuadCurve(to: CGPoint(x: 27, y: 62.5), control: CGPoint(x: 39, y: 61))
        leftPage.addLine(to: CGPoint(x: 27, y: 83))
        leftPage.addQuadCurve(to: CGPoint(x: 50, y: 88), control: CGPoint(x: 39, y: 83.5))
        leftPage.closeSubpath()

        var rightPage = Path()
        rightPage.move(to: CGPoint(x: 50, y: 65))
        rightPage.addQuadCurve(to: CGPoint(x: 73, y: 62.5), control: CGPoint(x: 61, y: 61))
        rightPage.addLine(to: CGPoint(x: 73, y: 83))
        rightPage.addQuadCurve(to: CGPoint(x: 50, y: 88), control: CGPoint(x: 61, y: 83.5))
        rightPage.closeSubpath()

        ctx.fill(leftPage, with: .linearGradient(Gradient(colors: [paper, paperShade]), startPoint: CGPoint(x: 38, y: 62), endPoint: CGPoint(x: 38, y: 88)))
        ctx.fill(rightPage, with: .linearGradient(Gradient(colors: [paper, paperShade]), startPoint: CGPoint(x: 62, y: 62), endPoint: CGPoint(x: 62, y: 88)))
        ctx.stroke(leftPage, with: .color(outline), style: stroke)
        ctx.stroke(rightPage, with: .color(outline), style: stroke)

        // Golden bookmark ribbon on the right page
        var ribbon = Path()
        ribbon.move(to: CGPoint(x: 58, y: 63.2))
        ribbon.addLine(to: CGPoint(x: 63.2, y: 62.8))
        ribbon.addLine(to: CGPoint(x: 63.2, y: 74.5))
        ribbon.addLine(to: CGPoint(x: 60.6, y: 72.0))
        ribbon.addLine(to: CGPoint(x: 58.0, y: 74.5))
        ribbon.closeSubpath()
        ctx.fill(ribbon, with: .color(bookmark))
        ctx.stroke(ribbon, with: .color(outline), style: StrokeStyle(lineWidth: 1.8, lineCap: .round, lineJoin: .round))
    }

    private func drawPaws(
        in ctx: inout GraphicsContext,
        coatMid: Color,
        outline: Color,
        stroke: StrokeStyle
    ) {
        let lp = Path(ellipseIn: CGRect(x: 20, y: 67, width: 12.5, height: 14.5))
        let rp = Path(ellipseIn: CGRect(x: 67.5, y: 67, width: 12.5, height: 14.5))
        ctx.fill(lp, with: .color(coatMid))
        ctx.stroke(lp, with: .color(outline), style: stroke)
        ctx.fill(rp, with: .color(coatMid))
        ctx.stroke(rp, with: .color(outline), style: stroke)
    }

    private func drawSparkle(in ctx: inout GraphicsContext, center: CGPoint, radius r: CGFloat, color: Color) {
        var star = Path()
        star.move(to: CGPoint(x: center.x, y: center.y - r))
        star.addQuadCurve(to: CGPoint(x: center.x + r, y: center.y), control: center)
        star.addQuadCurve(to: CGPoint(x: center.x, y: center.y + r), control: center)
        star.addQuadCurve(to: CGPoint(x: center.x - r, y: center.y), control: center)
        star.addQuadCurve(to: CGPoint(x: center.x, y: center.y - r), control: center)
        star.closeSubpath()
        ctx.fill(star, with: .color(color))
    }
}
