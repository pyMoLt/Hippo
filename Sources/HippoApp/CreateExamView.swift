import FlowUI
import HippoCore
import SwiftUI

/// "Prüfung" subtab:
/// - IMPP-style 5-option MC quiz with source citations & automatic mistake logging
/// - Stepwise Key-Feature clinical case simulator
/// - Active Recall / Feynman evaluator ("Erkläre es Hippo") via text OR local voice transcription
/// - Persistent Mistake Log with 1-click conversion into FSRS-5 flashcards
struct CreateExamView: View {
    @Bindable var vm: AppViewModel
    @Bindable var voiceController: PodcastPlayerController
    @Environment(\.flowTheme) private var theme

    private enum ExamFilter: String, CaseIterable, Identifiable {
        case all, gap, partial, covered
        var id: String { rawValue }
        var title: String {
            switch self {
            case .all: return "Alle"
            case .gap: return "Lücken"
            case .partial: return "Teilweise"
            case .covered: return "Abgedeckt"
            }
        }
    }

    // Input for new content. The content itself (with answers and notes) is an artifact and lives in the view model.
    @State private var quizTopic = ""
    @State private var quizCount = 5
    @State private var startAsSimulation = false
    @State private var examFocus = ""
    @State private var showExamFocus = false
    @State private var caseTopic = ""
    @State private var feynmanTopic = ""
    @State private var feynmanInput = ""

    // Past Exam Questions (Altfragen) state
    @State private var pastExamPasteText = ""
    @State private var pastExamFilter: ExamFilter = .all

