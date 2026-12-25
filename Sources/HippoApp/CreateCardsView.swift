import AppKit
import FlowUI
import HippoCore
import HippoVision
import SwiftUI

/// "Karten" subtab:
/// - FSRS-5 spaced-repetition review with source jump & Image Occlusion reveal
/// - Manual card + interactive Image Occlusion editor over extracted PDF figures/tables
/// - Optional AI flashcard assistant
/// - Daily Highlight Review from persistent Reader annotations (1-click card conversion)
/// - Standards-compliant Anki `.apkg` export
struct CreateCardsView: View {
    @Bindable var vm: AppViewModel
    @Environment(\.flowTheme) private var theme

    private enum Mode: String, CaseIterable, Identifiable {
        case review, create, highlights, deck
        var id: String { rawValue }
        var title: String {
            switch self {
            case .review: return "Wiederholen"
            case .create: return "Neu & Bild-Abdeckung"
            case .highlights: return "Markierungen"
            case .deck: return "Alle Karten"
            }
        }
    }

    @State private var mode: Mode = .review
    @State private var revealed = false
    @State private var cardShownAt = Date()

    // Manual / AI / Occlusion creation state
    @State private var newFront = ""
    @State private var newBack = ""
    @State private var newTags = ""
    @State private var aiTopic = ""
    @State private var aiCount = 6

    // Image Occlusion Editor state
    @State private var selectedFigure: FigureResultItem?
    @State private var figures: [FigureResultItem] = []
    @State private var figureFilter = ""
    @State private var shownHighlights = 100
    @State private var shownCards = 100
    @State private var occlusionPrompt = ""
    @State private var masks: [OcclusionMask] = []
    @State private var dragStart: CGPoint?
    @State private var dragCurrent: CGPoint?

    private let scheduler = FSRSScheduler()

