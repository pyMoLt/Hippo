import AppKit
import FlowUI
import HippoAudio
import HippoCore
import PDFKit
import SwiftUI

/// The page itself with everything that floats above it.
struct ReaderDocumentPane: View {
    @Bindable var vm: AppViewModel
    @Bindable var session: ReaderSession
    @Environment(\.flowTheme) private var theme

    private var controller: ReaderController { session.controller }

    var body: some View {
        HStack(spacing: 0) {
            primary.frame(minWidth: 0, maxWidth: .infinity, maxHeight: .infinity)
            if let document = vm.document(id: session.splitDocumentID) {
                Divider()
                ReaderSplitSecondPane(vm: vm, document: document, controller: session.splitController,
                                      onPickDocument: { session.openSplit(documentID: $0) }, onClose: { session.splitDocumentID = nil })
                    .frame(minWidth: 0, maxWidth: .infinity, maxHeight: .infinity)
            }
        }
    }

    private var primary: some View {
        ZStack(alignment: .bottom) {
            PDFKitHost(pdfView: controller.pdfView)
                .popover(isPresented: $session.showsQuickAsk, attachmentAnchor: .rect(.rect(selectionRect)), arrowEdge: .bottom) {
                    ReaderQuickAskView(vm: vm, session: session).flowThemed(vm.settings.appearance)
                }
            VStack(spacing: 8) {
                if controller.isSelectingArea || !controller.areas.isEmpty {
                    ReaderAreaBar(vm: vm, session: session)
                } else if controller.isRecalling {
                    ReaderRecallBar(controller: controller)
                } else {
                    ReaderSelectionActionBar(vm: vm, session: session)
                }
                ReaderMatchNotice(controller: controller, page: session.target?.pageNumber ?? 1)
                if session.speaker.isActive { ReaderSpeechBar(vm: vm, session: session) }
                ReaderControlBar(vm: vm, session: session)
            }
            .padding(.horizontal, 10)
            .padding(.bottom, 14)
        }
        .animation(theme.animation(.snappy(duration: 0.2)), value: controller.isSelectingArea)
        .animation(theme.animation(.snappy(duration: 0.2)), value: controller.areas.isEmpty)
        .animation(theme.animation(.snappy(duration: 0.2)), value: controller.isRecalling)
        .animation(theme.animation(.snappy(duration: 0.2)), value: session.speaker.isActive)
    }

    /// Place of the marked text in this view (origin at the top left).
    private var selectionRect: CGRect {
        _ = session.showsQuickAsk
        let view = controller.pdfView
        guard let selection = view.currentSelection, let page = selection.pages.first else { return CGRect(x: view.bounds.midX, y: view.bounds.midY, width: 1, height: 1) }
        let rect = view.convert(selection.bounds(for: page), from: page).intersection(view.bounds)
        guard !rect.isNull else { return CGRect(x: view.bounds.midX, y: view.bounds.midY, width: 1, height: 1) }
        return view.isFlipped ? rect : CGRect(x: rect.minX, y: view.bounds.height - rect.maxY, width: rect.width, height: rect.height)
    }
}

/// Same look for every bar above the page.
private struct FloatingBar: ViewModifier {
    func body(content: Content) -> some View {
        content
            .padding(.horizontal, 10)
            .padding(.vertical, 6)
            .glassSurface(cornerRadius: 20, interactive: true)
            .shadow(color: .black.opacity(0.12), radius: 10, y: 4)
            .transition(.move(edge: .bottom).combined(with: .opacity))
    }
}

struct ReaderBarButton: View {
    let icon: String
    let help: String
    var active = false
    var badge: String?
    let action: () -> Void
    @Environment(\.flowTheme) private var theme

    var body: some View {
        Button(action: action) {
            HStack(spacing: 4) {
                Image(systemName: icon).font(.system(size: 12.5, weight: .semibold))
                if let badge { Text(verbatim: badge).font(.system(size: 11.5, weight: .semibold).monospacedDigit()).fixedSize() }
            }
            .foregroundStyle(active ? AnyShapeStyle(theme.accentText) : AnyShapeStyle(.primary))
            .padding(.horizontal, badge == nil ? 0 : 6)
            .frame(minWidth: 26, minHeight: 26)
            .background(active ? theme.accent.opacity(0.16) : Color.clear, in: RoundedRectangle(cornerRadius: 8, style: .continuous))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .help(help.flowLocalized)
        .accessibilityLabel(help.flowLocalized)
        .accessibilityAddTraits(active ? .isSelected : [])
    }
}

// MARK: - Page controls

/// Page, zoom, view and the reader tools in one bar.
struct ReaderControlBar: View {
    @Bindable var vm: AppViewModel
    @Bindable var session: ReaderSession
    @State private var pageField = ""
    @State private var showsReferences = false

