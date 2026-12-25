import FlowUI
import HippoCore
import SwiftUI

/// One page of numbers, short points, bars and steps. The same view is drawn on screen and into a picture or PDF.
struct InfographicView: View {
    let title: String
    let content: InfographicPayload
    /// Listed at the end of an exported page, where the numbers cannot be clicked.
    var printedSources: [SourceAnchor] = []
    var showCitation: (Int) -> Void = { _ in }
    @Environment(\.flowTheme) private var theme

    private static let gap: CGFloat = 12

    var body: some View {
        VStack(alignment: .leading, spacing: Self.gap) {
            header
            if !content.keyFigures.isEmpty { keyFigures }
            panels
            if let comparison = content.comparison { chart(comparison) }
            if !content.steps.isEmpty { steps }
            if !content.takeaway.isEmpty { takeaway }
            if !printedSources.isEmpty { sources }
        }
    }

    // MARK: Parts

    private var header: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(verbatim: title).flowFont(.title2, weight: .bold).fixedSize(horizontal: false, vertical: true)
            if !content.summary.isEmpty { cited(content.summary, size: 13.5) }
        }
        .padding(18)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(theme.accent.opacity(0.12), in: shape)
        .overlay(alignment: .leading) {
            UnevenRoundedRectangle(topLeadingRadius: 14, bottomLeadingRadius: 14, style: .continuous).fill(theme.accent).frame(width: 5)
        }
    }

    private var keyFigures: some View {
        HStack(alignment: .top, spacing: Self.gap) {
            ForEach(content.keyFigures) { figure in
                VStack(alignment: .leading, spacing: 4) {
                    Text(verbatim: figure.value)
                        .flowFont(.title2, weight: .bold)
                        .lineLimit(1)
                        .minimumScaleFactor(0.55)
                    cited(figure.label, figure.citationIndices, size: 11.5).foregroundStyle(.secondary)
                }
                .padding(14)
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
                .background(tile, in: shape)
            }
        }
        .fixedSize(horizontal: false, vertical: true)
    }

    private var panels: some View {
        Grid(horizontalSpacing: Self.gap, verticalSpacing: Self.gap) {
            ForEach(Array(stride(from: 0, to: content.panels.count, by: 2)), id: \.self) { i in
                GridRow {
                    panel(content.panels[i]).gridCellColumns(i + 1 < content.panels.count ? 1 : 2)
                    if i + 1 < content.panels.count { panel(content.panels[i + 1]) }
                }
            }
        }
    }

    private func panel(_ panel: InfographicPayload.Panel) -> some View {
        let isWarning = panel.icon == "warning"
        return VStack(alignment: .leading, spacing: 9) {
            HStack(spacing: 9) {
                Image(systemName: Self.symbols[panel.icon] ?? "circle.grid.2x2")
                    .font(.system(size: 13, weight: .semibold))
                    .foregroundStyle(isWarning ? Theme.warning : theme.accentText)
                    .frame(width: 28, height: 28)
                    .background((isWarning ? Theme.warning : theme.accent).opacity(0.14), in: Circle())
                Text(verbatim: panel.heading).flowFont(.headline).fixedSize(horizontal: false, vertical: true)
            }
            ForEach(Array(panel.points.enumerated()), id: \.offset) { _, point in
                HStack(alignment: .firstTextBaseline, spacing: 8) {
                    Circle().fill(Color.secondary.opacity(0.6)).frame(width: 4, height: 4).offset(y: -3)
                    cited(point, size: 12.5)
                }
            }
        }
        .padding(14)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .background(tile, in: shape)
    }

    private func chart(_ comparison: InfographicPayload.Comparison) -> some View {
        let largest = comparison.bars.map(\.value).max() ?? 1
        return VStack(alignment: .leading, spacing: 10) {
            HStack(alignment: .firstTextBaseline) {
                Text(verbatim: comparison.title).flowFont(.headline)
                Spacer()
                Text(verbatim: comparison.unit).flowFont(.caption).foregroundStyle(.secondary)
            }
            Grid(alignment: .leading, horizontalSpacing: 10, verticalSpacing: 8) {
                ForEach(comparison.bars) { bar in
                    GridRow {
                        cited(bar.label, bar.citationIndices, size: 11.5).frame(maxWidth: 210, alignment: .leading)
                        GeometryReader { place in
                            HStack(spacing: 7) {
                                UnevenRoundedRectangle(bottomTrailingRadius: 4, topTrailingRadius: 4, style: .continuous)
                                    .fill(theme.accent)
                                    .frame(width: max(3, (place.size.width - 58) * bar.value / largest), height: 14)
                                Text(verbatim: InfographicPayload.number(bar.value))
                                    .flowFont(.caption, weight: .semibold, monospacedDigit: true)
                                    .fixedSize()
                            }
                            .frame(maxHeight: .infinity)
                        }
                        .frame(height: 22)
                        .help("\(bar.label): \(InfographicPayload.number(bar.value)) \(comparison.unit)")
                    }
                }
            }
        }
        .padding(14)
        .background(tile, in: shape)
    }

    private var steps: some View {
        HStack(alignment: .top, spacing: 0) {
            ForEach(Array(content.steps.enumerated()), id: \.element.id) { i, step in
                VStack(alignment: .leading, spacing: 6) {
                    HStack(spacing: 6) {
                        Text(verbatim: "\(i + 1)")
                            .font(.system(size: 12, weight: .bold, design: .rounded).monospacedDigit())
                            .foregroundStyle(.white)
                            .frame(width: 24, height: 24)
                            .background(theme.accent, in: Circle())
                        Rectangle().fill(theme.accent.opacity(i == content.steps.count - 1 ? 0 : 0.35)).frame(height: 2)
                    }
                    Text(verbatim: step.title).flowFont(.callout, weight: .semibold).fixedSize(horizontal: false, vertical: true)
                    cited(step.detail, step.citationIndices, size: 11.5).foregroundStyle(.secondary)
                }
                .padding(.trailing, i == content.steps.count - 1 ? 0 : 8)
                .frame(maxWidth: .infinity, alignment: .topLeading)
            }
        }
        .padding(14)
        .background(tile, in: shape)
    }

    private var takeaway: some View {
        HStack(alignment: .firstTextBaseline, spacing: 10) {
            Image(systemName: "lightbulb.fill").foregroundStyle(theme.accentText)
            cited(content.takeaway, size: 13)
        }
        .padding(14)
        .background(theme.accent.opacity(0.12), in: shape)
    }

    private var sources: some View {
        VStack(alignment: .leading, spacing: 3) {
            Text("Quellen").flowFont(.caption, weight: .semibold)
            ForEach(sourcesByDocument, id: \.title) { document in
                Text(verbatim: document.title + ": " + document.pages.joined(separator: " · ")).flowFont(.caption2).fixedSize(horizontal: false, vertical: true)
            }
        }
        .foregroundStyle(.secondary)
        .padding(.horizontal, 4)
    }

    /// Only what the page cites, one line for each document.
    private var sourcesByDocument: [(title: String, pages: [String])] {
        var used = Set(content.keyFigures.flatMap(\.citationIndices) + content.steps.flatMap(\.citationIndices) + (content.comparison?.bars.flatMap(\.citationIndices) ?? []))
        for text in [content.summary, content.takeaway] + content.panels.flatMap(\.points) { _ = CitationIndexing.rewrite(text) { used.formUnion($0); return "" } }
        var result: [(title: String, pages: [String])] = []
        for source in printedSources where used.contains(source.index) {
            let page = "[%@] S. %@".localizedText("\(source.index)", "\(source.pageNumber)")
            if let i = result.firstIndex(where: { $0.title == source.documentTitle }) { result[i].pages.append(page) } else { result.append((source.documentTitle, [page])) }
        }
        return result
    }

    // MARK: Building blocks

    private var shape: RoundedRectangle { RoundedRectangle(cornerRadius: 14, style: .continuous) }
    private var tile: Color { Color.primary.opacity(0.045) }

    private func cited(_ text: String, _ indices: [Int] = [], size: CGFloat) -> some View {
        MarkdownView(text: indices.isEmpty ? text : text + " " + indices.prefix(3).map { "[\($0)]" }.joined(), baseSize: size, scalesWithTextSize: true, onCitation: showCitation).equatable()
    }

    private static let symbols = [
        "definition": "text.book.closed", "cause": "arrow.triangle.branch", "mechanism": "gearshape.2", "symptom": "waveform.path.ecg", "diagnosis": "stethoscope",
        "lab": "testtube.2", "imaging": "photo", "therapy": "cross.case", "drug": "pills", "surgery": "scissors", "warning": "exclamationmark.triangle", "time": "clock",
        "risk": "person.crop.circle.badge.exclamationmark", "prevention": "shield.lefthalf.filled", "frequency": "chart.bar", "prognosis": "chart.line.uptrend.xyaxis",
        "idea": "lightbulb",
    ]
}