    private var dueCards: [StudyCard] {
        let now = Date()
        return vm.studyCards.filter { $0.isDue(at: now) }
    }

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 10) {
                FlowSegmented(selection: $mode, options: Mode.allCases.map { FlowOption($0, $0.title) }, compact: true, width: nil)
                Spacer()
                Button {
                    vm.exportStudyCardsToAnki()
                } label: {
                    Label("Anki (.apkg)", systemImage: "square.and.arrow.up")
                        .flowFont(.caption, weight: .medium)
                }
                .buttonStyle(.flowCompact)
                .disabled(vm.studyCards.isEmpty)
                .help("Alle Karten dieses Bereichs als Anki-Paket (.apkg) inkl. Bild-Abdeckungen exportieren")
            }
            .frame(maxWidth: 880)
            .padding(.horizontal, 24)
            .padding(.bottom, 12)

            ScrollView {
                VStack(alignment: .leading, spacing: 18) {
                    switch mode {
                    case .review: reviewSection
                    case .create: createSection
                        .task(id: "\(figureFilter)|\(vm.scopedStudyDocumentIDs?.hashValue ?? 0)|\(vm.documents.count)") { figures = vm.scopedFiguresForStudy(filter: figureFilter, limit: 400) }
                    case .highlights: highlightsSection
                    case .deck: deckSection
                    }
                }
                .frame(maxWidth: 880, alignment: .leading)
                .padding(.horizontal, 24)
                .padding(.bottom, 32)
                .frame(maxWidth: .infinity)
            }
            .scrollContentBackground(.hidden)
        }
        .onReceive(NotificationCenter.default.publisher(for: .init("HippoDebug"))) { note in
            guard let msg = note.object as? String, msg.hasPrefix("cards-mode ") else { return }
            let target = String(msg.dropFirst("cards-mode ".count)).trimmingCharacters(in: .whitespaces)
            if let m = Mode(rawValue: target) { mode = m }
        }
    }

    // MARK: - 1. FSRS-5 Review Session

    @ViewBuilder
    private var reviewSection: some View {
        if let card = dueCards.first {
            let previews = scheduler.previewIntervals(card: card)
            VStack(alignment: .leading, spacing: 14) {
                HStack {
                    Badge(text: card.kind.displayName, style: .accent)
                    Badge(text: card.state.displayName, style: .neutral)
                    Spacer()
                    Text(verbatim: String(format: "%d fällig · Heute %d wiederholt".flowLocalized, dueCards.count, vm.studyStats.reviewsToday))
                        .flowFont(.caption, monospacedDigit: true)
                        .foregroundStyle(.secondary)
                }

                VStack(alignment: .leading, spacing: 14) {
                    if !card.front.isEmpty {
                        Text(card.shownFront(revealed: revealed))
                            .flowFont(size: 17, weight: .semibold)
                            .fixedSize(horizontal: false, vertical: true)
                    }

                    if card.kind == .occlusion && !card.figureImagePath.isEmpty {
                        OcclusionDisplayView(
                            imagePath: vm.picturePath(card.figureImagePath, figureID: card.figureID),
                            masks: card.occlusions,
                            revealed: revealed
                        )
                    }

                    if revealed {
                        Divider().opacity(0.4)
                        if !card.back.isEmpty {
                            Text(card.back)
                                .flowFont(.body)
                                .fixedSize(horizontal: false, vertical: true)
                        }
                        if !card.sourceTitle.isEmpty {
                            HStack(spacing: 8) {
                                Image(systemName: "book.pages")
                                    .foregroundStyle(theme.accentText)
                                    .font(.system(size: 11.5))
                                Text(verbatim: "\(card.sourceTitle) · \(HippoFormat.page(card.pageNumber))")
                                    .flowFont(.caption)
                                    .foregroundStyle(.secondary)
                                Spacer()
                                if !card.documentID.isEmpty {
                                    Button {
                                        vm.openStudySource(documentID: card.documentID, page: card.pageNumber, highlight: card.back)
                                    } label: {
                                        Label("Im Reader öffnen", systemImage: "text.viewfinder")
                                            .flowFont(.caption, weight: .medium)
                                    }
                                    .buttonStyle(.flowCompact)
                                }
                            }
                            .padding(.top, 4)
                        }
                    }
                }
                .padding(20)
                .frame(maxWidth: .infinity, minHeight: 210, alignment: .topLeading)
                .flowCard()

                if !revealed {
                    Button {
                        withAnimation(Theme.quick) { revealed = true }
                    } label: {
                        Text(flow: "Antwort anzeigen")
                            .frame(maxWidth: .infinity)
                            .frame(height: 36)
                    }
                    .buttonStyle(.flowPrimary)
                    .keyboardShortcut(.space, modifiers: [])
                } else {
                    HStack(spacing: 10) {
                        ForEach(FSRSRating.allCases) { rating in
                            Button {
                                let ms = Int(Date().timeIntervalSince(cardShownAt) * 1000)
                                vm.reviewStudyCard(card, rating: rating, elapsedMs: ms)
                                revealed = false
                                cardShownAt = Date()
                            } label: {
                                VStack(spacing: 2) {
                                    Text(flow: rating.displayName)
                                        .flowFont(.callout, weight: .semibold)
                                    Text(previews[rating] ?? "")
                                        .flowFont(.caption2, monospacedDigit: true)
                                        .foregroundStyle(.secondary)
                                }
                                .frame(maxWidth: .infinity)
                                .padding(.vertical, 9)
                                .background(ratingTint(rating).opacity(0.14), in: RoundedRectangle(cornerRadius: 10, style: .continuous))
                                .overlay(
                                    RoundedRectangle(cornerRadius: 10, style: .continuous)
                                        .strokeBorder(ratingTint(rating).opacity(0.35), lineWidth: 0.75)
                                )
                            }
                            .buttonStyle(.plain)
                            .keyboardShortcut(KeyEquivalent(Character("\((FSRSRating.allCases.firstIndex(of: rating) ?? 0) + 1)")), modifiers: [])
                            .help("Taste %@".localizedText("\((FSRSRating.allCases.firstIndex(of: rating) ?? 0) + 1)"))
                        }
                    }
                }
            }
        } else {
            VStack(spacing: 12) {
                HippoMascotView(pose: .reading, size: 80)
                Text(flow: vm.studyCards.isEmpty ? "Noch keine Karteikarten in diesem Bereich" : "Alle fälligen Karten erledigt!")
                    .flowFont(.title3, weight: .semibold)
                Text(flow: vm.studyCards.isEmpty
                     ? "Erstelle eigene Karten, Bild-Abdeckungen direkt auf deinen Abbildungen oder übernimm Reader-Markierungen mit einem Klick."
                     : "Für heute ist alles wiederholt. Du kannst neue Karten hinzufügen oder Markierungen wiederholen.")
                    .flowFont(.callout)
                    .foregroundStyle(.secondary)
                    .multilineTextAlignment(.center)
                    .frame(maxWidth: 440)
                HStack(spacing: 10) {
                    Button { mode = .create } label: {
                        Label("Karte / Bild-Abdeckung erstellen", systemImage: "plus")
                    }
                    .buttonStyle(.flowPrimary)
                    if !vm.studyHighlights.isEmpty {
                        Button { mode = .highlights } label: {
                            Label("Aus Markierungen übernehmen", systemImage: "highlighter")
                        }
                        .buttonStyle(.flowCompact)
                    }
                }
                .padding(.top, 4)
            }
            .frame(maxWidth: .infinity)
            .padding(.vertical, 48)
            .flowCard()
        }
    }

    private func ratingTint(_ rating: FSRSRating) -> Color {
        switch rating {
        case .again: return Color.red
        case .hard: return Theme.warning
        case .good: return Theme.success
        case .easy: return theme.accent
        }
    }

    // MARK: - 2. Create Manual Card, AI Drafts & Interactive Image Occlusion

    private var createSection: some View {
        VStack(alignment: .leading, spacing: 18) {
            // A. Image Occlusion directly on extracted PDF figures / tables
            FlowGroup("Abbildungen & Tabellen abdecken", footer: "Wähle eine Abbildung oder Tabelle aus deiner Bibliothek und ziehe mit der Maus Abdeck-Rechtecke direkt über Beschriftungen oder Werte.") {
                if !figures.isEmpty || !figureFilter.isEmpty {
                    TextField("Abbildungen filtern, z. B. „EKG“".flowLocalized, text: $figureFilter)
                        .flowField()
                        .padding([.horizontal, .top], 12)
                }
                if figures.isEmpty, !figureFilter.isEmpty {
                    FlowRow("Keine passenden Abbildungen", systemImage: "photo") { EmptyView() }
                } else if figures.isEmpty {
                    FlowRow("Keine Abbildungen im gewählten Bereich", caption: "Importiere PDFs oder erweitere die Auswahl links", systemImage: "photo") { EmptyView() }
                } else {
                    ScrollView(.horizontal, showsIndicators: false) {
                        LazyHStack(spacing: 10) {
                            ForEach(figures) { fig in
                                let active = selectedFigure?.id == fig.id
                                Button {
                                    selectedFigure = fig
                                    masks = []
                                    occlusionPrompt = fig.caption.isEmpty ? fig.label.shownFigureLabel : fig.caption.shownFigureCaption
                                } label: {
                                    VStack(alignment: .leading, spacing: 4) {
                                        AssetImage(path: fig.croppedImagePath, maxHeight: 74, cornerRadius: 8,
                                                   documentPath: fig.documentPath, pageNumber: fig.pageNumber, figure: fig)
                                            .frame(width: 112, height: 74)
                                            .clipped()
                                        Text(fig.label.shownFigureLabel)
                                            .flowFont(.caption2, weight: .semibold)
                                            .lineLimit(1)
                                            .frame(width: 112, alignment: .leading)
                                    }
                                    .padding(6)
                                    .background(active ? theme.accent.opacity(0.14) : Color.primary.opacity(0.03), in: RoundedRectangle(cornerRadius: 10, style: .continuous))
                                    .overlay(RoundedRectangle(cornerRadius: 10, style: .continuous).strokeBorder(active ? theme.accent : Color.primary.opacity(0.08), lineWidth: active ? 1.5 : 0.75))
                                }
                                .buttonStyle(.plain)
                            }
                        }
                        .padding(12)
                    }

                    if let fig = selectedFigure {
                        VStack(alignment: .leading, spacing: 10) {
                            TextField("Frage / Hinweis zur Abbildung".flowLocalized, text: $occlusionPrompt)
                                .textFieldStyle(.roundedBorder)

                            OcclusionEditorCanvas(
                                imagePath: fig.croppedImagePath,
                                figure: fig,
                                masks: $masks,
                                dragStart: $dragStart,
                                dragCurrent: $dragCurrent
                            )

                            HStack {
                                Text(verbatim: String(format: "%d Abdeckungen (Klick auf Feld zum Entfernen)".flowLocalized, masks.count))
                                    .flowFont(.caption)
                                    .foregroundStyle(.secondary)
                                Spacer()
                                if !masks.isEmpty {
                                    Button("Leeren") { masks.removeAll() }
                                        .buttonStyle(.flowCompact)
                                }
                                Button {
                                    let resolvedPath = PDFVisionPipeline.ensureCroppedFigureExists(fig)
                                    let card = StudyCard(
                                        documentID: fig.documentID,
                                        collectionID: vm.primaryScopedCollectionID,
                                        figureID: fig.id,
                                        figureImagePath: resolvedPath.isEmpty ? fig.croppedImagePath : resolvedPath,
                                        pageNumber: fig.pageNumber,
                                        sourceTitle: HippoTextSanitizer.displayTitle(fig.documentTitle),
                                        kind: .occlusion,
                                        front: occlusionPrompt.isEmpty ? fig.label.shownFigureLabel : occlusionPrompt,
                                        back: fig.caption.shownFigureCaption,
                                        occlusions: masks,
                                        tags: ["Image Occlusion"]
                                    )
                                    vm.saveStudyCard(card)
                                    masks.removeAll()
                                    vm.showToast("Bild-Abdeckung gespeichert")
                                } label: {
                                    Label("Als Karte speichern", systemImage: "checkmark")
                                }
                                .buttonStyle(.flowPrimary)
                                .disabled(masks.isEmpty)
                            }
                        }
                        .padding(14)
                    }
                }
            }

            // B. Manual Text Flashcard
            FlowGroup("Neue Text-Karteikarte") {
                VStack(alignment: .leading, spacing: 10) {
                    TextField("Vorderseite (Frage oder Merksatz)".flowLocalized, text: $newFront)
                        .textFieldStyle(.roundedBorder)
                    TextField("Rückseite (Antwort, Dosierung, Kriterium)".flowLocalized, text: $newBack, axis: .vertical)
                        .lineLimit(3...6)
                        .textFieldStyle(.roundedBorder)
                    HStack {
                        TextField("Schlagwörter (kommagetrennt, optional)".flowLocalized, text: $newTags)
                            .textFieldStyle(.roundedBorder)
                        Button {
                            let tags = newTags.split(separator: ",").map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }
                            let card = StudyCard(
                                collectionID: vm.primaryScopedCollectionID,
                                sourceTitle: vm.scopeSummary,
                                kind: .basic,
                                front: newFront.trimmingCharacters(in: .whitespacesAndNewlines),
                                back: newBack.trimmingCharacters(in: .whitespacesAndNewlines),
                                tags: tags
                            )
                            vm.saveStudyCard(card)
                            newFront = ""
                            newBack = ""
                            newTags = ""
                            vm.showToast("Karteikarte gespeichert")
                        } label: {
                            Label("Speichern", systemImage: "plus")
                        }
                        .buttonStyle(.flowPrimary)
                        .disabled(newFront.trimmingCharacters(in: .whitespaces).isEmpty || newBack.trimmingCharacters(in: .whitespaces).isEmpty)
                    }
                }
                .padding(14)
            }

            // C. Automatic Flashcards: Numeric Cloze without a language model + Parallel AI Flashcard Assistant
            FlowGroup("Karten automatisch erstellen", footer: "„Lückentexte aus Zahlen“ macht aus Grenzwerten, Dosierungen und Zeitangaben deiner Dokumente sofort Karten, ganz ohne Sprachmodell. „Fragen mit KI“ lässt dein Sprachmodell Fragen zu Definitionen und Zusammenhängen schreiben.") {
                VStack(alignment: .leading, spacing: 10) {
                    HStack(spacing: 10) {
                        TextField("Thema, z. B. „Präeklampsie Therapie & Grenzwerte“".flowLocalized, text: $aiTopic)
                            .textFieldStyle(.roundedBorder)
                        Stepper("\(aiCount)", value: $aiCount, in: 3...16)
                            .fixedSize()
                    }
                    HStack(spacing: 10) {
                        Button {
                            Task { _ = await vm.generateNumericClozeCards(topic: aiTopic, limit: max(8, aiCount)) }
                        } label: {
                            Label("Lückentexte aus Zahlen", systemImage: "number.square")
                                .frame(maxWidth: .infinity)
                        }
                        .buttonStyle(.flow)
                        .disabled(vm.isGeneratingStudyContent)

                        Button {
                            Task { _ = await vm.generateAIFlashcards(topic: aiTopic, count: aiCount) }
                        } label: {
                            Label("Fragen mit KI", systemImage: "sparkles")
                                .frame(maxWidth: .infinity)
                        }
                        .buttonStyle(.flowPrimary)
                        .disabled(vm.isGeneratingStudyContent)
                    }
                }
                .padding(14)
            }
        }
    }

    // MARK: - 3. Daily Highlight Review (from Reader annotations)

    @ViewBuilder
    private var highlightsSection: some View {
        if vm.studyHighlights.isEmpty {
            VStack(spacing: 10) {
                Image(systemName: "highlighter")
                    .font(.system(size: 28))
                    .foregroundStyle(.tertiary)
                Text(flow: "Noch keine Reader-Markierungen in dieser Auswahl")
                    .flowFont(.headline)
                Text(flow: "Markiere wichtige Stellen, Prüfungsfallen oder Merksätze direkt im Reader – sie erscheinen automatisch hier zur täglichen Wiederholung.")
                    .flowFont(.caption)
                    .foregroundStyle(.secondary)
                    .multilineTextAlignment(.center)
                    .frame(maxWidth: 420)
            }
            .frame(maxWidth: .infinity)
            .padding(.vertical, 44)
            .flowCard()
        } else {
            FlowGroup("Gespeicherte Markierungen & Randnotizen (%@)".localizedText("\(vm.studyHighlights.count)")) {
                ForEach(vm.studyHighlights.prefix(shownHighlights)) { item in
                    VStack(alignment: .leading, spacing: 6) {
                        HStack(spacing: 8) {
                            Circle()
                                .fill(annotationDotColor(item.annotation.color))
                                .frame(width: 9, height: 9)
                            Text(flow: item.annotation.color.displayName)
                                .flowFont(.caption, weight: .semibold)
                            Text("·").foregroundStyle(.tertiary)
                            Text(verbatim: "\(HippoTextSanitizer.displayTitle(item.documentTitle)) · \(HippoFormat.page(item.annotation.pageNumber))")
                                .flowFont(.caption)
                                .foregroundStyle(.secondary)
                                .lineLimit(1)
                            Spacer()
                            Button {
                                vm.openStudySource(documentID: item.annotation.documentID, page: item.annotation.pageNumber, highlight: item.annotation.selectedText)
                            } label: {
                                Label("Reader", systemImage: "text.viewfinder")
                            }
                            .buttonStyle(.flowCompact)
                            Button {
                                vm.convertHighlightToCard(item)
                            } label: {
                                Label("Als Karte", systemImage: "plus.rectangle.on.rectangle")
                            }
                            .buttonStyle(.flowPrimary)
                        }
                        if !item.annotation.selectedText.isEmpty {
                            Text("„\(item.annotation.selectedText)“")
                                .flowFont(.callout)
                                .fixedSize(horizontal: false, vertical: true)
                        }
                        if !item.annotation.noteText.isEmpty {
                            Text(item.annotation.noteText)
                                .flowFont(.caption)
                                .foregroundStyle(.secondary)
                        }
                    }
                    .padding(14)
                }
                moreRow(vm.studyHighlights.count - shownHighlights) { shownHighlights += 100 }
            }
        }
    }

    /// Long lists grow on request: thousands of rows at once would slow the page down.
    @ViewBuilder
    private func moreRow(_ remaining: Int, action: @escaping () -> Void) -> some View {
        if remaining > 0 {
            Button(action: action) { Text(verbatim: "Weitere anzeigen (%@)".localizedText("\(remaining)")).frame(maxWidth: .infinity) }
                .buttonStyle(.flowQuiet)
                .padding(8)
        }
    }

    // MARK: - 4. All Cards Browser

    @ViewBuilder
    private var deckSection: some View {
        if vm.studyCards.isEmpty {
            FlowGroup { FlowEmptyState(symbol: "rectangle.stack", title: "Noch keine Karten angelegt", message: "Unter „Neu & Bild-Abdeckung“ legst du Karten an oder lässt sie erstellen.".flowLocalized) }
        } else {
            FlowGroup("Alle Karten (%@)".localizedText("\(vm.studyCards.count)")) {
                ForEach(vm.studyCards.prefix(shownCards)) { card in
                    FlowRow(card.shownFront(revealed: true),
                            caption: "\(card.kind.displayName.flowLocalized) · \(card.state.displayName.flowLocalized) · \(card.sourceTitle.isEmpty ? "–" : card.sourceTitle)",
                            systemImage: card.kind.symbol) {
                        HStack(spacing: 6) {
                            if !card.documentID.isEmpty {
                                Button {
                                    vm.openStudySource(documentID: card.documentID, page: card.pageNumber, highlight: card.back)
                                } label: { Image(systemName: "text.viewfinder") }
                                    .buttonStyle(.flowQuiet)
                                    .help("Quelle im Reader öffnen")
                            }
                            Button { vm.deleteStudyCard(id: card.id) } label: { Image(systemName: "trash") }
                                .buttonStyle(.flowQuiet)
                                .help("Karte löschen")
                        }
                    }
                }
                moreRow(vm.studyCards.count - shownCards) { shownCards += 100 }
            }
        }
    }

    private func annotationDotColor(_ color: AnnotationColor) -> Color {
        switch color {
        case .yellow: return .yellow
        case .red: return .red
        case .blue: return .blue
        case .green: return .green
        }
    }
}