    private var controller: ReaderController { session.controller }

    var body: some View {
        ViewThatFits(in: .horizontal) {
            bar(zoom: true)
            bar(zoom: false)
            bar(zoom: false, tight: true)
        }
        .modifier(FloatingBar())
        .onAppear { controller.updateZoom() }
        .onReceive(NotificationCenter.default.publisher(for: .init("HippoDebug"))) { note in
            if (note.object as? String) == "reader-references" { showsReferences.toggle() }
        }
    }

    private func bar(zoom: Bool, tight: Bool = false) -> some View {
        HStack(spacing: tight ? 2 : 10) {
            ReaderPageStepper(controller: controller, showsTotal: !tight)
            if zoom {
                Divider().frame(height: 18)
                ReaderZoomControls(controller: controller) { session.rememberZoom() }
            }
            Divider().frame(height: 18)
            HStack(spacing: tight ? 0 : 3) {
                viewMenu
                ReaderBarButton(icon: "viewfinder.rectangular", help: "Bereich markieren: Bild-Abdeckung oder KI-Frage (O, ⇧-Ziehen)", active: controller.isSelectingArea) {
                    session.toggleAreaSelection()
                }
                ReaderBarButton(icon: controller.isRecalling ? "eye.slash.fill" : "eye.slash", help: "Markierungen abdecken und selbst abfragen (R)", active: controller.isRecalling) {
                    session.toggleRecall()
                }
                ReaderBarButton(icon: session.speaker.isActive ? "speaker.wave.2.fill" : "speaker.wave.2", help: "Vorlesen (ab Auswahl oder Seitenanfang)", active: session.speaker.isActive) {
                    session.toggleReadAloud()
                }
                if !session.references.isEmpty {
                    ReaderBarButton(icon: "link", help: "Querverweise: Andere Dokumente zum selben Thema", active: showsReferences, badge: "\(session.references.count)") {
                        showsReferences.toggle()
                    }
                    .popover(isPresented: $showsReferences, arrowEdge: .top) {
                        ReaderReferencesView(session: session) { showsReferences = false }.flowThemed(vm.settings.appearance)
                    }
                }
            }
        }
    }

    private var viewMenu: some View {
        Menu {
            Picker("Seiten", selection: Binding(get: { controller.twoPages }, set: { session.setTwoPages($0) })) {
                Label("Einzelseiten", systemImage: "doc.plaintext").tag(false)
                Label("Doppelseiten", systemImage: "book").tag(true)
            }
            .pickerStyle(.inline)
            Picker("Papier", selection: Binding(get: { controller.paperMode }, set: { session.setPaper($0) })) {
                ForEach(ReaderPaperMode.allCases) { mode in Label(LocalizedStringKey(mode.displayName), systemImage: mode.symbol).tag(mode) }
            }
            .pickerStyle(.inline)
            Divider()
            Button("Treffer-Markierung entfernen") {
                controller.clearHighlights()
                session.clearFind()
            }
        } label: {
            Image(systemName: controller.paperMode == .normal ? "textformat.size" : controller.paperMode.symbol)
                .font(.system(size: 12.5, weight: .semibold))
                .frame(width: 26, height: 26)
                .contentShape(Rectangle())
        }
        .menuStyle(.button)
        .buttonStyle(.plain)
        .menuIndicator(.hidden)
        .fixedSize()
        .help("Ansicht: Seiten und Papierfarbe")
    }
}

/// Page number with field and arrows; also used for the second document.
struct ReaderPageStepper: View {
    let controller: ReaderController
    var showsTotal = true
    @State private var pageField = ""