extension StudyArtifact {
    /// "Infografik: Icterus neonatorum" → "Icterus neonatorum"
    var topicTitle: String {
        for name in [kind.displayName, kind.displayName.flowLocalized] where title.hasPrefix(name + ": ") { return String(title.dropFirst(name.count + 2)) }
        return title
    }
}

extension AppViewModel {
    func exportInfographic(_ artifact: StudyArtifact, asPDF: Bool) {
        guard let content = artifact.payload(InfographicPayload.self) else { return }
        exportPicture(named: artifact.title, asPDF: asPDF, width: 900) { InfographicView(title: artifact.topicTitle, content: content, printedSources: artifact.anchors) }
    }

    func exportMindMap(_ artifact: StudyArtifact, asPDF: Bool) {
        guard let graph = artifact.payload(MindMapGraph.self) else { return }
        exportPicture(named: artifact.title, asPDF: asPDF, width: 1_100) { InteractiveMindMapView(graph: graph) { _ in } }
    }

    /// Saves a view as a picture or as a PDF with real text, always on white paper.
    private func exportPicture(named name: String, asPDF: Bool, width: CGFloat, @ViewBuilder content: () -> some View) {
        guard let url = ExportPanel.destination("\(safeFileStem(name)).\(asPDF ? "pdf" : "png")", types: [asPDF ? .pdf : .png]) else { return }
        let page = content()
            .padding(32)
            .frame(width: width)
            .background(Color.white)
            .flowThemed(settings.appearance)
            .environment(\.colorScheme, .light)
        let renderer = ImageRenderer(content: page)
        renderer.scale = 2
        do {
            if asPDF {
                var isWritten = false
                renderer.render { size, draw in
                    var box = CGRect(origin: .zero, size: size)
                    guard let pdf = CGContext(url as CFURL, mediaBox: &box, nil) else { return }
                    pdf.beginPDFPage(nil)
                    draw(pdf)
                    pdf.endPDFPage()
                    pdf.closePDF()
                    isWritten = true
                }
                guard isWritten else { throw CocoaError(.fileWriteUnknown) }
            } else {
                guard let image = renderer.cgImage, let data = NSBitmapImageRep(cgImage: image).representation(using: .png, properties: [:]) else { throw CocoaError(.fileWriteUnknown) }
                try data.write(to: url, options: .atomic)
            }
            showToast(asPDF ? "PDF gespeichert" : "Bild gespeichert")
        } catch {
            studyError = error.localizedDescription
        }
    }
}