// MARK: - Interactive Image Occlusion Views

private struct OcclusionDisplayView: View {
    let imagePath: String
    let masks: [OcclusionMask]
    let revealed: Bool
    @Environment(\.flowTheme) private var theme

    var body: some View {
        if let nsImg = NSImage(contentsOfFile: imagePath) {
            let aspect = nsImg.size.height > 0 ? nsImg.size.width / nsImg.size.height : 1.5
            GeometryReader { geo in
                ZStack(alignment: .topLeading) {
                    Image(nsImage: nsImg)
                        .resizable()
                        .scaledToFit()
                        .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
                    ForEach(masks) { mask in
                        RoundedRectangle(cornerRadius: 5, style: .continuous)
                            .fill(revealed ? theme.accent.opacity(0.14) : theme.accent)
                            .overlay(
                                RoundedRectangle(cornerRadius: 5, style: .continuous)
                                    .strokeBorder(revealed ? theme.accent : Color.white.opacity(0.9),
                                                  style: StrokeStyle(lineWidth: 1.5, dash: revealed ? [4, 3] : []))
                            )
                            .frame(width: mask.width * geo.size.width, height: mask.height * geo.size.height)
                            .offset(x: mask.x * geo.size.width, y: mask.y * geo.size.height)
                    }
                }
            }
            .aspectRatio(aspect, contentMode: .fit)
            .frame(maxHeight: 320)
        }
    }
}

