import HippoCore
import FlowUI
import SwiftUI

/// Settings → Indexing: what gets embedded for figures (large cards, incl. text-only), folders, library actions;
/// engine, vector size and chunking under "Advanced".
struct IndexingPage: View {
    @Bindable var vm: AppViewModel
    @Environment(\.flowTheme) private var theme

    private var actionWidth: CGFloat { 148 * theme.textScale }

    private var imageVectorFooter: String {
        switch vm.settings.imageVectorMode {
        case .adaptive:
            return "„Automatisch“ bettet bei Vorlesungsfolien die ganze Folie ein und bei Skripten oder Büchern jede Abbildung mit Umfeld und Beschriftung. Gilt für neu indizierte Dokumente."
        case .fullPage:
            return "Erzeugt einen Bildvektor pro ganzer Seite plus freigestellte Abbildungen. Gilt für neu indizierte Dokumente."
        case .cropsOnly:
            return "Bettet ausschließlich einzelne freigestellte Abbildungen mit ihrem Umfeld ein. Gilt für neu indizierte Dokumente."
        case .disabled:
            return "Abbildungen werden nur über ihre Bildunterschrift und den umgebenden Text gesucht (kein Bildmodell geladen). Gilt für neu indizierte Dokumente."
        }
    }

    var body: some View {
        SettingsFlowPage(page: .indexing) {
            FlowGroup("Bild-Vektoren", footer: imageVectorFooter) {
                FlowModeStrip(selection: $vm.settings.imageVectorMode, choices: [
                    FlowChoice(.adaptive, "Automatisch", caption: "Folien ganz, Buchabbildungen mit Umfeld", symbol: "wand.and.stars"),
                    FlowChoice(.fullPage, "Ganze Seite", caption: "Ein Bildvektor je Seite plus Ausschnitte", symbol: "doc.richtext"),
                    FlowChoice(.cropsOnly, "Ausschnitte", caption: "Nur freigestellte Abbildungen", symbol: "crop"),
                    FlowChoice(.disabled, "Nur Text", caption: "Bilder nur über Beschriftung", symbol: "text.alignleft"),
                ])
            }

            FlowGroup("Multimodal & Aufnahmen", footer: "KI-Bildbeschreibungen nutzen das unter Antworten für „Bildbeschreibungen“ gewählte Modell und verbessern die Stichwort- und Bildsuche. Transkripte von Vorlesungen liegen als Markdown und JSON im Hippo-Ordner.") {
                Toggle(isOn: $vm.settings.enableAIImageDescriptions) {
                    FlowLabel("KI-Bildbeschreibungen beim Indizieren erzeugen",
                              caption: "Beschreibt Abbildungen sachlich für präzisere Suche (braucht ein Vision-Sprachmodell)")
                }
                if vm.hasInternalBattery {
                    Toggle(isOn: $vm.settings.transcribeOnlyOnACPower) {
                        FlowLabel("Vorlesungsaufnahmen nur am Netzteil transkribieren",
                                  caption: "Im Energiemodus „Maximal“ immer aktiv; am Akku sonst in der Warteschlange")
                    }
                }
                FlowRow("Transkripte-Ordner", caption: HippoPaths.transcriptsDir.path, systemImage: "waveform") {
                    Button {
                        try? FileManager.default.createDirectory(at: HippoPaths.transcriptsDir, withIntermediateDirectories: true)
                        NSWorkspace.shared.activateFileViewerSelecting([HippoPaths.transcriptsDir])
                    } label: {
                        Text(flow: "Im Finder zeigen").frame(width: actionWidth)
                    }
                    .buttonStyle(.flowCompact)
                }
            }

            FlowGroup("Ordner", footer: "Neue oder geänderte Dokumente und Aufnahmen in importierten Ordnern werden automatisch per FSEvents und nach dem gewählten Prüfintervall indiziert (nur am Netzteil, wenn so eingestellt). Unveränderte Dateien werden übersprungen.") {
                Toggle(isOn: $vm.settings.autoWatchFolders) {
                    FlowLabel("Importierte Ordner überwachen", caption: "Reagiert sofort auf neue Dateien (FSEvents) und prüft zusätzlich regelmäßig")
                }
                if vm.settings.autoWatchFolders {
                    FlowRow("Prüfintervall", caption: "Regelmäßiger Abgleich im Hintergrund zusätzlich zu FSEvents", systemImage: "clock.arrow.2.circlepath") {
                        FlowPicker(selection: $vm.settings.watchIntervalMinutes, options: [
                            FlowOption(0, "Nur bei Änderungen"),
                            FlowOption(15, "Alle 15 Min."),
                            FlowOption(30, "Alle 30 Min."),
                            FlowOption(60, "Stündlich"),
                            FlowOption(180, "Alle 3 Std."),
                        ], width: actionWidth)
                    }
                }
                FlowRow("Ordner jetzt synchronisieren", caption: folderSyncCaption) {
                    Button { vm.syncFolders() } label: { Text(flow: "Synchronisieren").frame(width: actionWidth) }
                        .buttonStyle(.flowCompact)
                        .disabled(!vm.settings.autoWatchFolders || vm.isIndexing || vm.watchedFolders.isEmpty)
                }
                if !vm.watchedFolders.isEmpty {
                    ForEach(vm.watchedFolders) { folder in
                        FlowRow(folder.name, caption: folder.path, systemImage: "folder.badge.gearshape") {
                            HStack(spacing: 6) {
                                Button {
                                    NSWorkspace.shared.activateFileViewerSelecting([URL(fileURLWithPath: folder.path)])
                                } label: {
                                    Image(systemName: "folder")
                                }
                                .buttonStyle(.flowCompact)
                                .help("Im Finder zeigen")
                                .accessibilityLabel("Im Finder zeigen")
                                Button {
                                    vm.stopWatchingFolder(id: folder.id)
                                } label: {
                                    Image(systemName: "xmark")
                                }
                                .buttonStyle(.flowCompact)
                                .help("Überwachung für diesen Ordner beenden (Dokumente bleiben erhalten)")
                                .accessibilityLabel("Überwachung beenden")
                            }
                        }
                    }
                }
            }

            if vm.isIndexing { progress }

            FlowGroup("Bibliothek", footer: "„Bildunterschriften aktualisieren“ liest die Unterschriften unbeschrifteter Abbildungen neu aus der Textebene der PDF und aktualisiert ihre Suchdaten – ohne Neuindizierung.") {
                FlowRow("Ganze Bibliothek neu indizieren", caption: String(format: "%@ Dokumente".flowLocalized, vm.documents.count.formatted())) {
                    Button { vm.reindex(vm.documents) } label: { Text(flow: "Neu indizieren").frame(width: actionWidth) }
                        .buttonStyle(.flowCompact)
                        .disabled(vm.isIndexing || vm.documents.isEmpty)
                }
                if vm.hasSelection {
                    FlowRow("Nur Auswahl neu indizieren", caption: String(format: "%@ Dokumente".flowLocalized, vm.scopedDocuments.count.formatted())) {
                        Button { vm.reindex(vm.scopedDocuments) } label: { Text(flow: "Neu indizieren").frame(width: actionWidth) }
                            .buttonStyle(.flowCompact)
                            .disabled(vm.isIndexing)
                    }
                }
                FlowRow("Doppelte Dokumente bereinigen") {
                    Button { vm.deduplicateLibrary() } label: { Text(flow: "Bereinigen").frame(width: actionWidth) }
                        .buttonStyle(.flowCompact)
                        .disabled(vm.isIndexing || vm.documents.count < 2)
                }
                FlowRow("Bildunterschriften aus dem PDF-Text aktualisieren") {
                    Button { vm.refreshFigureCaptions() } label: {
                        Text(flow: vm.isRefreshingCaptions ? "Läuft …" : "Aktualisieren").frame(width: actionWidth)
                    }
                    .buttonStyle(.flowCompact)
                    .disabled(vm.isIndexing || vm.isRefreshingCaptions || vm.documents.isEmpty)
                }
            }

            FlowAdvancedSection("Erweitert", subtitle: "Engine, Vektorgröße, Anfrage-Präfix und Zerlegung in Abschnitte") {
                FlowGroup("Embedding-Feinabstimmung", footer: "Das aktive Modell wählst du unter Einstellungen → Modelle. Vektorgröße (Matryoshka) und Anfrage-Präfix gelten für MRL-fähige Modelle wie EmbeddingGemma 2.") {
                    FlowPicker(selection: Binding(get: { vm.activeEngine }, set: { vm.switchEngine(to: $0) }),
                               options: EngineKind.allCases.map { FlowOption($0, $0.displayName) }, width: 268)
                        .flowRow("Engine")
                        .disabled(vm.isSwitchingEngine || vm.isIndexing)
                    FlowPicker(selection: $vm.settings.embeddingDimension,
                               options: MatryoshkaDimension.allCases.map { FlowOption($0, $0.displayName) }, width: 268)
                        .flowRow("Vektorgröße")
                    FlowPicker(selection: $vm.settings.embeddingTaskMode,
                               options: EmbeddingTaskMode.allCases.map { FlowOption($0, $0.displayName) }, width: 268)
                        .flowRow("Anfrage-Präfix")
                    FlowRow("Arbeitsspeicher") {
                        Text("\(Int(vm.memoryUsageMB)) MB").flowFont(.callout, monospacedDigit: true).foregroundStyle(.secondary)
                    }
                }
                FlowGroup("Zerlegung", footer: "Gilt für neu indizierte Dokumente. Bestehende über „Neu indizieren“ aktualisieren.") {
                    FlowStepperRow(title: "Abschnittsgröße", valueText: String(format: "%d Zeichen".flowLocalized, vm.settings.targetChunkSize),
                                   value: $vm.settings.targetChunkSize, range: 300...2000, step: 50)
                    FlowStepperRow(title: "Überlappung", valueText: String(format: "%d Zeichen".flowLocalized, vm.settings.chunkOverlap),
                                   value: $vm.settings.chunkOverlap, range: 0...500, step: 25)
                    FlowStepperRow(title: "Mindestlänge", valueText: String(format: "%d Zeichen".flowLocalized, vm.settings.minChunkLength),
                                   value: $vm.settings.minChunkLength, range: 20...200, step: 10)
                    Toggle(isOn: $vm.settings.enableFigureCropping) {
                        FlowLabel("Abbildungen per Apple Vision ausschneiden")
                    }
                    Toggle(isOn: $vm.settings.directAudioEmbeddingsEnabled) {
                        FlowLabel("Direktes Audio-Embedding zusätzlich (EmbeddingGemma 2)",
                                  caption: "Mischt Audio-Segmente ins Transkript-Embedding ein, wenn EmbeddingGemma 2 aktiv ist")
                    }
                    FlowStepperRow(title: "Render-Auflösung", valueText: "\(vm.settings.renderDPI) DPI",
                                   value: $vm.settings.renderDPI, range: 96...300, step: 12)
                }
            }
        }
    }