    var body: some View {
        VStack(spacing: 0) {
            HStack {
                FlowSegmented(selection: $vm.examMode, options: ExamWorkspaceMode.allCases.map { FlowOption($0, $0.title) }, compact: true, width: nil)
                Spacer()
                if !vm.studyMistakes.isEmpty {
                    Badge(text: vm.mistakeCountLabel, style: .caution)
                }
            }
            .frame(maxWidth: 880)
            .padding(.horizontal, 24)
            .padding(.bottom, 12)

            ScrollView {
                VStack(alignment: .leading, spacing: 18) {
                    switch vm.examMode {
                    case .mcQuiz: mcQuizSection
                    case .clinicalCase: clinicalCaseSection
                    case .feynman: feynmanSection
                    case .pastExams: pastExamsSection
                    case .mistakes: mistakesSection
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
            guard let msg = note.object as? String, msg.hasPrefix("exam-mode ") else { return }
            let target = String(msg.dropFirst("exam-mode ".count)).trimmingCharacters(in: .whitespaces)
            if let m = ExamWorkspaceMode(rawValue: target) { vm.examMode = m }
        }
        .onAppear(perform: restoreFeynmanInput)
        .onChange(of: vm.openFeynman?.id) { _, _ in restoreFeynmanInput() }
    }

    /// Shows the explanation that belongs to the open evaluation.
    private func restoreFeynmanInput() {
        guard let open = vm.openFeynman, feynmanInput.isEmpty || feynmanTopic != open.payload.topic else { return }
        feynmanTopic = open.payload.topic
        feynmanInput = open.payload.explanation
    }

    // MARK: - 1. IMPP-MC-Quiz & Prüfungs-Simulator (90 s / Frage, 60 % Bestehensgrenze)

    private func submitExamSimulation() {
        guard let quiz = vm.openQuiz?.payload, quiz.isSimulation, !quiz.isSubmitted else { return }
        vm.updateQuiz { $0.isSubmitted = true }
        for question in quiz.questions where quiz.answers[question.id] != question.correctIndex {
            recordMistake(question, chosen: quiz.answers[question.id])
        }
    }

    private func recordMistake(_ question: MCQuestion, chosen: Int?) {
        let chosenText = chosen.flatMap { question.options.indices.contains($0) ? question.options[$0] : nil } ?? "Nicht beantwortet".flowLocalized
        vm.recordStudyMistake(StudyMistakeEntry(
            collectionID: vm.openQuiz?.artifact.collectionID ?? vm.primaryScopedCollectionID,
            documentID: question.sourceDocumentID,
            pageNumber: question.pageNumber,
            sourceTitle: question.sourceTitle,
            question: question.stem,
            chosenAnswer: chosenText,
            correctAnswer: question.options[question.correctIndex],
            explanation: question.standaloneExplanation
        ))
    }

    private var mcQuizSection: some View {
        VStack(alignment: .leading, spacing: 16) {
            FlowGroup("IMPP-MC-Quiz erstellen", footer: "Fragen mit fünf Antworten (A–E) aus deinem Bereich. Im Prüfungs-Simulator hast du 90 Sekunden je Frage und siehst die Auswertung erst nach der Abgabe (bestanden ab 60 %).") {
                VStack(alignment: .leading, spacing: 10) {
                    HStack(spacing: 10) {
                        TextField("Thema, z. B. „Präeklampsie & HELLP-Syndrom“".flowLocalized, text: $quizTopic)
                            .textFieldStyle(.roundedBorder)
                        Stepper("\(quizCount)", value: $quizCount, in: 3...15)
                            .fixedSize()
                        FocusPromptButton(isShown: $showExamFocus, hasText: !examFocus.isEmpty)
                        Button {
                            Task { await vm.generateMCQuiz(topic: quizTopic, count: quizCount, focus: examFocus, asSimulation: startAsSimulation) }
                        } label: {
                            Label(startAsSimulation ? "Prüfung starten" : "Quiz starten", systemImage: startAsSimulation ? "timer" : "sparkles")
                        }
                        .buttonStyle(.flowPrimary)
                        .disabled(vm.isGeneratingStudyContent)
                    }
                    if showExamFocus { FocusPromptEditor(text: $examFocus) }

                    HStack(spacing: 10) {
                        Toggle(isOn: $startAsSimulation) {
                            Text(flow: "Prüfungs-Simulator (90 s/Frage · 60 % Bestehensgrenze)")
                                .flowFont(.caption, weight: .medium)
                        }
                        .toggleStyle(.checkbox)
                        Spacer()
                    }
                }
                .padding(14)
            }

            if let open = vm.openQuiz {
                quizHeader(open)
                SourcesDisclosureSection(vm: vm, anchors: open.artifact.anchors, owner: .artifact(id: open.id))
                CitationHost(vm: vm, anchors: open.artifact.anchors, owner: .artifact(id: open.id)) { showCitation in
                    VStack(alignment: .leading, spacing: 16) {
                        ForEach(Array(open.payload.questions.enumerated()), id: \.element.id) { idx, question in
                            mcQuestionCard(index: idx + 1, question: question, quiz: open.payload, showCitation: showCitation)
                        }
                    }
                }
            }
        }
    }

    @ViewBuilder
    private func quizHeader(_ open: OpenArtifact<MCQuizPayload>) -> some View {
        let quiz = open.payload
        HStack(spacing: 10) {
            if quiz.isSimulation && !quiz.isSubmitted {
                Badge(
                    text: String(format: "%02d:%02d", max(0, quiz.remainingSeconds) / 60, max(0, quiz.remainingSeconds) % 60),
                    systemImage: "timer",
                    style: quiz.remainingSeconds <= 60 ? .caution : .accent
                )
                Text(verbatim: String(format: "%d / %d markiert".flowLocalized, quiz.answeredCount, quiz.questions.count))
                    .flowFont(.callout, weight: .semibold, monospacedDigit: true)
                Spacer()
                Button(action: submitExamSimulation) {
                    Label("Abgeben & Auswerten", systemImage: "checkmark.seal.fill")
                }
                .buttonStyle(.flowPrimary)
            } else {
                Text(verbatim: String(format: "Fortschritt: %d / %d beantwortet · %d richtig (%d %%)".flowLocalized,
                                      quiz.answeredCount, quiz.questions.count, quiz.correctCount, quiz.percent))
                    .flowFont(.callout, weight: .semibold, monospacedDigit: true)
                Spacer()
                if quiz.isFinished {
                    Button {
                        vm.updateQuiz { $0 = MCQuizPayload(questions: $0.questions.shuffled(), isSimulation: $0.isSimulation) }
                    } label: { Label("Nochmal üben", systemImage: "arrow.counterclockwise") }
                        .buttonStyle(.flowCompact)
                }
            }
        }
        // The clock stops when the view is left and goes on when the exam is opened again.
        .task(id: "\(open.id)-\(quiz.isSubmitted)") {
            guard quiz.isSimulation, !quiz.isSubmitted else { return }
            while !Task.isCancelled, let current = vm.openQuiz, current.id == open.id, !current.payload.isSubmitted {
                guard current.payload.remainingSeconds > 0 else { return submitExamSimulation() }
                try? await Task.sleep(for: .seconds(1))
                guard !Task.isCancelled else { return }
                vm.tickQuiz()
            }
        }

        if quiz.isSimulation && quiz.isSubmitted {
            let passed = quiz.percent >= MCQuizPayload.passPercent
            HStack(spacing: 12) {
                Image(systemName: passed ? "checkmark.seal.fill" : "exclamationmark.triangle.fill")
                    .font(.system(size: 22))
                    .foregroundStyle(passed ? Theme.success : Theme.warning)
                VStack(alignment: .leading, spacing: 2) {
                    Text(flow: passed ? "Prüfung bestanden" : "Noch nicht bestanden (Grenze: 60 %)")
                        .flowFont(.headline)
                    Text(verbatim: String(format: "%d von %d Fragen richtig (%d %%) · Dauer: %d:%02d Min. · Falsche Fragen wurden ins Fehlerprotokoll übernommen.".flowLocalized,
                                          quiz.correctCount, quiz.questions.count, quiz.percent, quiz.elapsedSeconds / 60, quiz.elapsedSeconds % 60))
                        .flowFont(.caption)
                        .foregroundStyle(.secondary)
                }
                Spacer()
                Badge(text: "\(quiz.percent) %", style: passed ? .positive : .caution)
            }
            .padding(14)
            .flowCard(highlighted: passed)
        }
    }

    private func mcQuestionCard(index: Int, question: MCQuestion, quiz: MCQuizPayload, showCitation: @escaping (Int) -> Void) -> some View {
        let picked = quiz.answers[question.id]
        let revealResult = quiz.isSimulation ? quiz.isSubmitted : (picked != nil)
        return VStack(alignment: .leading, spacing: 12) {
            HStack(alignment: .top, spacing: 8) {
                Badge(text: String(format: "Frage %ld".flowLocalized, index), style: .accent)
                Text(question.stem)
                    .flowFont(.callout, weight: .semibold)
                    .fixedSize(horizontal: false, vertical: true)
            }

            VStack(spacing: 6) {
                ForEach(Array(question.options.enumerated()), id: \.offset) { optIdx, text in
                    let isPicked = picked == optIdx
                    let isCorrect = optIdx == question.correctIndex
                    let bgColor: Color = {
                        if !revealResult {
                            return isPicked ? theme.accent.opacity(0.14) : Color.primary.opacity(0.035)
                        }
                        if isCorrect { return Theme.success.opacity(0.16) }
                        if isPicked && !isCorrect { return Color.red.opacity(0.14) }
                        return Color.primary.opacity(0.025)
                    }()
                    let borderColor: Color = {
                        if !revealResult {
                            return isPicked ? theme.accent.opacity(0.55) : Color.primary.opacity(0.08)
                        }
                        if isCorrect { return Theme.success.opacity(0.55) }
                        if isPicked && !isCorrect { return Color.red.opacity(0.55) }
                        return Color.primary.opacity(0.06)
                    }()
                    Button {
                        guard quiz.isSimulation ? !quiz.isSubmitted : picked == nil else { return }
                        vm.updateQuiz { $0.answers[question.id] = optIdx }
                        if !quiz.isSimulation, optIdx != question.correctIndex { recordMistake(question, chosen: optIdx) }
                    } label: {
                        HStack(alignment: .top, spacing: 8) {
                            Image(systemName: !revealResult
                                  ? (isPicked ? "largecircle.fill.circle" : "circle")
                                  : (isCorrect ? "checkmark.circle.fill" : (isPicked ? "xmark.circle.fill" : "circle")))
                                .foregroundStyle(!revealResult
                                                 ? (isPicked ? theme.accentText : Color.secondary)
                                                 : (isCorrect ? Theme.success : (isPicked ? Color.red : Color.secondary.opacity(0.4))))
                                .padding(.top, 2)
                            Text(verbatim: MCQuestion.letter(optIdx))
                                .flowFont(.callout, weight: .semibold)
                                .foregroundStyle(.secondary)
                                .frame(width: 14, alignment: .leading)
                            Text(text)
                                .flowFont(.callout)
                                .foregroundStyle(.primary)
                                .multilineTextAlignment(.leading)
                                .fixedSize(horizontal: false, vertical: true)
                            Spacer(minLength: 0)
                        }
                        .padding(.horizontal, 12)
                        .padding(.vertical, 9)
                        .background(bgColor, in: RoundedRectangle(cornerRadius: 10, style: .continuous))
                        .overlay(RoundedRectangle(cornerRadius: 10, style: .continuous).strokeBorder(borderColor, lineWidth: 0.75))
                    }
                    .buttonStyle(.plain)
                }
            }

            if revealResult {
                VStack(alignment: .leading, spacing: 6) {
                    MarkdownView(text: question.explanation, baseSize: 12, scalesWithTextSize: true, onCitation: showCitation)
                        .equatable()
                        .foregroundStyle(.secondary)
                    HStack(spacing: 8) {
                        if !question.sourceTitle.isEmpty {
                            Text(verbatim: "\(question.sourceTitle) · \(HippoFormat.page(question.pageNumber))")
                                .flowFont(.caption2)
                                .foregroundStyle(.tertiary)
                        }
                        Spacer()
                        if question.citationIndex > 0 {
                            Button { showCitation(question.citationIndex) } label: {
                                Label("Quelle anzeigen", systemImage: "text.viewfinder")
                            }
                            .buttonStyle(.flowCompact)
                        }
                        Button {
                            let card = StudyCard(
                                documentID: question.sourceDocumentID,
                                collectionID: vm.primaryScopedCollectionID,
                                pageNumber: question.pageNumber,
                                sourceTitle: question.sourceTitle,
                                kind: .basic,
                                front: question.stem,
                                back: "\(question.options[question.correctIndex])\n\n\(question.standaloneExplanation)",
                                tags: ["MC-Quiz"]
                            )
                            vm.saveStudyCard(card)
                            vm.showToast("Als Karteikarte gespeichert")
                        } label: {
                            Label("Als Karte", systemImage: "plus.rectangle.on.rectangle")
                        }
                        .buttonStyle(.flowCompact)
                    }
                }
                .padding(.top, 4)
            }
        }
        .padding(16)
        .flowCard()
    }

    // MARK: - 2. Stepwise Clinical Case (Key-Feature)

    private var clinicalCaseSection: some View {
        VStack(alignment: .leading, spacing: 16) {
            FlowGroup("Klinischen Key-Feature-Fall erstellen", footer: "Simuliert realistische Entscheidungsstufen (Verdachtsdiagnose → Diagnostik → Therapie → Komplikationen) streng nach deinen Unterlagen.") {
                HStack(spacing: 10) {
                    TextField("Thema oder Krankheitsbild, z. B. „Akutes Abdomen“".flowLocalized, text: $caseTopic)
                        .textFieldStyle(.roundedBorder)
                    FocusPromptButton(isShown: $showExamFocus, hasText: !examFocus.isEmpty)
                    Button {
                        Task { await vm.generateClinicalCase(topic: caseTopic, focus: examFocus) }
                    } label: {
                        Label("Fall starten", systemImage: "stethoscope")
                    }
                    .buttonStyle(.flowPrimary)
                    .disabled(vm.isGeneratingStudyContent)
                }
                .padding(14)
                if showExamFocus {
                    FocusPromptEditor(text: $examFocus)
                        .padding(14)
                }
            }

            if let open = vm.openCase {
                CitationHost(vm: vm, anchors: open.artifact.anchors, owner: .artifact(id: open.id)) { showCitation in
                    caseContent(open, showCitation: showCitation)
                }
            }
        }
    }

    private func caseContent(_ open: OpenArtifact<ClinicalCasePayload>, showCitation: @escaping (Int) -> Void) -> some View {
        let c = open.payload.clinicalCase
        return VStack(alignment: .leading, spacing: 16) {
                VStack(alignment: .leading, spacing: 12) {
                    Text(c.title)
                        .flowFont(.title3, weight: .bold)
                    MarkdownView(text: c.vignette, baseSize: 13, scalesWithTextSize: true, onCitation: showCitation)
                        .equatable()
                }
                .padding(16)
                .frame(maxWidth: .infinity, alignment: .leading)
                .flowCard(highlighted: true)
                SourcesDisclosureSection(vm: vm, anchors: open.artifact.anchors, owner: .artifact(id: open.id))

                ForEach(Array(c.steps.prefix(open.payload.revealedStepCount).enumerated()), id: \.element.id) { idx, step in
                    let isRevealed = open.payload.revealedAnswers.contains(step.id)
                    VStack(alignment: .leading, spacing: 10) {
                        HStack {
                            Badge(text: step.stageTitle, style: .accent)
                            Spacer()
                        }
                        if !step.prompt.isEmpty {
                            Text(step.prompt)
                                .flowFont(.callout)
                                .foregroundStyle(.secondary)
                                .fixedSize(horizontal: false, vertical: true)
                        }
                        Text(step.question)
                            .flowFont(.callout, weight: .semibold)
                            .fixedSize(horizontal: false, vertical: true)
                        TextField("Deine klinische Entscheidung / Begründung …".flowLocalized, text: Binding(
                            get: { vm.openCase?.payload.notes[step.id] ?? "" },
                            set: { text in vm.updateCase { $0.notes[step.id] = text } }
                        ), axis: .vertical)
                        .lineLimit(2...5)
                        .textFieldStyle(.roundedBorder)

                        if !isRevealed {
                            Button {
                                vm.updateCase {
                                    $0.revealedAnswers.insert(step.id)
                                    if idx + 1 == $0.revealedStepCount, $0.revealedStepCount < c.steps.count { $0.revealedStepCount += 1 }
                                }
                            } label: {
                                Label("Musterlösung & nächsten Schritt zeigen", systemImage: "eye")
                            }
                            .buttonStyle(.flowPrimary)
                        } else {
                            Divider().opacity(0.4)
                            MarkdownView(text: step.idealAnswer, baseSize: 12.5, scalesWithTextSize: true, onCitation: showCitation)
                                .equatable()
                            if !step.keyPoints.isEmpty {
                                VStack(alignment: .leading, spacing: 4) {
                                    ForEach(step.keyPoints, id: \.self) { kp in
                                        HStack(alignment: .top, spacing: 6) {
                                            Image(systemName: "checkmark.circle.fill")
                                                .font(.system(size: 10.5))
                                                .foregroundStyle(FlowTheme.positiveText)
                                                .padding(.top, 3)
                                            MarkdownView(text: kp, baseSize: 11.5, scalesWithTextSize: true, onCitation: showCitation)
                                                .equatable()
                                        }
                                    }
                                }
                            }
                        }
                    }
                    .padding(16)
                    .flowCard()
                }

                if !c.takeHome.isEmpty && open.payload.revealedAnswers.count >= c.steps.count {
                    HStack(alignment: .firstTextBaseline, spacing: 8) {
                        Image(systemName: "lightbulb.fill").foregroundStyle(theme.accentText)
                        MarkdownView(text: "**Take-Home:** \(c.takeHome)", baseSize: 12.5, scalesWithTextSize: true, onCitation: showCitation)
                            .equatable()
                    }
                    .padding(12)
                    .background(theme.accent.opacity(0.08), in: RoundedRectangle(cornerRadius: 10, style: .continuous))
                }
        }
    }

    // MARK: - 3. Feynman Active-Recall Evaluator (Text + Local Voice Input)

    private var feynmanSection: some View {
        VStack(alignment: .leading, spacing: 16) {
            FlowGroup("Feynman-Prüfer („Erkläre es Hippo“)", footer: "Erkläre ein Thema in eigenen Worten – getippt oder eingesprochen über dein lokales Transkriptionsmodell. Hippo gleicht deine Erklärung strikt mit deinen Quellen ab.") {
                VStack(alignment: .leading, spacing: 10) {
                    TextField("Thema, das du erklären möchtest (z. B. „Pathophysiologie der Präeklampsie“)".flowLocalized, text: $feynmanTopic)
                        .textFieldStyle(.roundedBorder)

                    TextEditor(text: $feynmanInput)
                        .font(.system(size: 13))
                        .frame(minHeight: 110, maxHeight: 180)
                        .padding(6)
                        .background(Color.primary.opacity(0.03), in: RoundedRectangle(cornerRadius: 8, style: .continuous))
                        .overlay(RoundedRectangle(cornerRadius: 8, style: .continuous).strokeBorder(Color.primary.opacity(0.10), lineWidth: 0.75))

                    HStack(spacing: 10) {
                        Button {
                            if voiceController.isRecordingVoice {
                                Task {
                                    if let text = await voiceController.stopAndTranscribeVoice(settings: vm.settings) {
                                        feynmanInput = feynmanInput.isEmpty ? text : "\(feynmanInput)\n\(text)"
                                    }
                                }
                            } else {
                                voiceController.startVoiceRecording()
                            }
                        } label: {
                            Label(
                                voiceController.isRecordingVoice ? "Aufnahme stoppen" : "Einsprechen (Lokal)",
                                systemImage: voiceController.isRecordingVoice ? "stop.circle.fill" : "mic.fill"
                            )
                        }
                        .buttonStyle(.flowCompact)
                        .disabled(voiceController.isTranscribingVoice)

                        if !voiceController.voiceStatusText.isEmpty {
                            Text(voiceController.voiceStatusText)
                                .flowFont(.caption)
                                .foregroundStyle(.secondary)
                        }

                        Spacer()

                        Button {
                            Task { await vm.evaluateFeynman(topic: feynmanTopic, explanation: feynmanInput) }
                        } label: {
                            Label("Mit Quellen prüfen", systemImage: "checkmark.shield")
                        }
                        .buttonStyle(.flowPrimary)
                        .disabled(vm.isGeneratingStudyContent || feynmanTopic.trimmingCharacters(in: .whitespaces).isEmpty || feynmanInput.trimmingCharacters(in: .whitespaces).isEmpty)
                    }
                }
                .padding(14)
            }

            if let open = vm.openFeynman {
                CitationHost(vm: vm, anchors: open.artifact.anchors, owner: .artifact(id: open.id)) { showCitation in
                    feynmanResult(open, showCitation: showCitation)
                }
            }
        }
    }

    private func feynmanResult(_ open: OpenArtifact<FeynmanPayload>, showCitation: @escaping (Int) -> Void) -> some View {
        let eval = open.payload.evaluation
        let topic = open.payload.topic
        return VStack(alignment: .leading, spacing: 14) {
                    HStack {
                        Text(flow: "Auswertung")
                            .flowFont(.headline)
                        Badge(text: "\(eval.score) / 100", style: eval.score >= 75 ? .positive : (eval.score >= 45 ? .caution : .accent))
                        Spacer()
                        if !eval.missing.isEmpty {
                            Button {
                                for gap in eval.missing {
                                    vm.saveStudyCard(StudyCard(
                                        collectionID: open.artifact.collectionID,
                                        sourceTitle: topic,
                                        kind: .basic,
                                        front: String(format: "%@: Welcher wichtige Punkt fehlte in deiner Erklärung?".flowLocalized, topic),
                                        back: CitationIndexing.renumber(gap, mapping: [:]),
                                        tags: ["Feynman"]
                                    ))
                                }
                                vm.showToast("Wissenslücken als Karteikarten gespeichert")
                            } label: {
                                Label("Lücken als Karten speichern", systemImage: "plus.rectangle.on.rectangle")
                            }
                            .buttonStyle(.flowCompact)
                        }
                    }

                    if !eval.summary.isEmpty {
                        MarkdownView(text: eval.summary, baseSize: 12.5, scalesWithTextSize: true, onCitation: showCitation)
                            .equatable()
                            .foregroundStyle(.secondary)
                    }

                    Grid(horizontalSpacing: 10, verticalSpacing: 10) {
                        GridRow {
                            feynmanColumn("Richtig erklärt", items: eval.correct, symbol: "checkmark.circle.fill", tint: Theme.success, showCitation: showCitation)
                            feynmanColumn("Fehlt noch", items: eval.missing, symbol: "circle.dashed", tint: Theme.warning, showCitation: showCitation)
                            feynmanColumn("Widerspruch", items: eval.contradictions, symbol: "exclamationmark.triangle.fill", tint: .red, showCitation: showCitation)
                        }
                    }
                    .fixedSize(horizontal: false, vertical: true)

                    if !eval.followUpQuestion.isEmpty {
                        FlowNote(String(format: "Vertiefungsfrage: %@".flowLocalized, eval.followUpQuestion), systemImage: "questionmark.bubble")
                    }
                    SourcesDisclosureSection(vm: vm, anchors: open.artifact.anchors, owner: .artifact(id: open.id))
                }
                .padding(16)
                .flowCard()
    }

    private func feynmanColumn(_ title: String, items: [String], symbol: String, tint: Color, showCitation: @escaping (Int) -> Void) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            Label { Text(flow: title) } icon: { Image(systemName: symbol) }
                .flowFont(.caption, weight: .bold)
                .foregroundStyle(tint)
            if items.isEmpty {
                Text("–").flowFont(.caption).foregroundStyle(.tertiary)
            } else {
                ForEach(items, id: \.self) { item in
                    MarkdownView(text: "- \(item)", baseSize: 11.5, scalesWithTextSize: true, onCitation: showCitation)
                        .equatable()
                }
            }
            Spacer(minLength: 0)
        }
        .padding(12)
        .frame(maxWidth: .infinity, minHeight: 110, maxHeight: .infinity, alignment: .topLeading)
        .background(tint.opacity(0.07), in: RoundedRectangle(cornerRadius: 10, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 10, style: .continuous).strokeBorder(tint.opacity(0.22), lineWidth: 0.75))
    }

    // MARK: - 4. Past Exam Questions Importer & Model-free Coverage Diff

    private var pastExamsSection: some View {
        VStack(alignment: .leading, spacing: 16) {
            FlowGroup("Altfragen gegen eigene Unterlagen prüfen", footer: "Importiere eigene Altfragen (.pdf, .txt, .csv, .json) oder füge sie direkt ein. Hippo prüft blitzschnell lokal gegen deinen Suchindex, welche Themen abgedeckt sind und wo echte Lernlücken liegen.") {
                VStack(alignment: .leading, spacing: 10) {
                    TextEditor(text: $pastExamPasteText)
                        .font(.system(size: 13))
                        .frame(minHeight: 96, maxHeight: 160)
                        .padding(6)
                        .background(Color.primary.opacity(0.03), in: RoundedRectangle(cornerRadius: 8, style: .continuous))
                        .overlay(RoundedRectangle(cornerRadius: 8, style: .continuous).strokeBorder(Color.primary.opacity(0.10), lineWidth: 0.75))

                    HStack(spacing: 10) {
                        Button {
                            vm.importAndAnalyzeExamFile()
                        } label: {
                            Label("Datei importieren (.pdf / .txt / .csv / .json)", systemImage: "doc.badge.plus")
                                .frame(maxWidth: .infinity)
                        }
                        .buttonStyle(.flow)
                        .disabled(vm.isAnalyzingExamQuestions)

                        Button {
                            Task { await vm.analyzeExamQuestionsText(pastExamPasteText) }
                        } label: {
                            if vm.isAnalyzingExamQuestions {
                                ProgressView().controlSize(.mini).frame(maxWidth: .infinity)
                            } else {
                                Label("Text abgleichen", systemImage: "checkmark.shield")
                                    .frame(maxWidth: .infinity)
                            }
                        }
                        .buttonStyle(.flowPrimary)
                        .disabled(vm.isAnalyzingExamQuestions || pastExamPasteText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                    }
                }
                .padding(14)
            }

            if let report = vm.examCoverageReport {
                VStack(alignment: .leading, spacing: 14) {
                    HStack(spacing: 8) {
                        Text(report.sourceLabel)
                            .flowFont(.headline)
                            .lineLimit(1)
                        Badge(
                            text: "\(report.coveragePercent) %",
                            systemImage: "checkmark.shield",
                            style: report.coveragePercent >= 75 ? .positive : (report.coveragePercent >= 45 ? .caution : .accent)
                        )
                        Badge(text: String(format: "%.0f ms · ohne KI".flowLocalized, report.durationMs), style: .neutral)
                        Spacer()
                        if report.gapCount > 0 {
                            Button {
                                for item in report.items where item.status == .gap {
                                    vm.addExamGapToMistakes(item)
                                }
                            } label: {
                                Label("Alle Lücken ins Fehlerprotokoll", systemImage: "exclamationmark.triangle")
                            }
                            .buttonStyle(.flowCompact)
                        }
                    }

                    Grid(horizontalSpacing: 10, verticalSpacing: 10) {
                        GridRow {
                            examSummaryTile(title: "Abgedeckt", count: report.coveredCount, tint: Theme.success, symbol: "checkmark.seal.fill")
                            examSummaryTile(title: "Teilweise", count: report.partialCount, tint: Theme.warning, symbol: "circle.lefthalf.filled")
                            examSummaryTile(title: "Lücken", count: report.gapCount, tint: .red, symbol: "exclamationmark.triangle.fill")
                        }
                    }
                    .fixedSize(horizontal: false, vertical: true)

                    if let diff = vm.openExamDiff {
                        SourcesDisclosureSection(vm: vm, anchors: diff.anchors, owner: .artifact(id: diff.id))
                    }

                    FlowSegmented(selection: $pastExamFilter, options: ExamFilter.allCases.map { FlowOption($0, $0.title) }, compact: true, width: nil)

                    let filteredItems = report.items.filter { item in
                        switch pastExamFilter {
                        case .all: return true
                        case .gap: return item.status == .gap
                        case .partial: return item.status == .partial
                        case .covered: return item.status == .covered
                        }
                    }

                    LazyVStack(spacing: 10) {
                        ForEach(filteredItems) { item in
                            examCoverageCard(item)
                        }
                    }
                }
            }
        }
    }

    private func examSummaryTile(title: String, count: Int, tint: Color, symbol: String) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Label { Text(flow: title) } icon: { Image(systemName: symbol) }
                .flowFont(.caption, weight: .semibold)
                .foregroundStyle(tint)
            Text("\(count)")
                .flowFont(.title2, weight: .bold, monospacedDigit: true)
        }
        .padding(12)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(tint.opacity(0.08), in: RoundedRectangle(cornerRadius: 10, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 10, style: .continuous).strokeBorder(tint.opacity(0.22), lineWidth: 0.75))
    }

