import FlowUI
import HippoCore
import SwiftUI

/// How well a generated sheet covers its sources.
struct StudyQualityView: View {
    let report: StudyQualityReport

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Grid(horizontalSpacing: 10, verticalSpacing: 10) {
                GridRow {
                    qualityTile(title: "Abdeckung", value: "\(report.coveragePercent) %", subtitle: report.totalKeyFacts > 0 ? "%@ Kernfakten".localizedText("\(report.coveredKeyFacts)/\(report.totalKeyFacts)") : report.depth.displayName, accent: report.coveragePercent >= 85)
                    qualityTile(title: "Quellen", value: "\(report.totalSourceDocuments)", subtitle: report.reading.map { "von %@ Dokumenten".localizedText("\($0.documentsInScope)") } ?? "%@ Abschnitte".localizedText("\(report.sectionsGenerated)"), accent: false)
                    qualityTile(title: "Belege & Abb.", value: "\(report.verifiedQuoteCount)", subtitle: report.figuresReferenced == 1 ? "1 Abbildung" : "%@ Abbildungen".localizedText("\(report.figuresReferenced)"), accent: false)
                    qualityTile(title: "Leistung", value: String(format: "%.1f s", report.durationSeconds), subtitle: StudyQualityReport.parallelText(report.parallelSlotsUsed), accent: false)
                }
            }
            .fixedSize(horizontal: false, vertical: true)

            if report.contradictionsFound > 0 {
                FlowNote(String(format: "%d potenzielle Quellen-Abweichungen erkannt und im Text markiert.".flowLocalized, report.contradictionsFound), systemImage: "arrow.left.arrow.right")
            }

            if !report.compressionWarnings.isEmpty {
                FlowNote(String(format: "%d Abschnitte automatisch auf Detailverlust geprüft (Split-Retry bei Bedarf).".flowLocalized, report.compressionWarnings.count), systemImage: "text.magnifyingglass")
            }

            if !report.missingFactSummaries.isEmpty {
                VStack(alignment: .leading, spacing: 6) {
                    Text(flow: "Noch nicht vollständig abgedeckte Kernfakten")
                        .flowFont(.caption, weight: .bold)
                        .foregroundStyle(.secondary)
                    ForEach(report.missingFactSummaries, id: \.self) { fact in
                        HStack(alignment: .top, spacing: 6) {
                            Image(systemName: "circle.dashed")
                                .font(.system(size: 10))
                                .foregroundStyle(FlowTheme.cautionText)
                                .padding(.top, 3)
                            Text(fact)
                                .flowFont(.caption)
                                .fixedSize(horizontal: false, vertical: true)
                        }
                    }
                }
                .padding(12)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(Theme.warning.opacity(0.08), in: RoundedRectangle(cornerRadius: 10, style: .continuous))
            }
        }
    }

    private func qualityTile(title: String, value: String, subtitle: String, accent: Bool) -> some View {
        VStack(alignment: .leading, spacing: 3) {
            Text(flow: title)
                .flowFont(.caption2, weight: .semibold)
                .foregroundStyle(.secondary)
            Text(value)
                .flowFont(.title3, weight: .bold, monospacedDigit: true)
                .foregroundStyle(accent ? Theme.success : .primary)
            Text(flow: subtitle)
                .flowFont(.caption2)
                .foregroundStyle(.secondary)
                .lineLimit(1)
        }
        .padding(10)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Color.primary.opacity(0.035), in: RoundedRectangle(cornerRadius: 10, style: .continuous))
    }
}
