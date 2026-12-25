import CoreGraphics
import ImageIO
import UniformTypeIdentifiers
import XCTest
@testable import HippoCore

/// Renders the app icon: a reading hippo (round glasses, open book with a bookmark ribbon) in a flat style with a
/// dark brown outline on lavender.
///   HIPPO_RENDER_ICON=<output.png> swift test --filter AppIconRenderer          → 1024 px master
///   HIPPO_RENDER_ICON_SHEET=<dir> swift test --filter AppIconRenderer           → icon_<size>.png for every size + sheet.png
/// then regenerate `Resources/AppIcon.icns` (see Scripts/build-app.sh, step 2).
final class AppIconRenderer: XCTestCase {
    static let sizes = [1024, 512, 256, 128, 64, 32, 16]

    func testRenderAppIcon() throws {
        let env = ProcessInfo.processInfo.environment
        if let dir = env["HIPPO_RENDER_ICON_SHEET"] {
            var images: [CGImage] = []
            for size in Self.sizes {
                let img = try HippoIconPainter.render(size: size)
                try write(img, to: "\(dir)/icon_\(size).png")
                images.append(img)
            }
            try write(try HippoIconPainter.sheet(images), to: "\(dir)/sheet.png")
            return
        }
        guard let out = env["HIPPO_RENDER_ICON"] else { throw XCTSkip("icon render not requested") }
        try write(try HippoIconPainter.render(size: 1024), to: out)
    }

    private func write(_ image: CGImage, to path: String) throws {
        let dest = try XCTUnwrap(CGImageDestinationCreateWithURL(URL(fileURLWithPath: path) as CFURL, UTType.png.identifier as CFString, 1, nil))
        CGImageDestinationAddImage(dest, image, nil)
        XCTAssertTrue(CGImageDestinationFinalize(dest))
    }
}

enum HippoIconPainter {
    static func rgb(_ r: CGFloat, _ g: CGFloat, _ b: CGFloat, _ a: CGFloat = 1) -> CGColor { CGColor(red: r, green: g, blue: b, alpha: a) }

    // Palette.
    static let ink = rgb(0.29, 0.21, 0.19)          // outline, rims, pupils
    static let background = rgb(0.64, 0.65, 0.80)   // lavender tile
    static let fur = rgb(0.67, 0.60, 0.57)          // taupe
    static let furLight = rgb(0.74, 0.67, 0.64)
    static let muzzle = rgb(0.85, 0.76, 0.73)       // pinkish beige
    static let page = rgb(0.96, 0.88, 0.71)         // cream
    static let pageShade = rgb(0.92, 0.82, 0.63)
    static let cover = rgb(0.84, 0.72, 0.55)        // tan
    static let ribbon = rgb(0.89, 0.65, 0.30)       // orange