    private func examCoverageCard(_ item: ExamQuestionCoverageItem) -> some View {
        let badgeStyle: Badge.Style = item.status == .covered ? .positive : (item.status == .partial ? .caution : .accent)
        return VStack(alignment: .leading, spacing: 8) {
            HStack(alignment: .top, spacing: 8) {
                Badge(text: "#\(item.question.number) · \(item.status.displayName.flowLocalized)", systemImage: item.status.symbol, style: badgeStyle)
                Text(item.question.question)
                    .flowFont(.callout, weight: .semibold)
                    .fixedSize(horizontal: false, vertical: true)
                Spacer(minLength: 4)
            }

            if let top = item.evidence.first {
                HStack(alignment: .top, spacing: 8) {
                    Image(systemName: "doc.text.magnifyingglass")
                        .font(.system(size: 11))
                        .foregroundStyle(theme.accentText)
                        .padding(.top, 2)
                    VStack(alignment: .leading, spacing: 2) {
                        Text(verbatim: "\(top.documentTitle) · \(HippoFormat.page(top.pageNumber))")
                            .flowFont(.caption, weight: .semibold)
                            .foregroundStyle(.secondary)
                        Text(top.excerpt)
                            .flowFont(.caption)
                            .foregroundStyle(.secondary)
                            .lineLimit(2)
                    }
                    Spacer(minLength: 6)
                    Button {
                        if let anchor = vm.openExamDiff?.anchors.first(where: { $0.chunkID == top.id }) {
                            vm.openInReader(anchor: anchor)
                        } else {
                            vm.openStudySource(documentID: top.documentID, page: top.pageNumber, highlight: top.excerpt)
                        }
                    } label: {
                        Label("Reader", systemImage: "text.viewfinder")
                    }
                    .buttonStyle(.flowCompact)
                }
                .padding(8)
                .background(Color.primary.opacity(0.03), in: RoundedRectangle(cornerRadius: 8, style: .continuous))
            } else {
                Text(flow: "Keine passende Textstelle im aktiven Bereich gefunden.")
                    .flowFont(.caption)
                    .foregroundStyle(.secondary)
            }

            HStack(spacing: 8) {
                Spacer()
                Button {
                    quizTopic = String(item.question.question.prefix(120))
                    vm.examMode = .mcQuiz
                } label: {
                    Label("Als Quiz üben", systemImage: "sparkles")
                }
                .buttonStyle(.flowCompact)
                Button {
                    vm.convertExamQuestionToCard(item)
                } label: {
                    Label("Als Karte", systemImage: "plus.rectangle.on.rectangle")
                }
                .buttonStyle(.flowCompact)
                if item.status != .covered {
                    Button {
                        vm.addExamGapToMistakes(item)
                    } label: {
                        Label("Als Lücke merken", systemImage: "exclamationmark.triangle")
                    }
                    .buttonStyle(.flowCompact)
                }
            }
        }
        .padding(14)
        .flowCard()
    }

