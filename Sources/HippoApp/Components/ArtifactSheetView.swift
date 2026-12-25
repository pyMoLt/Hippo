import FlowUI
import HippoCore
import SwiftUI

/// Viewer for artifacts that are read: sheets, tables, source comparison, exam FAQ, timeline and pinned explanations.
struct ArtifactSheetView: View {
    @Bindable var vm: AppViewModel
    let artifact: StudyArtifact
    @State private var showQuality = false
    @State private var unverifiedNumbers: [String] = []
    @Environment(\.flowTheme) private var theme

    /// Infographic and slides are laid out already: no text document to typeset.
    private var isPicture: Bool { artifact.kind == .infographic || artifact.kind == .slideDeck }
    private var quality: StudyQualityReport? { StudyQualityReport.decode(from: artifact.payloadJSON) }

    var body: some View {
        let quality = quality
        VStack(alignment: .leading, spacing: 12) {
            titleRow(quality)
            actionRow(quality)
            SourcesDisclosureSection(vm: vm, anchors: artifact.anchors, owner: .artifact(id: artifact.id))
            if !unverifiedNumbers.isEmpty {
                FlowNote("Steht so nicht auf den belegten Seiten, bitte prüfen: %@".localizedText(unverifiedNumbers.prefix(14).joined(separator: " · ") + (unverifiedNumbers.count > 14 ? " …" : "")),
                         systemImage: "exclamationmark.triangle", tone: .warning)
            }
            if let reading = quality?.reading, !reading.isComplete {
                FlowNote("Gelesen: %@ von %@ Dokumenten, zusammen %@ des Textes, gleichmäßig verteilt. Einen kleineren Bereich liest Hippo ganz.".localizedText("\(reading.documentsRead)", "\(reading.documentsInScope)", "\(reading.textPercent) %"),
                         systemImage: "books.vertical")
            }
            Divider().opacity(0.4)
            CitationHost(vm: vm, anchors: artifact.anchors, owner: .artifact(id: artifact.id)) { showCitation in
                if showQuality, let quality {
                    StudyQualityView(report: quality)
                } else if artifact.kind == .examFAQ, let faq = artifact.payload(ExamFAQPayload.self) {
                    ExamFAQView(vm: vm, faq: faq, showCitation: showCitation)
                } else if artifact.kind == .timeline, let timeline = artifact.payload(TimelinePayload.self) {
                    StageTimelineView(steps: timeline.steps, showCitation: showCitation)
                } else if artifact.kind == .infographic, let content = artifact.payload(InfographicPayload.self) {
                    InfographicView(title: artifact.topicTitle, content: content, showCitation: showCitation)
                } else if artifact.kind == .slideDeck, let deck = artifact.payload(SlideDeckPayload.self) {
                    SlideDeckView(vm: vm, artifact: artifact, deck: deck, showCitation: showCitation)
                } else {
                    IllustratedMarkdownView(vm: vm, text: artifact.markdown, figures: quality?.figures ?? [], showCitation: showCitation)
                }
            }
        }
        .padding(18)
        .flowListCard(cornerRadius: FlowMetrics.panelRadius)
        .onChange(of: artifact.id) { _, _ in showQuality = false }
        .task(id: artifact.id) {
            unverifiedNumbers = []
            let artifact = artifact, db = vm.service.db
            unverifiedNumbers = await Task.detached { SourceNumbers.unverified(in: artifact, db: db) }.value
        }
    }

