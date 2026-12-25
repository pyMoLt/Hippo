import AppKit
import FlowUI
import HippoCore
import SwiftUI
import UniformTypeIdentifiers

/// One slide, drawn exactly like in the exported file. White in light and dark mode, as in any slide program.
struct SlideCanvas: View {
    let page: SlidePage

    var body: some View {
        Canvas(opaque: true) { context, size in
            context.withCGContext { cg in
                cg.scaleBy(x: size.width / SlideLayout.size.width, y: size.height / SlideLayout.size.height)
                SlideDrawing.draw(page, in: cg) { Self.picture($0) }
            }
        }
        .aspectRatio(SlideLayout.size.width / SlideLayout.size.height, contentMode: .fit)
        .accessibilityElement()
        .accessibilityLabel(Text(verbatim: page.spokenText))
    }

    private static let pictures: NSCache<NSString, CGImage> = {
        let cache = NSCache<NSString, CGImage>()
        cache.totalCostLimit = 48 << 20
        return cache
    }()

    private static func picture(_ path: String) -> CGImage? {
        if let known = pictures.object(forKey: path as NSString) { return known }
        guard let image = SlideDrawing.loadImage(path, maxPixels: 1_400) else { return nil }
        pictures.setObject(image, forKey: path as NSString, cost: image.bytesPerRow * image.height)
        return image
    }
}

/// Slides to page through, with what to say and where it comes from.
struct SlideDeckView: View {
    @Bindable var vm: AppViewModel
    let artifact: StudyArtifact
    let deck: SlideDeckPayload
    let showCitation: (Int) -> Void
    @State private var pages: [SlidePage] = []
    @State private var index = 0
    /// The slide takes the arrow keys only after a click on it or its controls: a focus it gets on its own scrolls the page.
    @State private var takesKeys = false
    @FocusState private var isFocused: Bool
    @Environment(\.flowTheme) private var theme