    // MARK: - 5. Mistake Log

    @ViewBuilder
    private var mistakesSection: some View {
        if vm.studyMistakes.isEmpty {
            VStack(spacing: 10) {
                Image(systemName: "checkmark.seal")
                    .font(.system(size: 28))
                    .foregroundStyle(FlowTheme.positiveText)
                Text(flow: "Noch keine Einträge im Fehlerprotokoll")
                    .flowFont(.headline)
                Text(flow: "Falsch beantwortete MC-Fragen werden automatisch hier gesammelt, damit du sie gezielt als Karteikarten wiederholen kannst.")
                    .flowFont(.caption)
                    .foregroundStyle(.secondary)
                    .multilineTextAlignment(.center)
                    .frame(maxWidth: 420)
            }
            .frame(maxWidth: .infinity)
            .padding(.vertical, 44)
            .flowCard()
        } else {
            FlowGroup("Fehlerprotokoll (%@)".localizedText("\(vm.studyMistakes.count)")) {
                ForEach(vm.studyMistakes) { m in
                    VStack(alignment: .leading, spacing: 6) {
                        HStack(alignment: .top, spacing: 8) {
                            Text(m.question)
                                .flowFont(.callout, weight: .semibold)
                                .fixedSize(horizontal: false, vertical: true)
                            Spacer()
                            if m.convertedToCardID != nil {
                                Badge(text: "Als Karte", style: .positive)
                            } else {
                                Button { vm.convertMistakeToCard(m) } label: {
                                    Label("Als Karte", systemImage: "plus.rectangle.on.rectangle")
                                }
                                .buttonStyle(.flowPrimary)
                            }
                            Button { vm.deleteStudyMistake(id: m.id) } label: { Image(systemName: "trash") }
                                .buttonStyle(.flowQuiet)
                        }
                        HStack(spacing: 10) {
                            Text(verbatim: String(format: "Gewählt: %@".flowLocalized, m.chosenAnswer)).flowFont(.caption).foregroundStyle(.red)
                            Text("·").foregroundStyle(.tertiary)
                            Text(verbatim: String(format: "Richtig: %@".flowLocalized, m.correctAnswer)).flowFont(.caption).foregroundStyle(FlowTheme.positiveText)
                        }
                        if !m.explanation.isEmpty {
                            Text(m.explanation).flowFont(.caption).foregroundStyle(.secondary)
                        }
                    }
                    .padding(14)
                }
            }
        }
    }
}