    var body: some View {
        HStack(spacing: 3) {
            ReaderBarButton(icon: "chevron.left", help: "Vorherige Seite") { controller.go(toPage: controller.currentPage - 1) }
                .disabled(controller.currentPage <= 1)
            TextField("\(controller.currentPage)", text: $pageField)
                .textFieldStyle(.plain)
                .multilineTextAlignment(.center)
                .font(.system(size: 12.5, weight: .semibold).monospacedDigit())
                .frame(width: 34)
                .onSubmit {
                    if let n = Int(pageField) { controller.go(toPage: n) }
                    pageField = ""
                }
                .help("Seitenzahl eingeben und ↩")
            if showsTotal {
                Text(verbatim: "/ \(controller.pageCount)")
                    .font(.system(size: 12).monospacedDigit())
                    .foregroundStyle(.secondary)
                    .fixedSize()
            }
            ReaderBarButton(icon: "chevron.right", help: "Nächste Seite") { controller.go(toPage: controller.currentPage + 1) }
                .disabled(controller.currentPage >= controller.pageCount)
        }
    }
}

struct ReaderZoomControls: View {
    let controller: ReaderController
    var onChange: () -> Void = {}

    var body: some View {
        HStack(spacing: 3) {
            ReaderBarButton(icon: "minus", help: "Verkleinern (⌘-)") { controller.zoom(-0.15); onChange() }
                .keyboardShortcut("-", modifiers: .command)
            Button { controller.fitWidth(); onChange() } label: {
                Text(verbatim: "\(controller.zoomPercent) %").font(.system(size: 11.5, weight: .medium).monospacedDigit()).frame(width: 46)
            }
            .buttonStyle(.plain)
            .help("An Breite anpassen (⌘0)")
            .keyboardShortcut("0", modifiers: .command)
            ReaderBarButton(icon: "plus", help: "Vergrößern (⌘+)") { controller.zoom(0.15); onChange() }
                .keyboardShortcut("+", modifiers: .command)
        }
    }
}

// MARK: - Cross references

private struct ReaderReferencesView: View {
    let session: ReaderSession
    let close: () -> Void
    @Environment(\.flowTheme) private var theme

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text(flow: "Querverweise zu dieser Seite").flowFont(.headline)
            ForEach(session.references) { reference in
                HStack(alignment: .center, spacing: 10) {
                    VStack(alignment: .leading, spacing: 3) {
                        Text(verbatim: reference.anchor.documentTitle).flowFont(.callout, weight: .semibold).lineLimit(1).truncationMode(.middle)
                        Text(verbatim: subtitle(reference)).flowFont(.caption).foregroundStyle(.secondary).lineLimit(2)
                    }
                    Spacer(minLength: 6)
                    Button { open(reference) } label: { Label("Im Split-View öffnen", systemImage: "rectangle.split.2x1") }
                        .buttonStyle(.flowCompact)
                }
                .padding(10)
                .background(Color.primary.opacity(0.045), in: RoundedRectangle(cornerRadius: 10, style: .continuous))
            }
            Text(flow: "Aus der Bedeutung der Textstellen berechnet, ohne KI-Modell.").flowFont(.caption2).foregroundStyle(.secondary)
        }
        .padding(14)
        .frame(width: 430)
    }

    private func subtitle(_ reference: CrossReferenceRadar.Reference) -> String {
        let place = reference.anchor.timestampSeconds == nil ? HippoFormat.page(reference.anchor.pageNumber) : reference.anchor.locationLabel
        return ([place] + reference.sharedTerms).joined(separator: " · ")
    }

    private func open(_ reference: CrossReferenceRadar.Reference) {
        session.openSplit(reference.anchor)
        close()
    }
}

// MARK: - Area selection

private struct ReaderAreaBar: View {
    @Bindable var vm: AppViewModel
    let session: ReaderSession
    @State private var title = ""
    @State private var showsTitle = false

    private var controller: ReaderController { session.controller }