    private func titleRow(_ quality: StudyQualityReport?) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 8) {
            Image(systemName: artifact.kind.symbol)
                .foregroundStyle(theme.accentText)
            Text(verbatim: artifact.title)
                .flowFont(.headline)
                .lineLimit(2)
                .fixedSize(horizontal: false, vertical: true)
            if let quality, quality.totalKeyFacts > 0 {
                Badge(text: "\(quality.coveragePercent) %", systemImage: "checkmark.shield",
                      style: quality.coveragePercent >= 85 ? .positive : (quality.coveragePercent >= 65 ? .caution : .accent))
            }
            Spacer(minLength: 8)
            Button { vm.setArtifactPinned(artifact, !artifact.pinned); vm.openSheet?.pinned.toggle() } label: {
                Image(systemName: artifact.pinned ? "pin.fill" : "pin")
                    .foregroundStyle(artifact.pinned ? theme.accentText : .secondary)
            }
            .buttonStyle(.flowQuiet)
            .help(artifact.pinned ? "Lösen" : "Anpinnen")
            Button { vm.openSheet = nil } label: { Image(systemName: "xmark") }
                .buttonStyle(.flowQuiet)
                .help("Schließen – bleibt unter Artefakte gespeichert")
        }
    }

    private func actionRow(_ quality: StudyQualityReport?) -> some View {
        FlowLayout(spacing: 6) {
            if let quality, quality.totalKeyFacts > 0 || quality.sectionsGenerated > 1 {
                Button { withAnimation(Theme.quick) { showQuality.toggle() } } label: {
                    Label(showQuality ? "Dokument" : "Qualität", systemImage: showQuality ? "doc.text" : "checkmark.shield")
                }
            }
            if artifact.kind == .infographic {
                Button { vm.exportInfographic(artifact, asPDF: false) } label: { Label("Bild (PNG)", systemImage: "photo") }
                Button { vm.exportInfographic(artifact, asPDF: true) } label: { Label("PDF", systemImage: "doc.richtext") }
            } else if artifact.kind == .slideDeck {
                Button { vm.exportSlides(artifact, as: .powerPoint) } label: { Label("PowerPoint", systemImage: "play.rectangle") }
                    .help("Als .pptx mit Notizen, zum Bearbeiten in Keynote oder PowerPoint")
                Button { vm.exportSlides(artifact, as: .pdf) } label: { Label("PDF", systemImage: "doc.richtext") }
            } else {
                Button {
                    vm.exportStudyPDF(title: artifact.title, subtitle: artifact.scopeSummary, markdown: artifact.exportMarkdown,
                                      figures: quality?.figures ?? [], qualityReport: quality)
                } label: { Label(vm.isTypstInstalled ? "Typst-PDF" : "A4-PDF", systemImage: "doc.richtext") }
                    .help(vm.isTypstInstalled
                          ? "A4-PDF via Typst mit Inhaltsverzeichnis & Seitenzahlen exportieren"
                          : "A4-PDF exportieren (Typst optional für Inhaltsverzeichnis & Seitenzahlen)")
            }
            Button { vm.exportStudyMarkdown(title: artifact.title, markdown: artifact.readableMarkdown) } label: {
                Label("Markdown", systemImage: "doc.plaintext")
            }
            if !isPicture {
                Button {
                    vm.exportStudyLaTeX(title: artifact.title, subtitle: artifact.scopeSummary, markdown: artifact.exportMarkdown,
                                        figures: quality?.figures ?? [], qualityReport: quality)
                } label: { Label("LaTeX", systemImage: "curlybraces") }
            }
            if TableCSVExporter.containsTable(artifact.markdown) {
                Button { vm.exportTablesAsCSV(title: artifact.title, markdown: artifact.markdown) } label: {
                    Label("CSV / Excel", systemImage: "tablecells")
                }
                .help("Alle Tabellen für Excel oder Numbers speichern")
            }
            if !vm.isTypstInstalled, !isPicture {
                Button { Task { await vm.installTypstToolchain() } } label: {
                    Label(vm.isInstallingTypst ? "Typst wird geladen …" : "Typst laden", systemImage: "arrow.down.circle")
                }
                .disabled(vm.isInstallingTypst)
                .help("Für perfektes A4-Layout mit Inhaltsverzeichnis & Seitenzahlen lässt sich Typst (~15 MB, Apache-2.0) direkt laden.")
            }
        }
        .buttonStyle(.flowCompact)
    }
}