private struct OcclusionEditorCanvas: View {
    let imagePath: String
    let figure: FigureResultItem
    @Binding var masks: [OcclusionMask]
    @Binding var dragStart: CGPoint?
    @Binding var dragCurrent: CGPoint?
    @Environment(\.flowTheme) private var theme

    var body: some View {
        AssetImageLoader(request: AssetImageRequest(path: imagePath, documentPath: figure.documentPath, pageNumber: figure.pageNumber, figure: figure)) { nsImg in
            let aspect = nsImg.size.height > 0 ? nsImg.size.width / nsImg.size.height : 1.5
            GeometryReader { geo in
                ZStack(alignment: .topLeading) {
                    Image(nsImage: nsImg)
                        .resizable()
                        .scaledToFit()
                        .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))

                    ForEach(masks) { mask in
                        RoundedRectangle(cornerRadius: 5, style: .continuous)
                            .fill(theme.accent.opacity(0.75))
                            .overlay(RoundedRectangle(cornerRadius: 5, style: .continuous).strokeBorder(.white, lineWidth: 1.5))
                            .frame(width: mask.width * geo.size.width, height: mask.height * geo.size.height)
                            .offset(x: mask.x * geo.size.width, y: mask.y * geo.size.height)
                            .onTapGesture {
                                masks.removeAll { $0.id == mask.id }
                            }
                    }

                    if let start = dragStart, let cur = dragCurrent {
                        let rect = normalizedRect(from: start, to: cur, in: geo.size)
                        RoundedRectangle(cornerRadius: 5, style: .continuous)
                            .fill(theme.accent.opacity(0.35))
                            .overlay(RoundedRectangle(cornerRadius: 5, style: .continuous).strokeBorder(theme.accent, lineWidth: 2))
                            .frame(width: rect.width * geo.size.width, height: rect.height * geo.size.height)
                            .offset(x: rect.minX * geo.size.width, y: rect.minY * geo.size.height)
                    }
                }
                .contentShape(Rectangle())
                .gesture(
                    DragGesture(minimumDistance: 6)
                        .onChanged { value in
                            if dragStart == nil { dragStart = value.startLocation }
                            dragCurrent = value.location
                        }
                        .onEnded { value in
                            let start = dragStart ?? value.startLocation
                            let rect = normalizedRect(from: start, to: value.location, in: geo.size)
                            if rect.width >= 0.03 && rect.height >= 0.03 {
                                masks.append(OcclusionMask(x: rect.minX, y: rect.minY, width: rect.width, height: rect.height))
                            }
                            dragStart = nil
                            dragCurrent = nil
                        }
                )
            }
            .aspectRatio(aspect, contentMode: .fit)
            .frame(maxHeight: 300)
        } placeholder: { _ in
            RoundedRectangle(cornerRadius: 10, style: .continuous)
                .fill(Color.primary.opacity(0.05))
                .frame(height: 300)
        }
    }

    private func normalizedRect(from a: CGPoint, to b: CGPoint, in size: CGSize) -> CGRect {
        guard size.width > 0, size.height > 0 else { return .zero }
        let minX = max(0, min(a.x, b.x) / size.width)
        let minY = max(0, min(a.y, b.y) / size.height)
        let maxX = min(1, max(a.x, b.x) / size.width)
        let maxY = min(1, max(a.y, b.y) / size.height)
        return CGRect(x: minX, y: minY, width: max(0, maxX - minX), height: max(0, maxY - minY))
    }
}
