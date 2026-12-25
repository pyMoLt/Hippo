import FlowUI
import HippoCore
import SwiftUI

/// Text of a study document with its figures between the paragraphs. A click on a figure opens its page.
struct IllustratedMarkdownView: View {
    let vm: AppViewModel
    let text: String
    let figures: [StudyFigureManifestEntry]
    let showCitation: (Int) -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            ForEach(Array(StudyTextFinisher.parts(of: text, figures: figures).enumerated()), id: \.offset) { _, part in
                switch part {
                case .text(let text):
                    MarkdownView(text: text, baseSize: 13.5, scalesWithTextSize: true, onCitation: showCitation).equatable()
                case .figure(let figure):
                    figureView(figure)
                }
            }
        }
    }

    private func figureView(_ entry: StudyFigureManifestEntry) -> some View {
        let anchor = SourceAnchor(index: 0, documentID: entry.documentID, documentTitle: entry.documentTitle,
                                  pageNumber: entry.pageNumber, figureID: entry.figureID)
        let figure = vm.figure(of: anchor)
        return Button {
            vm.openInReader(anchor: SourceAnchor(index: 0, documentID: entry.documentID, documentTitle: entry.documentTitle,
                                                 pageNumber: entry.pageNumber, figureID: entry.figureID, bbox: figure?.bbox))
        } label: {
            VStack(alignment: .leading, spacing: 6) {
                AssetImage(path: entry.imagePath, maxHeight: 280, documentPath: figure?.documentPath ?? "", pageNumber: entry.pageNumber, figure: figure)
                Text(verbatim: entry.sourceLine).flowFont(.caption).foregroundStyle(.secondary)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .help("Im Reader öffnen")
    }
}
