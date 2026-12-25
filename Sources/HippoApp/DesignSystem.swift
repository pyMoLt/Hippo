import SwiftUI
import FlowUI
import AppKit
import ImageIO
import PDFKit
import HippoCore
import HippoVision

// MARK: - Tokens

enum Theme {
    /// Debug snapshots (`HIPPO_DEBUG_DIR`) cannot capture Liquid Glass layers, so use the material fallback there.
    nonisolated static let glassAvailable: Bool = {
        guard ProcessInfo.processInfo.environment["HIPPO_DEBUG_DIR"] == nil else { return false }
        if #available(macOS 26.0, *) { return true }
        return false
    }()

    /// Accent colours follow the Flow accent (Settings → Appearance). Cached here (updated by AppViewModel when it
    /// changes) so views outside the Flow theme environment use the same colours without copying all settings per draw.
    nonisolated(unsafe) static var flowAccent: AppearanceAccent = HippoSettingsManager.shared.settings.appearance.accent
    nonisolated static var accent: Color { FlowTheme.colors(for: flowAccent).accent }
    /// For text and symbols, see `FlowTheme.accentText`.
    nonisolated static var accentText: Color { FlowTheme.textColor(for: flowAccent) }
    /// Identifies the current accent colour in caches of prepared text; the system accent can change at any time.
    nonisolated static var accentKey: String {
        guard flowAccent == .system, let rgb = NSColor.controlAccentColor.usingColorSpace(.sRGB) else { return flowAccent.rawValue }
        return String(format: "%02X%02X%02X", Int(rgb.redComponent * 255), Int(rgb.greenComponent * 255), Int(rgb.blueComponent * 255))
    }
    nonisolated static var accent2: Color { FlowTheme.colors(for: flowAccent).companion }
    /// Labels of figures and tables.
    static let figure = FlowTheme.readableColor(NSColor(srgbRed: 0.10, green: 0.68, blue: 0.70, alpha: 1))
    static let thinking = Color(red: 0.62, green: 0.42, blue: 0.95)
    static let success = Color(red: 0.20, green: 0.72, blue: 0.45)
    static let warning = Color.orange

    static var accentGradient: LinearGradient { LinearGradient(colors: [accent, accent2], startPoint: .topLeading, endPoint: .bottomTrailing) }

    static let radiusLarge: CGFloat = 22
    static let radius: CGFloat = 16
    static let radiusSmall: CGFloat = 11

    static let spring = Animation.spring(response: 0.38, dampingFraction: 0.86)
    static let quick = Animation.snappy(duration: 0.22)
}

// MARK: - Surfaces (bridged to the Flow design)

extension View {
    /// Surface of the Flow design (glass, frosted or solid as chosen under Appearance); a tint marks it as highlighted.
    func glassSurface(cornerRadius: CGFloat = Theme.radius, tint: Color? = nil, interactive: Bool = false) -> some View {
        flowSurface(RoundedRectangle(cornerRadius: cornerRadius, style: .continuous), interactive: interactive, highlighted: tint != nil)
    }

    /// Content card in scrolling lists (hits, transcript, answer): a light surface without live glass, so many cards
    /// scroll at the full frame rate. `highlighted` adds the accent outline.
    func contentCard(cornerRadius: CGFloat = Theme.radius, highlighted: Bool = false) -> some View {
        flowListCard(cornerRadius: cornerRadius, highlighted: highlighted)
    }

    /// Lets nearby glass shapes blend (Liquid Glass).
    func glassGroup(spacing: CGFloat = 12) -> some View {
        GlassEffectContainer(spacing: spacing) { self }
    }

    /// Flow button: accent capsule when prominent, glass capsule otherwise.
    func glassButton(prominent: Bool = false, tint: Color = Theme.accent) -> some View {
        buttonStyle(FlowButtonStyle(kind: prominent ? .primary : .secondary))
    }
}

// MARK: - Chips

/// Toggle chip ("KI-Antwort", "Denken", …).
struct ToggleChip: View {
    let title: LocalizedStringKey?
    let verbatimTitle: String?
    let icon: String
    let isOn: Bool
    var tint: Color = Theme.accentText
    var help: LocalizedStringKey = ""
    let action: () -> Void

    init(title: LocalizedStringKey, icon: String, isOn: Bool, tint: Color = Theme.accentText,
         help: LocalizedStringKey = "", action: @escaping () -> Void) {
        self.title = title
        self.verbatimTitle = nil
        self.icon = icon
        self.isOn = isOn
        self.tint = tint
        self.help = help
        self.action = action
    }