    /// The slide behind the shown page; title and sources have none.
    private var slide: SlideDeckPayload.Slide? { deck.slides.indices.contains(index - 1) ? deck.slides[index - 1] : nil }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            if pages.indices.contains(index) {
                SlideCanvas(page: pages[index])
                    .clipShape(shape)
                    .overlay(shape.strokeBorder(Color.primary.opacity(0.12)))
                    .focusable(takesKeys)
                    .focusEffectDisabled()
                    .focused($isFocused)
                    .onKeyPress(.leftArrow) { go(-1) }
                    .onKeyPress(.rightArrow) { go(1) }
                    .onKeyPress(.space) { go(1) }
                    .onTapGesture { takeKeys() }
                controls
                thumbnails
                if let slide { details(slide) }
            }
        }
        .onAppear { lay() }
        .onChange(of: artifact.id) { _, _ in index = 0; lay() }
        .onChange(of: vm.settings.appearance.accent) { _, _ in lay() }
        .onReceive(NotificationCenter.default.publisher(for: .init("HippoDebug"))) { note in
            guard let command = note.object as? String else { return }
            if command.hasPrefix("slide "), let n = Int(command.dropFirst(6)), pages.indices.contains(n - 1) { index = n - 1 }
            if command == "slides-present" { present() }
            if command == "slides-stop" { SlidePresenter.shared.stop() }
        }
    }

    private var shape: RoundedRectangle { RoundedRectangle(cornerRadius: 10, style: .continuous) }

    private func lay() { pages = vm.slidePages(artifact, deck: deck, accent: theme.accent) }

    @discardableResult
    private func go(_ step: Int) -> KeyPress.Result {
        guard pages.indices.contains(index + step) else { return .ignored }
        index += step
        return .handled
    }

    private func takeKeys() {
        takesKeys = true
        Task { isFocused = true }
    }

    private func present() { SlidePresenter.shared.start(pages, at: index) { index = $0 } }

    // MARK: Parts

    private var controls: some View {
        HStack(spacing: 8) {
            Button { go(-1); takeKeys() } label: { Image(systemName: "chevron.left") }
                .disabled(index == 0)
                .help("Vorige Folie (←)")
                .accessibilityLabel("Vorige Folie")
            Text(verbatim: "\(index + 1) / \(pages.count)")
                .flowFont(.callout, weight: .semibold, monospacedDigit: true)
                .frame(minWidth: 56)
            Button { go(1); takeKeys() } label: { Image(systemName: "chevron.right") }
                .disabled(index >= pages.count - 1)
                .help("Nächste Folie (→)")
                .accessibilityLabel("Nächste Folie")
            Spacer()
            Button(action: present) { Label("Vortragen", systemImage: "play.fill") }
                .help("Im Vollbild zeigen: ← → blättert, Esc beendet")
        }
        .buttonStyle(.flowCompact)
    }

    private var thumbnails: some View {
        ScrollViewReader { scroll in
            ScrollView(.horizontal) {
                HStack(spacing: 8) {
                    ForEach(pages.indices, id: \.self) { i in
                        Button { index = i; takeKeys() } label: {
                            SlideCanvas(page: pages[i])
                                .frame(width: 128, height: 72)
                                .clipShape(RoundedRectangle(cornerRadius: 6, style: .continuous))
                                .overlay(RoundedRectangle(cornerRadius: 6, style: .continuous)
                                    .strokeBorder(i == index ? theme.accent : Color.primary.opacity(0.12), lineWidth: i == index ? 2.5 : 1))
                                .overlay(alignment: .topTrailing) {
                                    if deck.slides.indices.contains(i - 1), !deck.slides[i - 1].unverifiedNumbers.isEmpty {
                                        Image(systemName: "exclamationmark.triangle.fill")
                                            .font(.system(size: 11))
                                            .foregroundStyle(FlowTheme.cautionText)
                                            .padding(5)
                                            .help("Enthält Zahlen, die so nicht in den Quellen stehen")
                                    }
                                }
                        }
                        .buttonStyle(.plain)
                        .accessibilityLabel(Text(verbatim: "Folie %@: %@".localizedText("\(i + 1)", pages[i].title)))
                        .accessibilityAddTraits(i == index ? .isSelected : [])
                        .id(i)
                    }
                }
                .padding(2)
            }
            .scrollIndicators(.never)
            .onChange(of: index) { _, new in withAnimation(Theme.quick) { scroll.scrollTo(new, anchor: .center) } }
        }
    }

    private func details(_ slide: SlideDeckPayload.Slide) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 6) {
                Text("Notizen").flowFont(.callout, weight: .semibold)
                Spacer()
                if !slide.citations.isEmpty {
                    Text("Belege der Folie").flowFont(.caption).foregroundStyle(.secondary)
                    ForEach(slide.citations, id: \.self) { n in
                        Button { showCitation(n) } label: { CitationNumber(index: n) }
                            .buttonStyle(.plain)
                            .help("Quelle anzeigen")
                    }
                }
            }
            if slide.notes.isEmpty {
                Text("Keine Notizen zu dieser Folie").flowFont(.callout).foregroundStyle(.secondary)
            } else {
                MarkdownView(text: slide.notes, baseSize: 13, scalesWithTextSize: true, onCitation: showCitation).equatable()
            }
            if !slide.unverifiedNumbers.isEmpty {
                Label {
                    Text(verbatim: "Steht so nicht in den Quellen, bitte prüfen: %@".localizedText(slide.unverifiedNumbers.joined(separator: " · ")))
                        .fixedSize(horizontal: false, vertical: true)
                } icon: { Image(systemName: "exclamationmark.triangle").foregroundStyle(FlowTheme.cautionText) }
                    .flowFont(.caption, weight: .medium)
            }
        }
        .padding(14)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Color.primary.opacity(0.035), in: shape)
    }
}

// MARK: - Presenting

/// Shows slides over the whole screen: arrow keys, space and click turn pages, Esc ends.
@MainActor
final class SlidePresenter {
    static let shared = SlidePresenter()
    private var window: NSWindow?
    private var activity: NSObjectProtocol?
    private let state = SlidePresentation()

