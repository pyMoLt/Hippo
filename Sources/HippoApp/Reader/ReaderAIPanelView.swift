import AppKit
import FlowUI
import HippoCore
import SwiftUI

/// Conversation about the open document, next to the page.
struct ReaderAIPanelView: View {
    @Bindable var vm: AppViewModel
    @Bindable var session: ReaderSession
    var showsClose = true

    private var dialog: ReaderDialog { session.dialog }

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 6) {
                ReaderContextPicker(vm: vm, session: session)
                ReaderDialogMenu(vm: vm, session: session)
                if showsClose {
                    ReaderBarButton(icon: "xmark", help: "KI-Leiste schließen (⌘K)") { session.showsPanel = false }
                }
            }
            .padding(10)
            Divider().opacity(0.4)
            if dialog.messages.isEmpty, dialog.live == nil, dialog.status == nil {
                ScrollView { ReaderSuggestions(session: session).padding(14) }
            } else {
                messages
            }
            if let error = dialog.error { FlowNote(error, systemImage: "exclamationmark.triangle", tone: .warning).padding(.horizontal, 12).padding(.bottom, 8) }
            if !dialog.messages.isEmpty { ReaderPageQuestions(session: session).padding(.horizontal, 10) }
            ReaderComposer(vm: vm, session: session).padding(10)
        }
    }

    private var messages: some View {
        // The last question and its answer fill at least the panel, so that the question can stand at the top while the
        // answer grows below it.
        let last = dialog.messages.lastIndex { $0.role == .user } ?? 0
        return GeometryReader { geo in
            ScrollViewReader { proxy in
                ScrollView {
                    VStack(alignment: .leading, spacing: 14) {
                        ForEach(dialog.messages.prefix(last)) { message in
                            ReaderMessageView(vm: vm, session: session, message: message).id(message.id)
                        }
                        VStack(alignment: .leading, spacing: 14) {
                            // Not suffix(from:): the conversation can be emptied between two updates.
                            ForEach(dialog.messages.dropFirst(last)) { message in
                                ReaderMessageView(vm: vm, session: session, message: message).id(message.id)
                            }
                            ReaderLiveAnswer(vm: vm, session: session)
                            if !dialog.isBusy { ReaderNextQuestions(session: session) }
                        }
                        .frame(minHeight: max(0, geo.size.height - 28), alignment: .top)
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(14)
                }
                .onChange(of: dialog.messages.count) { _, _ in
                    guard dialog.messages.last?.role == .user else { return }
                    scrollToQuestion(proxy)
                }
                .onAppear { scrollToQuestion(proxy, animated: false) }
            }
        }
    }

    private func scrollToQuestion(_ proxy: ScrollViewProxy, animated: Bool = true) {
        guard let question = dialog.messages.last(where: { $0.role == .user }) else { return }
        // After this update, when the new round has its height.
        DispatchQueue.main.async { withAnimation(animated ? Theme.quick : nil) { proxy.scrollTo(question.id, anchor: .top) } }
    }
}

/// "Aktuelle Stelle · Dieses Dokument · Bibliothek"
struct ReaderContextPicker: View {
    @Bindable var vm: AppViewModel
    let session: ReaderSession

    var body: some View {
        @Bindable var dialog = session.dialog
        ViewThatFits(in: .horizontal) {
            FlowSegmented(selection: $dialog.mode, options: ReaderContextMode.allCases.map { FlowOption($0, title($0)) }, compact: true, width: nil).fixedSize()
            // Narrow panel: symbols, and the name of the chosen one.
            HStack(spacing: 8) {
                FlowSegmented(selection: $dialog.mode, options: ReaderContextMode.allCases.map { FlowOption($0, title($0), systemImage: $0.symbol) },
                              compact: true, width: nil, showsTitles: false).fixedSize()
                Text(flow: title(dialog.mode)).flowFont(.caption, weight: .semibold).lineLimit(1).fixedSize()
            }
        }
        .frame(maxWidth: .infinity)
        .help(explanation)
    }