    init(verbatim: String, icon: String, isOn: Bool, tint: Color = Theme.accentText,
         help: LocalizedStringKey = "", action: @escaping () -> Void) {
        self.title = nil
        self.verbatimTitle = verbatim
        self.icon = icon
        self.isOn = isOn
        self.tint = tint
        self.help = help
        self.action = action
    }

    var body: some View {
        Button(action: { withAnimation(Theme.quick) { action() } }) {
            HStack(spacing: 6) {
                Image(systemName: icon)
                    .font(.system(size: 11, weight: .semibold))
                    .symbolEffect(.bounce, value: isOn)
                Group {
                    if let verbatimTitle {
                        Text(verbatim: verbatimTitle)
                    } else if let title {
                        Text(title)
                    }
                }
                .font(.system(size: 12, weight: .semibold))
                .lineLimit(1)
                .truncationMode(.tail)
            }
            .fixedSize(horizontal: verbatimTitle == nil, vertical: true)
            .foregroundStyle(isOn ? tint : Color.secondary)
            .padding(.horizontal, 11)
            .frame(height: 28)
            .background {
                Capsule().fill(isOn ? tint.opacity(0.16) : Color.primary.opacity(0.05))
            }
            .overlay(Capsule().strokeBorder(isOn ? tint.opacity(0.35) : Color.primary.opacity(0.06), lineWidth: 1))
            .contentShape(Capsule())
        }
        .buttonStyle(.plain)
        .frame(height: 28)
        .help(help)
    }
}

/// Small, non-interactive information pill.
struct InfoPill: View {
    let text: LocalizedStringKey
    var icon: String? = nil
    var tint: Color = .secondary
    var monospaced = false

    var body: some View {
        HStack(spacing: 4) {
            if let icon {
                Image(systemName: icon).font(.system(size: 9.5, weight: .semibold))
            }
            Text(text)
                .font(.system(size: 11, weight: .medium, design: monospaced ? .monospaced : .default))
                .lineLimit(1)
        }
        .foregroundStyle(tint)
        .padding(.horizontal, 8)
        .padding(.vertical, 3)
        .background(tint.opacity(0.10), in: Capsule())
    }
}

/// Rounded icon tile used in headers.
struct IconTile: View {
    let systemName: String
    var tint: Color = Theme.accent
    var size: CGFloat = 30

    var body: some View {
        Image(systemName: systemName)
            .font(.system(size: size * 0.46, weight: .semibold))
            .foregroundStyle(.white)
            .frame(width: size, height: size)
            .background(tint.gradient, in: RoundedRectangle(cornerRadius: size * 0.3, style: .continuous))
            .shadow(color: tint.opacity(0.35), radius: 6, y: 2)
    }
}

struct SectionTitle: View {
    let title: LocalizedStringKey
    var subtitle: LocalizedStringKey? = nil
    var icon: String? = nil
    var tint: Color = Theme.accent

    var body: some View {
        HStack(spacing: 10) {
            if let icon { IconTile(systemName: icon, tint: tint, size: 26) }
            VStack(alignment: .leading, spacing: 1) {
                Text(title).font(.system(size: 14, weight: .semibold, design: .rounded))
                if let subtitle {
                    Text(subtitle).font(.system(size: 11.5)).foregroundStyle(.secondary)
                }
            }
            Spacer(minLength: 0)
        }
    }
}

// MARK: - Background

/// Colour field behind a window's content (the Flow backdrop; static while nothing changes, so it costs no energy).
struct AmbientBackground: View {
    var variant: Int = 1
    var body: some View { FlowBackdrop(variant: variant) }
}

// MARK: - Helpers

extension NSPasteboard {
    static func copy(_ text: String) {
        general.clearContents()
        general.setString(text, forType: .string)
    }
}

/// What an `AssetImage` shows: a stored picture, a figure crop (made on demand) or a rendered page.
struct AssetImageRequest: Equatable, Sendable {
    var path = ""
    var documentPath = ""
    var pageNumber = 0
    var figure: FigureResultItem?

    fileprivate var cacheKey: NSString {
        if !path.isEmpty { return path as NSString }
        if let figure { return "figure:\(figure.documentID)#\(figure.figureID)" as NSString }
        return "\(documentPath)#page\(pageNumber)" as NSString
    }
}

/// Image loader with an in-memory cache. Everything that is not in memory is decoded, cropped or rendered off the main
/// thread, at most three pictures at a time, so scrolling through hits never waits for a picture.
enum ThumbnailCache {
    /// Bounded: decoded page renders take ~6 MB, figure crops 1–3 MB. Without limits NSCache only gives memory back
    /// under system memory pressure, so scrolling through many hits kept hundreds of MB.
    nonisolated(unsafe) private static let cache: NSCache<NSString, NSImage> = {
        let c = NSCache<NSString, NSImage>()
        c.countLimit = 80
        c.totalCostLimit = 120 * 1024 * 1024
        return c
    }()
    private static let queue: OperationQueue = {
        let q = OperationQueue()
        q.name = "hippo.asset-images"
        q.maxConcurrentOperationCount = 3
        q.qualityOfService = .userInitiated
        return q
    }()
    /// Longest edge of a decoded picture: sharp at the largest size the app shows (760 pt on a Retina display).
    private static let maxPixelSize = 2200