    /// Draws into a y-down box where (0, 0)…(1, 1) is the icon tile (the rounded square).
    static func render(size: Int) throws -> CGImage {
        let space = CGColorSpace(name: CGColorSpace.displayP3)!
        guard let ctx = CGContext(data: nil, width: size, height: size, bitsPerComponent: 8, bytesPerRow: 0, space: space,
                                  bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { throw CocoaError(.featureUnsupported) }
        let px = CGFloat(size)
        // macOS icon grid: 824/1024 tile, centred.
        let tileSize = px * 824 / 1024, inset = px * 100 / 1024
        ctx.translateBy(x: 0, y: px); ctx.scaleBy(x: 1, y: -1)
        ctx.setLineCap(.round); ctx.setLineJoin(.round)

        let tile = CGRect(x: inset, y: inset, width: tileSize, height: tileSize)
        let squircle = CGPath(roundedRect: tile, cornerWidth: tileSize * 0.225, cornerHeight: tileSize * 0.225, transform: nil)
        ctx.saveGState()
        ctx.setShadow(offset: CGSize(width: 0, height: px * 0.012), blur: px * 0.03, color: rgb(0.05, 0.05, 0.12, 0.30))
        ctx.addPath(squircle); ctx.setFillColor(background); ctx.fillPath()
        ctx.restoreGState()

        ctx.saveGState()
        ctx.addPath(squircle); ctx.clip()
        // Very soft vertical light on the tile.
        let tileGrad = CGGradient(colorsSpace: space, colors: [rgb(1, 1, 1, 0.10), rgb(1, 1, 1, 0)] as CFArray, locations: [0, 1])!
        ctx.drawLinearGradient(tileGrad, start: CGPoint(x: 0, y: tile.minY), end: CGPoint(x: 0, y: tile.midY), options: [])

        // Map the design's relative coordinates into the tile.
        ctx.translateBy(x: tile.minX, y: tile.minY)
        ctx.scaleBy(x: tileSize, y: tileSize)
        let line: CGFloat = 0.0165
        func ellipse(_ cx: CGFloat, _ cy: CGFloat, _ rx: CGFloat, _ ry: CGFloat) -> CGPath {
            CGPath(ellipseIn: CGRect(x: cx - rx, y: cy - ry, width: 2 * rx, height: 2 * ry), transform: nil)
        }
        func fill(_ p: CGPath, _ c: CGColor) { ctx.addPath(p); ctx.setFillColor(c); ctx.fillPath() }
        func stroke(_ p: CGPath, _ w: CGFloat = line, _ c: CGColor = ink) { ctx.addPath(p); ctx.setStrokeColor(c); ctx.setLineWidth(w); ctx.strokePath() }

        // Body behind the book.
        let body = ellipse(0.5, 0.665, 0.288, 0.172)
        fill(body, fur); stroke(body)

        // Ears, head (dome + cheeks) and muzzle.
        for x in [0.307, 0.693] as [CGFloat] {
            let ear = ellipse(x, 0.165, 0.060, 0.058)
            fill(ear, fur); stroke(ear)
        }
        let head = HippoMark.headPath()
        ctx.saveGState(); ctx.addPath(head); ctx.clip()
        let headGrad = CGGradient(colorsSpace: space, colors: [furLight, fur] as CFArray, locations: [0, 1])!
        ctx.drawRadialGradient(headGrad, startCenter: CGPoint(x: 0.46, y: 0.24), startRadius: 0, endCenter: CGPoint(x: 0.5, y: 0.40),
                               endRadius: 0.34, options: [.drawsAfterEndLocation])
        fill(ellipse(0.5, 0.500, 0.215, 0.140), muzzle)
        ctx.restoreGState()
        stroke(head)

        // Glasses: two round rims, a small arched bridge and short temples; dot pupils.
        for (x, side) in [(0.394, -1.0), (0.606, 1.0)] as [(CGFloat, CGFloat)] {
            stroke(ellipse(x, 0.327, 0.081, 0.081))
            fill(ellipse(x + side * 0.004 * -1, 0.334, 0.019, 0.019), ink)
            let temple = CGMutablePath()
            temple.move(to: CGPoint(x: x + side * 0.081, y: 0.318)); temple.addLine(to: CGPoint(x: x + side * 0.105, y: 0.312))
            stroke(temple)
        }
        let bridge = CGMutablePath()
        bridge.move(to: CGPoint(x: 0.473, y: 0.318)); bridge.addQuadCurve(to: CGPoint(x: 0.527, y: 0.318), control: CGPoint(x: 0.5, y: 0.296))
        stroke(bridge)

        // Nostrils as two small arches.
        for x in [0.423, 0.577] as [CGFloat] {
            let n = CGMutablePath()
            n.move(to: CGPoint(x: x - 0.027, y: 0.470)); n.addQuadCurve(to: CGPoint(x: x + 0.027, y: 0.470), control: CGPoint(x: x, y: 0.440))
            stroke(n, line * 0.95)
        }

        // Open book: tan covers, cream pages, spine and the orange bookmark ribbon.
        let coverPath = CGMutablePath()
        coverPath.move(to: CGPoint(x: 0.5, y: 0.604))
        coverPath.addQuadCurve(to: CGPoint(x: 0.258, y: 0.582), control: CGPoint(x: 0.39, y: 0.552))
        coverPath.addLine(to: CGPoint(x: 0.250, y: 0.852))
        coverPath.addQuadCurve(to: CGPoint(x: 0.5, y: 0.912), control: CGPoint(x: 0.39, y: 0.858))
        coverPath.addQuadCurve(to: CGPoint(x: 0.750, y: 0.852), control: CGPoint(x: 0.61, y: 0.858))
        coverPath.addLine(to: CGPoint(x: 0.742, y: 0.565))
        coverPath.addQuadCurve(to: CGPoint(x: 0.5, y: 0.604), control: CGPoint(x: 0.61, y: 0.540))
        coverPath.closeSubpath()
        fill(coverPath, cover)

        func pageShape(_ dir: CGFloat) -> CGPath {
            let p = CGMutablePath()
            p.move(to: CGPoint(x: 0.5, y: 0.604))
            p.addQuadCurve(to: CGPoint(x: 0.5 + dir * 0.242, y: dir < 0 ? 0.582 : 0.565),
                           control: CGPoint(x: 0.5 + dir * 0.11, y: dir < 0 ? 0.552 : 0.540))
            p.addLine(to: CGPoint(x: 0.5 + dir * 0.234, y: 0.826))
            p.addQuadCurve(to: CGPoint(x: 0.5, y: 0.884), control: CGPoint(x: 0.5 + dir * 0.10, y: 0.834))
            p.closeSubpath()
            return p
        }
        for dir in [-1.0, 1.0] as [CGFloat] {
            let pg = pageShape(dir)
            fill(pg, page)
            // A second, slightly lower page edge for depth.
            let edge = CGMutablePath()
            edge.move(to: CGPoint(x: 0.5 + dir * 0.012, y: 0.628))
            edge.addQuadCurve(to: CGPoint(x: 0.5 + dir * 0.215, y: dir < 0 ? 0.603 : 0.588),
                              control: CGPoint(x: 0.5 + dir * 0.11, y: dir < 0 ? 0.578 : 0.566))
            stroke(edge, line * 0.55, pageShade)
        }
        // Spine gutter.
        let gutter = CGMutablePath()
        gutter.move(to: CGPoint(x: 0.5, y: 0.604)); gutter.addLine(to: CGPoint(x: 0.5, y: 0.906))
        stroke(gutter, line * 1.6, cover)
        stroke(gutter, line * 0.7)
        for dir in [-1.0, 1.0] as [CGFloat] { stroke(pageShape(dir)) }
        stroke(coverPath)

        // Bookmark ribbon on the right page.
        let rx: CGFloat = 0.594, rw: CGFloat = 0.024, top: CGFloat = 0.592, bottom: CGFloat = 0.736
        let ribbonPath = CGMutablePath()
        ribbonPath.addLines(between: [CGPoint(x: rx - rw, y: top), CGPoint(x: rx + rw, y: top - 0.006), CGPoint(x: rx + rw, y: bottom),
                                      CGPoint(x: rx, y: bottom - 0.026), CGPoint(x: rx - rw, y: bottom)])
        ribbonPath.closeSubpath()
        fill(ribbonPath, ribbon); stroke(ribbonPath, line * 0.8)

        // Paws holding the book's edges.
        for (x, rot) in [(0.236, 0.25), (0.764, -0.25)] as [(CGFloat, CGFloat)] {
            ctx.saveGState(); ctx.translateBy(x: x, y: 0.728); ctx.rotate(by: rot)
            let paw = ellipse(0, 0, 0.056, 0.074)
            fill(paw, fur); stroke(paw)
            ctx.restoreGState()
        }
        ctx.restoreGState()

        guard let image = ctx.makeImage() else { throw CocoaError(.featureUnsupported) }
        return image
    }

    /// All sizes side by side on a dark slate background, each at its real pixel size
    /// scaled up ×1 – small sizes stay small so their legibility can be judged.
    static func sheet(_ images: [CGImage]) throws -> CGImage {
        let w = 2100, h = 1150
        guard let ctx = CGContext(data: nil, width: w, height: h, bitsPerComponent: 8, bytesPerRow: 0,
                                  space: CGColorSpace(name: CGColorSpace.displayP3)!, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)
        else { throw CocoaError(.featureUnsupported) }
        ctx.setFillColor(rgb(0.20, 0.24, 0.29)); ctx.fill(CGRect(x: 0, y: 0, width: w, height: h))
        var x = 40
        for img in images {
            let s = img.width
            ctx.draw(img, in: CGRect(x: x, y: (h - s) / 2, width: s, height: s))
            x += s + 30
        }
        guard let out = ctx.makeImage() else { throw CocoaError(.featureUnsupported) }
        return out
    }
}