    private func title(_ mode: ReaderContextMode) -> String {
        mode == .document && session.isRecording ? "Diese Aufnahme" : mode.displayName
    }

    private var explanation: String {
        switch session.dialog.mode {
        case .passage:
            return (session.isRecording ? "Fragt zum Transkript 90 Sekunden um die aktuelle Zeit" : "Fragt zur offenen Seite oder zum markierten Text").flowLocalized
        case .document: return "Sucht die Antwort im ganzen Dokument".flowLocalized
        case .library: return "Sucht in: %@".localizedText(vm.hasSelection ? vm.scopeSummary.flowLocalized : "Ganze Bibliothek".flowLocalized)
        }
    }
}

private struct ReaderDialogMenu: View {
    @Bindable var vm: AppViewModel
    let session: ReaderSession

    var body: some View {
        Menu {
            Button { session.dialog.startNew() } label: { Label("Neues Gespräch", systemImage: "square.and.pencil") }
                .disabled(session.dialog.messages.isEmpty)
            let chats = session.documentID.flatMap { try? vm.service.db.readerChats(documentID: $0) } ?? []
            if !chats.isEmpty {
                Section("Frühere Gespräche") {
                    ForEach(chats.prefix(12)) { chat in
                        Button(title(chat)) { session.dialog.show(chat) }
                    }
                }
                Divider()
                Button(role: .destructive) {
                    try? vm.service.db.deleteReaderChat(id: session.dialog.chatID)
                    session.dialog.startNew()
                } label: { Label("Dieses Gespräch löschen", systemImage: "trash") }
                    .disabled(session.dialog.messages.isEmpty)
            }
        } label: {
            Image(systemName: "clock.arrow.circlepath").font(.system(size: 12.5, weight: .semibold)).frame(width: 26, height: 26).contentShape(Rectangle())
        }
        .menuStyle(.button)
        .buttonStyle(.plain)
        .menuIndicator(.hidden)
        .fixedSize()
        .help("Gespräche zu diesem Dokument")
    }

    private func title(_ chat: ReaderChat) -> String {
        let question = chat.messages.first { $0.role == .user }?.text ?? "–"
        return "\(question.prefix(48)) · \(Date(timeIntervalSince1970: chat.updatedAt).formatted(date: .abbreviated, time: .omitted))"
    }
}

/// Below the last answer: questions that lead on, and the wish to be asked.
private struct ReaderNextQuestions: View {
    let session: ReaderSession

    var body: some View {
        if let last = session.dialog.messages.last, last.role == .assistant {
            let asked = session.dialog.messages.last { $0.role == .user }?.text ?? ""
            let turn = ReaderAnswerExtras.turn(asked, previousQuestion: nil, quizPrompt: ReaderAnswerExtras.quizPrompt.flowLocalized)
            VStack(alignment: .leading, spacing: 6) {
                if turn == .quiz {
                    // The model has asked and waits; the way out is to see the solution.
                    chip("Zeig mir die Antwort", symbol: "lightbulb") { session.ask("Ich weiß es nicht. Was ist die richtige Antwort?".flowLocalized) }
                } else {
                    ForEach(last.suggestions ?? [], id: \.self) { question in
                        chip(question, symbol: "arrow.turn.down.right") { session.ask(question) }
                    }
                    chip("Frag mich dazu ab", symbol: "questionmark.bubble") { session.ask(ReaderAnswerExtras.quizPrompt.flowLocalized) }
                }
            }
        }
    }

    private func chip(_ title: String, symbol: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            HStack(alignment: .firstTextBaseline, spacing: 7) {
                Image(systemName: symbol).flowFont(.caption2, weight: .semibold).foregroundStyle(Theme.accentText)
                Text(flow: title).flowFont(.caption, weight: .medium).multilineTextAlignment(.leading).fixedSize(horizontal: false, vertical: true)
            }
            .padding(.horizontal, 10)
            .padding(.vertical, 6)
            .background(Theme.accent.opacity(0.09), in: RoundedRectangle(cornerRadius: 11, style: .continuous))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }
}

/// While reading on: what can be asked about the page that has just been opened.
private struct ReaderPageQuestions: View {
    let session: ReaderSession