    /// Pictures on screen stay; the others are loaded again when they are needed.
    static func removeAll() { cache.removeAllObjects() }

    static func cached(_ request: AssetImageRequest) -> NSImage? { cache.object(forKey: request.cacheKey) }

    static func load(_ request: AssetImageRequest) async -> NSImage? {
        if let hit = cached(request) { return hit }
        let image: CGImage? = await withCheckedContinuation { continuation in
            queue.addOperation { continuation.resume(returning: autoreleasepool { make(request) }) }
        }
        guard let image else { return nil }
        let result = NSImage(cgImage: image, size: NSSize(width: image.width, height: image.height))
        cache.setObject(result, forKey: request.cacheKey, cost: image.bytesPerRow * image.height)
        return result
    }

    private static func make(_ request: AssetImageRequest) -> CGImage? {
        if !request.path.isEmpty, let image = decode(request.path) { return image }
        if let figure = request.figure {
            let ensured = PDFVisionPipeline.ensureCroppedFigureExists(figure)
            if !ensured.isEmpty, let image = decode(ensured) { return image }
        }
        guard !request.documentPath.isEmpty, request.pageNumber >= 1 else { return nil }
        let pdfPath = DocumentFormats.readablePDFPath(for: request.documentPath)
        guard let document = PDFDocument(url: URL(fileURLWithPath: pdfPath)),
              let page = document.page(at: max(0, min(document.pageCount - 1, request.pageNumber - 1))) else { return nil }
        return PDFVisionPipeline.renderPDFPage(page, scale: 1.75)
    }

    private static func decode(_ path: String) -> CGImage? {
        guard let source = CGImageSourceCreateWithURL(URL(fileURLWithPath: path) as CFURL, nil) else { return nil }
        return CGImageSourceCreateThumbnailAtIndex(source, 0, [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceShouldCacheImmediately: true,
            kCGImageSourceThumbnailMaxPixelSize: maxPixelSize,
        ] as CFDictionary)
    }
}

/// Loads the requested picture in the background and hands it to `content`; until then (or without a picture)
/// `placeholder` is shown and told whether loading has finished.
struct AssetImageLoader<Content: View, Placeholder: View>: View {
    let request: AssetImageRequest
    @ViewBuilder let content: (NSImage) -> Content
    @ViewBuilder let placeholder: (_ finished: Bool) -> Placeholder

    /// Result of the last request; `image == nil` means there is no picture to show.
    @State private var loaded: (request: AssetImageRequest, image: NSImage?)?

    var body: some View {
        let finished = loaded?.request == request
        Group {
            if let image = (finished ? loaded?.image : nil) ?? ThumbnailCache.cached(request) {
                content(image)
            } else {
                placeholder(finished)
            }
        }
        .task(id: request) {
            guard loaded?.request != request, ThumbnailCache.cached(request) == nil else { return }
            let image = await ThumbnailCache.load(request)
            guard !Task.isCancelled else { return }
            loaded = (request, image)
        }
    }
}

struct AssetImage: View {
    let path: String
    var maxHeight: CGFloat? = nil
    var cornerRadius: CGFloat = 10
    var documentPath: String = ""
    var pageNumber: Int = 0
    var figure: FigureResultItem? = nil

    var body: some View {
        AssetImageLoader(request: AssetImageRequest(path: path, documentPath: documentPath, pageNumber: pageNumber, figure: figure)) { img in
            let ratio: CGFloat? = (img.size.width > 0 && img.size.height > 0) ? (img.size.width / img.size.height) : nil
            Image(nsImage: img)
                .resizable()
                .interpolation(.high)
                .aspectRatio(ratio, contentMode: .fit)
                .frame(maxHeight: maxHeight)
                .background(Color.white)
                .clipShape(RoundedRectangle(cornerRadius: cornerRadius, style: .continuous))
                .overlay(RoundedRectangle(cornerRadius: cornerRadius, style: .continuous).strokeBorder(Color.primary.opacity(0.1), lineWidth: 1))
                .clipped()
        } placeholder: { finished in
            RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
                .fill(Color.primary.opacity(0.05))
                .frame(height: maxHeight ?? 120)
                .overlay { if finished { Image(systemName: "photo").foregroundStyle(.tertiary) } }
        }
    }
}