    private var folderSyncCaption: String {
        let base = String(format: "%@ überwachte Ordner".flowLocalized, vm.watchedFolders.count.formatted())
        guard let last = vm.lastFolderSyncAt else { return base }
        let time = last.formatted(date: .omitted, time: .shortened)
        return "\(base) · \("Zuletzt geprüft".flowLocalized) \(time)"
    }

    private var progress: some View {
        FlowBlock {
            HStack(spacing: 10) {
                if vm.importer.isEffectivelyPaused {
                    Image(systemName: "pause.circle.fill").foregroundStyle(FlowTheme.cautionText)
                } else {
                    ProgressView().controlSize(.small)
                }
                Text(vm.importer.current.map { "\($0.title)\($0.detail.isEmpty ? "" : " · \(ImportQueue.shown($0.detail))")" } ?? vm.progressMessage)
                    .flowFont(.callout)
                    .lineLimit(1)
                Spacer()
                Button(vm.importer.isEffectivelyPaused ? "Fortsetzen" : "Pausieren") { vm.importer.togglePause() }
                    .buttonStyle(.flowCompact)
                Button("Abbrechen", role: .destructive) { vm.importer.cancelAll() }
                    .buttonStyle(FlowButtonStyle(kind: .destructive, compact: true))
            }
        }
    }
}