    var body: some View {
        let page = session.controller.currentPage
        if !session.isRecording, !session.dialog.isBusy, let asked = session.dialog.messages.last(where: { $0.role == .user }), asked.page != page {
            HStack(spacing: 6) {
                Text(verbatim: HippoFormat.page(page)).flowFont(.caption, weight: .semibold, monospacedDigit: true).foregroundStyle(.secondary).fixedSize()
                ForEach([("Erklären", "Erkläre diese Seite einfach"), ("Wichtig", "Was davon ist prüfungsrelevant?"), ("Abfragen", "Stelle mir drei Fragen zu dieser Seite")], id: \.0) { title, question in
                    Button { ask(question) } label: { Text(flow: title).lineLimit(1).frame(maxWidth: .infinity) }.buttonStyle(.flowCompact)
                }
            }
            .transition(.opacity)
        }
    }

    private func ask(_ question: String) {
        session.dialog.mode = .passage
        session.ask(question.flowLocalized)
    }
}

/// First questions that fit the chosen context.
private struct ReaderSuggestions: View {
    let session: ReaderSession

    private var questions: [String] {
        switch session.dialog.mode {
        case .passage:
            return session.isRecording
                ? ["Was wird hier gerade erklärt?", "Was davon ist prüfungsrelevant?", "Erkläre die Fachbegriffe dieser Stelle"]
                : ["Erkläre diese Seite einfach", "Was davon ist prüfungsrelevant?", "Stelle mir drei Fragen zu dieser Seite"]
        case .document: return ["Fasse das Dokument in 10 Punkten zusammen", "Welche Zahlen und Grenzwerte muss ich kennen?", "Was wird hier am häufigsten verwechselt?"]
        case .library: return ["Widerspricht das meinen anderen Unterlagen?", "Was steht dazu in meinen anderen Dokumenten?", "Welche Grundlagen brauche ich dafür?"]
        }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text(flow: session.isRecording ? "Frag zur Aufnahme" : "Frag zum Dokument").flowFont(.headline)
            Text(flow: "Jede Zahl in eckigen Klammern springt direkt zur Stelle.").flowFont(.caption).foregroundStyle(.secondary)
            ForEach(questions, id: \.self) { question in
                Button { session.ask(question.flowLocalized) } label: {
                    HStack {
                        Text(flow: question).flowFont(.callout).multilineTextAlignment(.leading)
                        Spacer(minLength: 6)
                        Image(systemName: "arrow.up").flowFont(.caption2, weight: .bold).foregroundStyle(.secondary)
                    }
                    .padding(.horizontal, 12)
                    .frame(maxWidth: .infinity, minHeight: 36, alignment: .leading)
                    .background(Color.primary.opacity(0.05), in: RoundedRectangle(cornerRadius: 10, style: .continuous))
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}

/// Question field with the picture switch.
struct ReaderComposer: View {
    @Bindable var vm: AppViewModel
    let session: ReaderSession
    var autofocus = false
    @FocusState private var focused: Bool
    @Environment(\.flowTheme) private var theme

    var body: some View {
        @Bindable var dialog = session.dialog
        VStack(alignment: .leading, spacing: 8) {
            if session.canSendPicture { pictureChip }
            HStack(alignment: .bottom, spacing: 8) {
                TextField(prompt.flowLocalized, text: $dialog.draft, axis: .vertical)
                    .textFieldStyle(.plain)
                    .flowFont(.callout)
                    .lineLimit(1...5)
                    .focused($focused)
                    .onSubmit { session.ask(dialog.draft) }
                    .padding(.vertical, 5)
                Button {
                    if dialog.isBusy { dialog.stop() } else { session.ask(dialog.draft) }
                } label: {
                    Image(systemName: dialog.isBusy ? "stop.fill" : "arrow.up")
                        .font(.system(size: 12, weight: .bold))
                        .foregroundStyle(.white)
                        .frame(width: 26, height: 26)
                        .background(canSend ? theme.accent : Color.secondary.opacity(0.4), in: Circle())
                }
                .buttonStyle(.plain)
                .disabled(!canSend)
                .help(dialog.isBusy ? "Antwort stoppen" : "Fragen (↩)")
            }
            .padding(.leading, 12)
            .padding(.trailing, 6)
            .padding(.vertical, 4)
            .background(Color.primary.opacity(0.06), in: RoundedRectangle(cornerRadius: 17, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: 17, style: .continuous).strokeBorder(focused ? theme.accent.opacity(0.5) : Color.primary.opacity(0.08), lineWidth: 0.75))
        }
        .onAppear { takeFocus() }
        .onChange(of: session.wantsComposerFocus) { _, _ in takeFocus() }
    }

    private func takeFocus() {
        guard autofocus || session.wantsComposerFocus else { return }
        focused = true
        // Written after this update, or the change would be seen as a new wish.
        if !autofocus { DispatchQueue.main.async { session.wantsComposerFocus = false } }
    }

    private var canSend: Bool { session.dialog.isBusy || !session.dialog.draft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }

    private var prompt: String {
        if session.dialog.area != nil { return "Frage zum Ausschnitt …" }
        switch session.dialog.mode {
        case .passage: return session.isRecording ? "Frage zu dieser Stelle der Aufnahme …" : (session.controller.selectedText.isEmpty ? "Frage zu dieser Seite …" : "Frage zum markierten Text …")
        case .document: return session.isRecording ? "Frage zur ganzen Aufnahme …" : "Frage zum ganzen Dokument …"
        case .library: return "Frage an die Bibliothek …"
        }
    }

    private var pictureChip: some View {
        let sends = session.sendsPicture
        let isArea = session.dialog.area != nil
        return HStack(spacing: 6) {
            Button { session.dialog.picturePreference = !sends } label: {
                HStack(spacing: 5) {
                    Image(systemName: sends ? "eye.fill" : "eye.slash")
                    Text(flow: isArea ? "Ausschnitt als Bild" : "Seite als Bild")
                }
                .flowFont(.caption, weight: .medium)
                .foregroundStyle(sends ? AnyShapeStyle(theme.accentText) : AnyShapeStyle(.secondary))
                .padding(.horizontal, 9)
                .frame(height: 22)
                .background(sends ? theme.accent.opacity(0.15) : Color.primary.opacity(0.05), in: Capsule())
                .contentShape(Capsule())
            }
            .buttonStyle(.plain)
            .help(sends ? "Das Modell sieht die Seite als Bild. Klick: nur Text senden" : "Nur der Text wird gesendet. Klick: Seite als Bild mitsenden")
            .accessibilityAddTraits(sends ? .isSelected : [])
            if isArea {
                Button { session.dialog.area = nil } label: { Image(systemName: "xmark.circle.fill").foregroundStyle(.tertiary) }
                    .buttonStyle(.plain)
                    .accessibilityLabel("Ausschnitt entfernen")
            }
        }
    }
}

// MARK: - Messages

struct ReaderMessageView: View {
    @Bindable var vm: AppViewModel
    let session: ReaderSession
    let message: ReaderChatMessage

    var body: some View {
        if message.role == .user {
            HStack(alignment: .top, spacing: 8) {
                Image(systemName: message.mode.symbol).flowFont(.caption, weight: .semibold).foregroundStyle(Theme.accentText).padding(.top, 2)
                Text(verbatim: message.text).flowFont(.callout, weight: .semibold).textSelection(.enabled).fixedSize(horizontal: false, vertical: true)
                Spacer(minLength: 0)
            }
        } else {
            VStack(alignment: .leading, spacing: 8) {
                ReaderAnswerText(vm: vm, session: session, text: message.text, isStreaming: false)
                ReaderAnswerActions(vm: vm, session: session, message: message)
            }
        }
    }
}

/// Answer text whose numbers move the page, or show the source when it belongs to another document.
struct ReaderAnswerText: View {
    @Bindable var vm: AppViewModel
    let session: ReaderSession
    let text: String
    let isStreaming: Bool

    var body: some View {
        CitationHost(vm: vm, anchors: session.dialog.anchors, owner: .readerDialog(session.dialog), session: session) { showCitation in
            MarkdownView(text: text, baseSize: 13, scalesWithTextSize: true, isStreaming: isStreaming, onCitation: showCitation).equatable()
        }
    }
}

/// The answer being written; the only view that changes with every bundle of tokens.
struct ReaderLiveAnswer: View {
    @Bindable var vm: AppViewModel
    let session: ReaderSession

    var body: some View {
        let dialog = session.dialog
        if let live = dialog.live, !live.answerText.isEmpty {
            ReaderAnswerText(vm: vm, session: session, text: live.answerText, isStreaming: true)
        } else if dialog.isBusy {
            HStack(spacing: 8) {
                ProgressView().controlSize(.small)
                Text(flow: dialog.live?.waitNote ?? dialog.status ?? (dialog.live?.thinkingText.isEmpty == false ? "Denkt nach …" : "Schreibt die Antwort …"))
                    .flowFont(.callout)
                    .foregroundStyle(.secondary)
            }
        }
    }
}

/// What can be done with an answer. Icons only, all of the same size.
private struct ReaderAnswerActions: View {
    @Bindable var vm: AppViewModel
    let session: ReaderSession
    let message: ReaderChatMessage
    @State private var showsCard = false
    @State private var done: Set<String> = []

    var body: some View {
        HStack(spacing: 4) {
            if session.documentID != nil {
                if !session.isRecording {
                    action("note", icon: "note.text.badge.plus", help: "Als Randnotiz an Seite %@ heften".localizedText("\(message.page)")) {
                        vm.saveAnnotation(ReaderAnnotation(documentID: session.documentID ?? "", pageNumber: message.page, kind: .note, color: .blue, noteText: plainText))
                    }
                }
                action("card", icon: "rectangle.stack.badge.plus", help: "Als Karteikarte".flowLocalized, marksDone: false) { showsCard = true }
                    .popover(isPresented: $showsCard, arrowEdge: .bottom) {
                        ReaderCardEditor(front: question, back: String(plainText.prefix(900))) { front, back in
                            if let front, let back {
                                vm.saveStudyCard(StudyCard(documentID: session.documentID ?? "", collectionID: session.collectionID, pageNumber: message.page,
                                                           sourceTitle: session.target?.title ?? "", front: front, back: back, tags: ["Reader"]))
                                done.insert("card")
                            }
                            showsCard = false
                        }
                        .flowThemed(vm.settings.appearance)
                    }
            }
            action("pin", icon: "pin", help: "In Artefakte anpinnen".flowLocalized) { pin() }
            action("copy", icon: "doc.on.doc", help: "Antwort kopieren".flowLocalized) { NSPasteboard.copy(message.text) }
            Spacer(minLength: 4)
            Text(verbatim: message.modelUsed).flowFont(.caption2).foregroundStyle(.tertiary).lineLimit(1).truncationMode(.middle)
        }
    }

    private func action(_ id: String, icon: String, help: String, marksDone: Bool = true, run: @escaping () -> Void) -> some View {
        Button {
            run()
            guard marksDone else { return }
            done.insert(id)
        } label: {
            Image(systemName: done.contains(id) ? "checkmark" : icon)
                .font(.system(size: 12, weight: .medium))
                .foregroundStyle(done.contains(id) ? AnyShapeStyle(Theme.success) : AnyShapeStyle(.secondary))
                .frame(width: 26, height: 24)
                .background(Color.primary.opacity(0.05), in: RoundedRectangle(cornerRadius: 7, style: .continuous))
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .help(help)
        .accessibilityLabel(help)
    }

    private var question: String {
        let messages = session.dialog.messages
        guard let i = messages.firstIndex(where: { $0.id == message.id }), i > 0 else { return "" }
        return messages[i - 1].text
    }

    /// Without citation numbers: outside of the conversation they lead nowhere.
    private var plainText: String {
        CitationIndexing.rewrite(message.text) { _ in "" }
            .replacingOccurrences(of: #" +([.,;:])"#, with: "$1", options: .regularExpression)
            // "[1], [2]:" leaves its comma behind.
            .replacingOccurrences(of: #",+([.,;:])"#, with: "$1", options: .regularExpression)
            .replacingOccurrences(of: "**", with: "")
            .replacingOccurrences(of: #"(?m)^(\s*)[*+-]\s+"#, with: "$1• ", options: .regularExpression)
            .replacingOccurrences(of: #"(?m)^\s*#{1,6}\s+"#, with: "", options: .regularExpression)
            .replacingOccurrences(of: #"(?<![*\w])\*([^*\n]+)\*(?![*\w])"#, with: "$1", options: .regularExpression)
            .trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private func pin() {
        let compact = CitationIndexing.compact(text: message.text, anchors: session.dialog.anchors)
        let title = "\(session.target?.title ?? ""): \(question.prefix(80))"
        let scope = session.documentID.map { vm.studyScope(documentIDs: [$0], summary: session.target?.title ?? "") }
        let artifact = vm.storeArtifact(kind: .readerNote, title: title, markdown: "## \(question)\n\n\(compact.text)", payload: [String: String](),
                                        anchors: compact.anchors, scope: scope)
        vm.setArtifactPinned(artifact, true)
        vm.showToast("In Artefakte angepinnt")
    }
}

/// Small editor for a card made from an answer.
struct ReaderCardEditor: View {
    @State var front: String
    @State var back: String
    let finish: (String?, String?) -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text(flow: "Karteikarte anlegen").flowFont(.headline)
            Text(flow: "Vorderseite").flowFont(.caption).foregroundStyle(.secondary)
            TextField("", text: $front, axis: .vertical).lineLimit(1...4).flowField()
            Text(flow: "Rückseite").flowFont(.caption).foregroundStyle(.secondary)
            TextField("", text: $back, axis: .vertical).lineLimit(3...10).flowField()
            HStack {
                Spacer()
                Button("Abbrechen") { finish(nil, nil) }.buttonStyle(.flow).keyboardShortcut(.cancelAction)
                Button("Karte anlegen") { finish(front, back) }
                    .buttonStyle(.flowPrimary)
                    .keyboardShortcut(.defaultAction)
                    .disabled(front.trimmingCharacters(in: .whitespaces).isEmpty || back.trimmingCharacters(in: .whitespaces).isEmpty)
            }
        }
        .padding(14)
        .frame(width: 380)
    }
}

// MARK: - Small field at the marked text

struct ReaderQuickAskView: View {
    @Bindable var vm: AppViewModel
    let session: ReaderSession
    /// Only what was asked since the field opened.
    @State private var firstMessage: Int?

    var body: some View {
        let messages = session.dialog.messages.dropFirst(firstMessage ?? session.dialog.messages.count)
        VStack(alignment: .leading, spacing: 10) {
            if !messages.isEmpty || session.dialog.isBusy {
                ScrollView {
                    VStack(alignment: .leading, spacing: 12) {
                        ForEach(messages) { ReaderMessageView(vm: vm, session: session, message: $0) }
                        ReaderLiveAnswer(vm: vm, session: session)
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                }
                .frame(minHeight: 60, maxHeight: 320)
                .fixedSize(horizontal: false, vertical: true)
            }
            if let error = session.dialog.error { FlowNote(error, systemImage: "exclamationmark.triangle", tone: .warning) }
            ReaderComposer(vm: vm, session: session, autofocus: true)
            Button { session.openPanel() } label: { Label("In Seitenleiste weiterführen", systemImage: "sidebar.right") }
                .buttonStyle(.flowCompact)
        }
        .padding(12)
        .frame(width: 400)
        .onAppear {
            // A question may already be running when the field was opened with "Erklären".
            let count = session.dialog.messages.count, marked = session.controller.selectedText
            if let quick = session.quickAsk, quick.text == marked, quick.firstMessage <= count { firstMessage = quick.firstMessage } else {
                firstMessage = session.dialog.isBusy ? max(0, count - 1) : count
                session.quickAsk = (marked, firstMessage ?? 0)
            }
            session.dialog.mode = .passage
        }
    }
}