    var body: some View {
        HStack(spacing: 8) {
            if controller.areas.isEmpty {
                Label("Ziehe Rechtecke über die Stellen, die du abdecken oder erfragen willst", systemImage: "viewfinder.rectangular")
                    .flowFont(.callout, weight: .medium)
                    .lineLimit(2)
            } else {
                Text(verbatim: (controller.areas.count == 1 ? "%@ Bereich" : "%@ Bereiche").localizedText("\(controller.areas.count)"))
                    .flowFont(.callout, weight: .semibold, monospacedDigit: true)
                    .fixedSize()
                Button {
                    title = session.suggestedAreaTitle
                    showsTitle = true
                } label: { Label("Als Bild-Abdeckung", systemImage: "rectangle.dashed") }
                    .buttonStyle(.flowPrimary)
                    .help("Karteikarte mit abgedeckten Bereichen anlegen")
                    .popover(isPresented: $showsTitle, arrowEdge: .top) { titleField.flowThemed(vm.settings.appearance) }
                if session.canSendPicture {
                    Button { session.askAboutArea() } label: { Label("Ausschnitt an KI fragen", systemImage: "sparkles") }
                        .buttonStyle(.flow)
                }
                Button { controller.clearAreas() } label: { Image(systemName: "arrow.uturn.backward") }
                    .buttonStyle(.flow)
                    .help("Bereiche verwerfen")
            }
            ReaderBarButton(icon: "xmark", help: "Bereichsauswahl beenden (Esc)") { session.endAreaSelection() }
        }
        .modifier(FloatingBar())
        .onReceive(NotificationCenter.default.publisher(for: .init("HippoDebug"))) { note in
            if (note.object as? String) == "reader-area-card" {
                title = session.suggestedAreaTitle
                showsTitle = true
            }
        }
    }

    private var titleField: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text(flow: "Karte mit Bild-Abdeckung").flowFont(.headline)
            TextField("Frage / Hinweis zur Abbildung".flowLocalized, text: $title, axis: .vertical).lineLimit(1...3).flowField()
            HStack {
                Spacer()
                Button("Abbrechen") { showsTitle = false }.buttonStyle(.flow).keyboardShortcut(.cancelAction)
                Button("Karte anlegen") {
                    showsTitle = false
                    session.createOcclusionCard(front: title)
                }
                .buttonStyle(.flowPrimary)
                .keyboardShortcut(.defaultAction)
            }
        }
        .padding(14)
        .frame(width: 340)
    }
}

// MARK: - Active recall

private struct ReaderRecallBar: View {
    let controller: ReaderController

    var body: some View {
        let open = controller.uncoveredIDs.count
        HStack(spacing: 8) {
            Image(systemName: "eye.slash.fill").foregroundStyle(Theme.accentText)
            Text(verbatim: "%@ von %@ aufgedeckt".localizedText("\(open)", "\(controller.coveredCount)"))
                .flowFont(.callout, weight: .semibold, monospacedDigit: true)
                .fixedSize()
            Text(flow: "Klick auf eine Abdeckung zeigt den Text").flowFont(.caption).foregroundStyle(.secondary).lineLimit(1)
            Button(open == controller.coveredCount ? "Alle abdecken" : "Alle aufdecken") { controller.uncoverAll(open != controller.coveredCount) }
                .buttonStyle(.flow)
            ReaderBarButton(icon: "xmark", help: "Abfragen beenden (R)") { controller.stopRecall() }
        }
        .modifier(FloatingBar())
    }
}

// MARK: - Reading aloud

private struct ReaderSpeechBar: View {
    @Bindable var vm: AppViewModel
    @Bindable var session: ReaderSession
    @State private var showsVoices = false
    private static let speeds: [Double] = [0.8, 1.0, 1.2, 1.4, 1.6, 1.8, 2.0]

    private var speaker: ReaderTTSPlayer { session.speaker }