/// Oral-exam questions. With covered answers it is an exercise: think, uncover, mark as known.
struct ExamFAQView: View {
    @Bindable var vm: AppViewModel
    let faq: ExamFAQPayload
    let showCitation: (Int) -> Void
    /// Off: all answers are visible, for reading.
    @AppStorage("hippo.faqPractice") private var practice = true
    @State private var uncovered: Set<String> = []
    @Environment(\.flowTheme) private var theme

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 10) {
                FlowSegmented(selection: $practice, options: [FlowOption(true, "Üben".localizedText()), FlowOption(false, "Lesen".localizedText())], compact: true, width: 150)
                Text(verbatim: String(format: "%ld von %ld gewusst".flowLocalized, faq.entries.filter { faq.known.contains($0.id) }.count, faq.entries.count))
                    .flowFont(.caption, monospacedDigit: true)
                    .foregroundStyle(.secondary)
                Spacer()
                if practice {
                    Button {
                        withAnimation(Theme.quick) { uncovered = uncovered.isEmpty ? Set(faq.entries.map(\.id)) : [] }
                    } label: {
                        Text(flow: uncovered.isEmpty ? "Alle aufdecken" : "Alle verdecken")
                    }
                    .buttonStyle(.flowCompact)
                }
            }
            ForEach(Array(faq.entries.enumerated()), id: \.element.id) { i, entry in
                card(entry, number: i + 1)
            }
        }
        .onReceive(NotificationCenter.default.publisher(for: .init("HippoDebug"))) { note in
            if note.object as? String == "faq-uncover" { uncovered = Set(faq.entries.prefix(2).map(\.id)) }
        }
    }

    private func card(_ entry: ExamFAQEntry, number: Int) -> some View {
        let isOpen = !practice || uncovered.contains(entry.id)
        let isKnown = faq.known.contains(entry.id)
        return VStack(alignment: .leading, spacing: 10) {
            Button {
                guard practice else { return }
                withAnimation(Theme.quick) {
                    if uncovered.contains(entry.id) { uncovered.remove(entry.id) } else { uncovered.insert(entry.id) }
                }
            } label: {
                HStack(alignment: .firstTextBaseline, spacing: 10) {
                    Text(verbatim: "\(number).")
                        .flowFont(.callout, weight: .bold, monospacedDigit: true)
                        .foregroundStyle(theme.accentText)
                        .frame(width: 24, alignment: .trailing)
                    Text(verbatim: entry.question)
                        .flowFont(.callout, weight: .semibold)
                        .multilineTextAlignment(.leading)
                        .fixedSize(horizontal: false, vertical: true)
                        .frame(maxWidth: .infinity, alignment: .leading)
                    Badge(text: entry.level.displayName, style: entry.level == .pitfall ? .caution : .neutral)
                    if practice {
                        Image(systemName: "chevron.down")
                            .font(.system(size: 10, weight: .bold))
                            .foregroundStyle(.tertiary)
                            .rotationEffect(.degrees(isOpen ? 180 : 0))
                    }
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityHint(practice ? (isOpen ? "Antwort verdecken" : "Antwort aufdecken") : "")

            if isOpen {
                VStack(alignment: .leading, spacing: 10) {
                    MarkdownView(text: entry.answer, baseSize: 13, scalesWithTextSize: true, onCitation: showCitation)
                        .equatable()
                    if practice {
                        Button {
                            vm.updateFAQ { if isKnown { $0.known.remove(entry.id) } else { $0.known.insert(entry.id) } }
                        } label: {
                            Label("Gewusst", systemImage: isKnown ? "checkmark.circle.fill" : "circle")
                                .foregroundStyle(isKnown ? AnyShapeStyle(Theme.success) : AnyShapeStyle(.primary))
                        }
                        .buttonStyle(.flowCompact)
                    }
                }
                .padding(.leading, 34)
                .transition(.opacity)
            }
        }
        .padding(12)
        .background(Color.primary.opacity(0.035), in: RoundedRectangle(cornerRadius: 10, style: .continuous))
    }
}

/// Course as a vertical chain of stages.
struct StageTimelineView: View {
    let steps: [TimelineStep]
    let showCitation: (Int) -> Void
    @Environment(\.flowTheme) private var theme

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            ForEach(Array(steps.enumerated()), id: \.element.id) { i, step in
                HStack(alignment: .top, spacing: 14) {
                    rail(number: i + 1, isLast: i == steps.count - 1)
                    stage(step)
                        .padding(.bottom, i == steps.count - 1 ? 0 : 14)
                }
                .fixedSize(horizontal: false, vertical: true)
            }
        }
    }

    private func rail(number: Int, isLast: Bool) -> some View {
        VStack(spacing: 0) {
            Text(verbatim: "\(number)")
                .font(.system(size: 12, weight: .bold, design: .rounded).monospacedDigit())
                .foregroundStyle(.white)
                .frame(width: 26, height: 26)
                .background(theme.accent, in: Circle())
            if !isLast {
                Rectangle()
                    .fill(theme.accent.opacity(0.35))
                    .frame(width: 2)
                    .frame(maxHeight: .infinity)
            }
        }
        .frame(width: 26)
    }

    private func stage(_ step: TimelineStep) -> some View {
        VStack(alignment: .leading, spacing: 7) {
            HStack(alignment: .firstTextBaseline, spacing: 8) {
                if !step.stageLabel.isEmpty { Badge(text: step.stageLabel, style: .accent) }
                Text(verbatim: step.title)
                    .flowFont(.callout, weight: .semibold)
                    .fixedSize(horizontal: false, vertical: true)
                Spacer(minLength: 6)
                HStack(spacing: 4) {
                    ForEach(step.citationIndices, id: \.self) { n in
                        Button { showCitation(n) } label: { CitationNumber(index: n) }
                            .buttonStyle(.plain)
                            .help("Quelle anzeigen")
                    }
                }
            }
            if !step.timeframeOrTrigger.isEmpty {
                Label { Text(verbatim: step.timeframeOrTrigger) } icon: { Image(systemName: "clock") }
                    .flowFont(.caption, weight: .medium)
                    .foregroundStyle(.secondary)
            }
            if !step.keyFindings.isEmpty {
                VStack(alignment: .leading, spacing: 4) {
                    ForEach(Array(step.keyFindings.enumerated()), id: \.offset) { _, finding in
                        HStack(alignment: .firstTextBaseline, spacing: 7) {
                            Circle().fill(theme.accent).frame(width: 5, height: 5).offset(y: -2)
                            Text(verbatim: finding)
                                .flowFont(.callout)
                                .fixedSize(horizontal: false, vertical: true)
                        }
                    }
                }
            }
            if !step.clinicalAction.isEmpty {
                HStack(alignment: .firstTextBaseline, spacing: 7) {
                    Image(systemName: "cross.case")
                        .font(.system(size: 11, weight: .semibold))
                        .foregroundStyle(FlowTheme.positiveText)
                    Text(verbatim: step.clinicalAction)
                        .flowFont(.callout, weight: .medium)
                        .fixedSize(horizontal: false, vertical: true)
                }
                .padding(.horizontal, 10)
                .padding(.vertical, 7)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(Theme.success.opacity(0.10), in: RoundedRectangle(cornerRadius: 8, style: .continuous))
            }
        }
        .textSelection(.enabled)
        .padding(12)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Color.primary.opacity(0.035), in: RoundedRectangle(cornerRadius: 10, style: .continuous))
    }
}