    func start(_ pages: [SlidePage], at index: Int, onTurn: @escaping (Int) -> Void) {
        guard !pages.isEmpty, let screen = NSApp.keyWindow?.screen ?? NSApp.mainWindow?.screen ?? NSScreen.main else { return }
        stop()
        state.pages = pages
        state.index = min(index, pages.count - 1)
        let window = SlideWindow(contentRect: screen.frame, styleMask: .borderless, backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.level = .screenSaver
        window.backgroundColor = .black
        window.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
        window.contentView = NSHostingView(rootView: SlidePresentationView(state: state))
        window.turn = { [state] step in
            guard state.pages.indices.contains(state.index + step) else { return }
            state.index += step
            onTurn(state.index)
        }
        window.end = { [weak self] in self?.stop() }
        window.setFrame(screen.frame, display: true)
        window.makeKeyAndOrderFront(nil)
        self.window = window
        activity = ProcessInfo.processInfo.beginActivity(options: [.idleDisplaySleepDisabled, .userInitiated], reason: "Slides")
        NSCursor.setHiddenUntilMouseMoves(true)
    }

    func stop() {
        window?.orderOut(nil)
        window = nil
        state.pages = []
        if let activity { ProcessInfo.processInfo.endActivity(activity) }
        activity = nil
    }
}

@MainActor @Observable
final class SlidePresentation {
    var pages: [SlidePage] = []
    var index = 0
}

private struct SlidePresentationView: View {
    let state: SlidePresentation
    @State private var showsHint = true

    var body: some View {
        ZStack(alignment: .bottom) {
            Color.black
            if state.pages.indices.contains(state.index) {
                SlideCanvas(page: state.pages[state.index]).frame(maxWidth: .infinity, maxHeight: .infinity)
            }
            if showsHint {
                Text("← → blättert · Esc beendet")
                    .font(.system(size: 15, weight: .medium))
                    .foregroundStyle(.white)
                    .padding(.horizontal, 16)
                    .padding(.vertical, 9)
                    .background(.black.opacity(0.7), in: Capsule())
                    .padding(.bottom, 28)
                    .transition(.opacity)
            }
        }
        .ignoresSafeArea()
        .task {
            try? await Task.sleep(for: .seconds(2.5))
            withAnimation(.easeOut(duration: 0.4)) { showsHint = false }
        }
    }
}

private final class SlideWindow: NSWindow {
    var turn: (Int) -> Void = { _ in }
    var end: () -> Void = {}

    override var canBecomeKey: Bool { true }

    override func keyDown(with event: NSEvent) {
        switch event.keyCode {
        case 124, 125, 121, 49, 36: turn(1)
        case 123, 126, 116, 51: turn(-1)
        case 53: end()
        default: break
        }
    }

    override func mouseDown(with event: NSEvent) { turn(1) }
    override func rightMouseDown(with event: NSEvent) { turn(-1) }
}

// MARK: - Export

enum SlideExportFormat { case powerPoint, pdf }

extension AppViewModel {
    func slidePages(_ artifact: StudyArtifact, deck: SlideDeckPayload, accent: Color) -> [SlidePage] {
        var deck = deck
        for i in deck.slides.indices {
            guard let picture = deck.slides[i].picture else { continue }
            deck.slides[i].picture?.imagePath = picturePath(picture.imagePath, figureID: picture.figureID)
        }
        return SlideLayout.pages(deck, title: artifact.topicTitle, anchors: artifact.anchors, accent: Self.slideColor(accent))
    }

    private static func slideColor(_ color: Color) -> SlideColor {
        let rgb = NSColor(color).usingColorSpace(.sRGB) ?? .black
        return SlideColor(rgb.redComponent, rgb.greenComponent, rgb.blueComponent)
    }

    func exportSlides(_ artifact: StudyArtifact, as format: SlideExportFormat) {
        let isPDF = format == .pdf
        let type: UTType = isPDF ? .pdf : UTType("org.openxmlformats.presentationml.presentation") ?? .data
        guard let deck = artifact.payload(SlideDeckPayload.self),
              let url = ExportPanel.destination("\(safeFileStem(artifact.title)).\(isPDF ? "pdf" : "pptx")", types: [type]) else { return }
        let accent = FlowTheme.colors(for: settings.appearance.accent).accent
        let pages = slidePages(artifact, deck: deck, accent: accent)
        do {
            if isPDF {
                try SlideDrawing.writePDF(pages, title: artifact.topicTitle, to: url)
            } else {
                try PowerPointExporter.write(pages, title: artifact.topicTitle, accent: Self.slideColor(accent), to: url)
            }
            showToast("Foliensatz gespeichert")
        } catch {
            studyError = error.localizedDescription
        }
    }
}