    var body: some View {
        HStack(spacing: 8) {
            ReaderBarButton(icon: "backward.end.fill", help: "Satz zurück") { speaker.previous() }
            Button { speaker.toggle() } label: {
                Group {
                    if speaker.state == .preparing { ProgressView().controlSize(.small) } else {
                        Image(systemName: speaker.state == .paused ? "play.fill" : "pause.fill").font(.system(size: 13, weight: .semibold))
                    }
                }
                .foregroundStyle(.white)
                .frame(width: 30, height: 30)
                .background(Theme.accent, in: Circle())
            }
            .buttonStyle(.plain)
            .help(speaker.state == .paused ? "Weiterlesen" : "Pause")
            ReaderBarButton(icon: "forward.end.fill", help: "Satz vor") { speaker.next() }
            Text(verbatim: speaker.current?.text ?? "")
                .flowFont(.caption)
                .foregroundStyle(.secondary)
                .lineLimit(1)
                .truncationMode(.tail)
                .frame(minWidth: 60, idealWidth: 200, maxWidth: 260, alignment: .leading)
                .help(bufferText)
            Menu {
                ForEach(Self.speeds, id: \.self) { speed in
                    MenuChoice(title(speed), isOn: speed == speaker.speed) { set(speed) }
                }
            } label: {
                Text(verbatim: title(speaker.speed)).flowFont(.callout, weight: .medium, monospacedDigit: true).frame(width: 40, height: 26).contentShape(Rectangle())
            }
            .menuStyle(.button)
            .buttonStyle(.plain)
            .menuIndicator(.hidden)
            .fixedSize()
            .help("Tempo")
            ReaderBarButton(icon: "person.wave.2", help: "Stimme") { showsVoices.toggle() }
                .popover(isPresented: $showsVoices, arrowEdge: .top) { ReaderVoiceView(vm: vm, session: session).flowThemed(vm.settings.appearance) }
            ReaderBarButton(icon: "xmark", help: "Vorlesen beenden") { session.stopReading() }
        }
        .modifier(FloatingBar())
        .onReceive(NotificationCenter.default.publisher(for: .init("HippoDebug"))) { note in
            if (note.object as? String) == "reader-voices" { showsVoices.toggle() }
        }
    }

    /// "Energiesparen · 1 Satz gepuffert"
    private var bufferText: String {
        guard session.speechSettings.ttsModelID != ReaderTTSPlayer.systemVoiceModelID else { return "Systemstimme · kein zusätzlicher Speicher".flowLocalized }
        let mode = vm.settings.energyMode.displayName.flowLocalized
        return "\(mode) · " + (speaker.bufferedAhead == 1 ? "%@ Satz gepuffert" : "%@ Sätze gepuffert").localizedText("\(speaker.bufferedAhead)")
    }

    private func title(_ speed: Double) -> String { speed.formatted(.number.precision(.fractionLength(1))) + "×" }

    private func set(_ speed: Double) {
        speaker.speed = speed
        vm.settings.readerSpeechRate = speed
    }
}

private struct ReaderVoiceView: View {
    @Bindable var vm: AppViewModel
    let session: ReaderSession

    var body: some View {
        let installed = ModelCatalog.usableTTSModels.filter { $0.isBuiltIn || ModelStore.isInstalled($0) }
        let active = session.speechSettings
        VStack(alignment: .leading, spacing: 12) {
            Text(flow: "Stimme zum Vorlesen").flowFont(.headline)
            row("Engine") {
                FlowPicker(selection: Binding(get: { active.ttsModelID }, set: { id in change { settings in
                    settings.ttsModelID = id
                    if let voice = ModelCatalog.model(id: id)?.defaultVoiceA, !voice.isEmpty { settings.ttsVoiceHostA = voice }
                } }), options: installed.map { FlowOption($0.id, $0.name) }, width: 210)
            }
            if active.ttsModelID == ReaderTTSPlayer.systemVoiceModelID {
                row("Stimme") {
                    let voices = ReaderTTSPlayer.systemVoices(language: "de") + ReaderTTSPlayer.systemVoices(language: "en")
                    FlowPicker(selection: Binding(get: { vm.settings.readerSystemVoiceID }, set: { id in change { $0.readerSystemVoiceID = id } }),
                               options: [FlowOption("", "Automatisch")] + voices.map { FlowOption($0.identifier, "\($0.name) (\($0.language))") }, width: 210)
                }
            } else if let voices = ModelCatalog.model(id: active.ttsModelID)?.availableVoices, voices.count > 1 {
                row("Stimme") {
                    FlowPicker(selection: Binding(get: { active.ttsVoiceHostA }, set: { voice in change { $0.ttsVoiceHostA = voice } }),
                               options: voices.map { FlowOption($0, $0) }, width: 210)
                }
            }
            Text(flow: "Weitere Stimmen lädst du unter Einstellungen › Modelle.").flowFont(.caption2).foregroundStyle(.secondary)
        }
        .padding(14)
        .frame(width: 330)
    }

    private func row(_ title: String, @ViewBuilder control: () -> some View) -> some View {
        HStack {
            Text(flow: title).flowFont(.callout)
            Spacer()
            control()
        }
    }

    private func change(_ edit: (inout HippoSettings) -> Void) {
        edit(&vm.settings)
        session.speaker.apply(settings: session.speechSettings)
    }
}
