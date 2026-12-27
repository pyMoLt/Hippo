import HippoCore
import FlowUI
import SwiftUI

/// Settings → Search: re-ranking as large cards (Fast / Keyword rule / Thorough), result display, the reranker
/// models, and the fine-tuning of the hybrid search under "Advanced".
struct SearchPage: View {
    @Bindable var vm: AppViewModel

    @Environment(\.flowTheme) private var theme

    private enum Rerank: Hashable { case off, rule, model }

    private var center: ModelCenter { vm.models }
    /// Every row's button has this width, so the column lines up.
    private var actionWidth: CGFloat { 150 * theme.textScale }

    private var rerank: Binding<Rerank> {
        Binding(
            get: { vm.settings.rerankerModelID != nil ? .model : (vm.settings.enableReranker ? .rule : .off) },
            set: { mode in
                switch mode {
                case .off: vm.settings.enableReranker = false; vm.settings.rerankerModelID = nil
                case .rule: vm.settings.enableReranker = true; vm.settings.rerankerModelID = nil
                case .model:
                    // "Gründlich" = the recommended reranker unless another one was picked; loads it if needed.
                    let id = vm.settings.rerankerModelID ?? ModelCatalog.Recommended.thoroughReranker
                    if let model = ModelCatalog.model(id: id) { center.useAsReranker(model) }
                }
            })
    }

    private var activeRerankFooter: String {
        switch rerank.wrappedValue {
        case .off: return "Treffer direkt aus der Suche, ohne Nachsortierung"
        case .rule: return "Begriffe, Wortnähe und Zahlen – ohne Zusatzspeicher"
        case .model: return thoroughCaption
        }
    }

    private var thoroughCaption: String {
        guard let id = vm.settings.rerankerModelID, let model = ModelCatalog.model(id: id) else {
            return "Nemotron-Rerank liest Frage und Abschnitt gemeinsam"
        }
        if center.downloads[id] != nil { return String(format: "%@ wird geladen …".flowLocalized, model.name) }
        return String(format: "%@ liest Frage und Abschnitt gemeinsam".flowLocalized, model.name)
    }

    private var graphCaption: String {
        if vm.isBuildingGraph { return vm.graphBuildStatus.isEmpty ? "Wird aufgebaut …".flowLocalized : vm.graphBuildStatus }
        if vm.graphStats.isBuilt {
            return String(format: "%@ Begriffe · %@ Verknüpfungen · %@ Relationen".flowLocalized,
                          vm.graphStats.entityCount.formatted(),
                          vm.graphStats.edgeCount.formatted(),
                          vm.graphStats.relationCount.formatted())
        }
        return "HippoRAG 2 + PathRAG · Nicht aufgebaut (Sekunden ohne KI)".flowLocalized
    }

    private var treeCaption: String {
        if vm.isBuildingTree { return vm.treeBuildStatus.isEmpty ? "Wird aufgebaut …".flowLocalized : vm.treeBuildStatus }
        if vm.treeStats.isBuilt {
            if vm.treeStats.raptorClusterCount > 0 {
                return String(format: "%@ Knoten · %@ Dokumente · %@ RAPTOR-Cluster".flowLocalized,
                              vm.treeStats.nodeCount.formatted(),
                              vm.treeStats.documentCount.formatted(),
                              vm.treeStats.raptorClusterCount.formatted())
            }
            return String(format: "%@ Knoten · %@ Dokumente (Smart-TOC)".flowLocalized,
                          vm.treeStats.nodeCount.formatted(),
                          vm.treeStats.documentCount.formatted())
        }
        return "PageIndex Smart-TOC + RAPTOR · Nicht aufgebaut".flowLocalized
    }

    var body: some View {
        SettingsFlowPage(page: .search) {
            FlowGroup("RAG-Store-Engine", footer: "Alle vier Modi nutzen dieselbe SQLite- und Vektor-Basis und lassen sich jederzeit umschalten oder neu aufbauen. Labor-Vergleich (Nemotron 8B/1B, Jina v5 & EmbeddingGemma 2): Hybrid ist der schnellste Allround-Standard; Graph-Store steigert Multi-Hop-Treffer (+8–16 %); Baum-Store erzielt mit Nemotron 8B die höchste Kapitel-Genauigkeit (0,968 MRR / +42 % nDCG).", grouped: false) {
                let engines = RAGStoreEngineKind.allCases
                Grid(horizontalSpacing: 10, verticalSpacing: 10) {
                    ForEach(Array(stride(from: 0, to: engines.count, by: 2)), id: \.self) { i in
                        GridRow {
                            ragEngineCard(engines[i])
                            if i + 1 < engines.count {
                                ragEngineCard(engines[i + 1])
                            }
                        }
                    }
                }
                .fixedSize(horizontal: false, vertical: true)
            }

            FlowGroup("Nachsortierung", footer: activeRerankFooter) {
                FlowModeStrip(selection: rerank, choices: [
                    FlowChoice(.off, "Schnell", caption: "Treffer direkt aus der Suche, ohne Nachsortierung", symbol: "hare"),
                    FlowChoice(.rule, "Wortregel", caption: "Begriffe, Wortnähe und Zahlen – ohne Zusatzspeicher", symbol: "text.word.spacing"),
                    FlowChoice(.model, "Gründlich", caption: thoroughCaption, symbol: "scope"),
                ])
            }

            FlowGroup("Indizes", footer: "Wähle deine Indexierungsvarianten: Graph-Store, Baum-Store und Teilwort-Index werden additiv in SQLite gespeichert und lassen sich jederzeit neu aufbauen oder rückstandslos entfernen.") {
                FlowRow("Graph-Store (HippoRAG 2)", caption: graphCaption, systemImage: "point.3.connected.trianglepath.dotted") {
                    if vm.isBuildingGraph {
                        ProgressView().controlSize(.small).frame(width: actionWidth)
                    } else if vm.graphStats.isBuilt {
                        HStack(spacing: 6) {
                            Button { vm.buildGraphStore(scopedOnly: false) } label: { Text(flow: "Neu aufbauen") }
                                .buttonStyle(.flowCompact)
                            Button { vm.removeGraphStore() } label: { Image(systemName: "trash") }
                                .buttonStyle(.flowQuiet)
                                .help("Graph-Store entfernen")
                        }
                        .frame(width: actionWidth, alignment: .trailing)
                    } else {
                        Button { vm.buildGraphStore(scopedOnly: false) } label: { Text(flow: "Aufbauen").frame(width: actionWidth) }
                            .buttonStyle(.flowPrimary)
                    }
                }
                FlowRow("Baum-Store (Tree-RAG)", caption: treeCaption, systemImage: "list.bullet.indent") {
                    if vm.isBuildingTree {
                        ProgressView().controlSize(.small).frame(width: actionWidth)
                    } else if vm.treeStats.isBuilt {
                        HStack(spacing: 6) {
                            Button { vm.buildTreeStore(scopedOnly: false) } label: { Text(flow: "Neu aufbauen") }
                                .buttonStyle(.flowCompact)
                            Button { vm.removeTreeStore() } label: { Image(systemName: "trash") }
                                .buttonStyle(.flowQuiet)
                                .help("Baum-Store entfernen")
                        }
                        .frame(width: actionWidth, alignment: .trailing)
                    } else {
                        Button { vm.buildTreeStore(scopedOnly: false) } label: { Text(flow: "Aufbauen").frame(width: actionWidth) }
                            .buttonStyle(.flowPrimary)
                    }
                }
                FlowRow("Teilwort-Index",
                        caption: vm.hasTrigramIndex
                            ? "Angelegt · findet Wortteile & Komposita".flowLocalized
                            : String(format: "Nicht angelegt · etwa %@ zusätzlich".flowLocalized,
                                     ByteCountFormatter.string(fromByteCount: vm.trigramIndexEstimateBytes(), countStyle: .file)),
                        systemImage: "textformat.abc.dottedunderline") {
                    if vm.isBuildingTrigramIndex {
                        ProgressView().controlSize(.small)
                            .frame(width: actionWidth)
                    } else if vm.hasTrigramIndex {
                        Button { vm.removeTrigramIndex() } label: { Text(flow: "Entfernen").frame(width: actionWidth) }
                            .buttonStyle(.flowCompact)
                    } else {
                        Button { vm.buildTrigramIndex() } label: { Text(flow: "Anlegen").frame(width: actionWidth) }
                            .buttonStyle(.flowPrimary)
                    }
                }
            }

            FlowGroup("Ergebnisse") {
                FlowStepperRow(title: "Angezeigte Treffer", valueText: "\(vm.settings.maxDisplayedResults)",
                               value: $vm.settings.maxDisplayedResults, range: 3...30)
                FlowStepperRow(title: "Kontext ringsum", caption: "Abschnitte vor und nach dem Treffer",
                               valueText: "±\(vm.settings.defaultContextRadius)", value: $vm.settings.defaultContextRadius, range: 0...4)
                Toggle(isOn: $vm.settings.showSurroundingContextExpanded) {
                    FlowLabel("Kontext in Trefferkarten aufgeklappt zeigen")
                }
                FlowSegmented(selection: $vm.settings.chunkDisplayMode, options: [
                    FlowOption(.cleaned, "Lesetext"), FlowOption(.raw, "Original"),
                ])
                .flowRow("Textdarstellung", caption: "Lesetext: Silbentrennung und Umbrüche bereinigt")
            }

            FlowGroup("Reranker-Modelle", footer: "Im Labor verbessern nur die multimodalen Reranker (Nemotron, Qwen3-VL, Jina m0) auch starke Suchmodelle; BGE und Qwen3 0.6B helfen nur schwächeren. Modelle werden bei der ersten Suche geladen und im Leerlauf wieder entladen; sie gelten auch für CLI und MCP. Entfernen unter Modelle.") {
                ForEach(ModelCatalog.usableRerankers) { model in
                    rerankerRow(model)
                }
            }

            FlowAdvancedSection("Erweitert", subtitle: "Auto-Merging, Graph-Modus, RAPTOR, Kontext-Veredelung & Gewichtung") {
                FlowGroup("RAG-Store 2.0 & Veredelung", footer: "Für OpenIE-Relationen, RAPTOR-Summaries und Kontext-Veredelung nutzt Hippo den unter KI-Antworten → Aufgaben für „Indizierung“ gewählten Anbieter (lokaler Server oder externer OpenAI-API-Endpunkt).") {
                    Toggle(isOn: $vm.settings.enableAutoMerging) {
                        FlowLabel("Parent-Section Auto-Merging",
                                  caption: "Benachbarte Treffer desselben Abschnitts automatisch zu einem zusammenhängenden Block verschmelzen")
                    }
                    FlowPicker(selection: $vm.settings.graphBuildMode, options: GraphBuildMode.allCases.map {
                        FlowOption($0, $0.displayName)
                    })
                    .flowRow("Graph-Aufbau", caption: vm.settings.graphBuildMode.subtitle)
                    Toggle(isOn: $vm.settings.enableTreeRAPTORSummaries) {
                        FlowLabel("RAPTOR Themen-Summaries (KI)",
                                  caption: "Erstellt beim Baum-Aufbau zusätzlich thematische Cluster-Zusammenfassungen über ganze Fächer")
                    }
                    Toggle(isOn: $vm.settings.enableContextualEnrichment) {
                        FlowLabel("Kontext- & Fakten-Veredelung nutzen",
                                  caption: "Bindet gespeicherte Dokument-Einordnungen (Contextual Retrieval) in Suche und Antworten ein")
                    }
                    FlowRow("Kontext-Veredelung (KI)",
                            caption: vm.isEnrichingContext
                                ? vm.enrichmentStatus
                                : (vm.enrichmentStats.isBuilt
                                    ? String(format: "%@ Abschnitte in %@ Dokumenten veredelt".flowLocalized,
                                             vm.enrichmentStats.enrichedChunkCount.formatted(),
                                             vm.enrichmentStats.enrichedDocumentCount.formatted())
                                    : (vm.hasSelection ? "Veredelt die aktuelle Seitenleisten-Auswahl".flowLocalized : "Wähle links ein Fach oder Dokument zum gezielten Veredeln".flowLocalized)),
                            systemImage: "text.badge.star") {
                        if vm.isEnrichingContext {
                            ProgressView().controlSize(.small).frame(width: actionWidth)
                        } else if vm.enrichmentStats.isBuilt {
                            HStack(spacing: 6) {
                                Button { vm.enrichContext(scopedOnly: vm.hasSelection) } label: { Text(flow: "Veredeln") }
                                    .buttonStyle(.flowCompact)
                                Button { vm.removeEnrichments() } label: { Image(systemName: "trash") }
                                    .buttonStyle(.flowQuiet)
                                    .help("Kontext-Veredelung entfernen")
                            }
                            .frame(width: actionWidth, alignment: .trailing)
                        } else {
                            Button { vm.enrichContext(scopedOnly: vm.hasSelection) } label: { Text(flow: "Veredeln").frame(width: actionWidth) }
                                .buttonStyle(.flowCompact)
                        }
                    }
                }
                FlowGroup("Gewichtung", footer: "Die Vektorsuche zählt immer voll. Empfohlen = Labor-Werte des Suchmodells: starke Modelle (★★★) nur Vektoren plus Treffer mit allen Wörtern; schwächere zusätzlich Teilwörter. Einzelne Wörter (BM25) verschlechterten im Labor jedes gute Modell.") {
                    FlowSegmented(selection: $vm.settings.customSearchWeights, options: [
                        FlowOption(false, "Empfohlen".localizedText()), FlowOption(true, "Eigene".localizedText()),
                    ])
                    .flowRow("Gewichtung", caption: activeWeightsCaption)
                    if vm.settings.customSearchWeights {
                        weightSlider("Alle Wörter", caption: "Abschnitte, die jedes Suchwort enthalten", \.exact)
                        weightSlider("Teilwörter", caption: "Wortstämme in zusammengesetzten Wörtern (Teilwort-Index)", \.trigram)
                        weightSlider("Einzelne Wörter", caption: "Jedes Suchwort für sich (BM25)", \.word)
                    }
                }
                FlowGroup("Hybride Suche", footer: "Treffer unter der Mindest-Relevanz werden ausgeblendet, sofern es bessere gibt; Bilder erscheinen erst ab ihrer Mindest-Passung.") {
                    FlowSliderRow(title: "Mindest-Relevanz", valueText: String(format: "%.2f", vm.settings.minCosineScore),
                                  value: $vm.settings.minCosineScore, range: 0.1...0.8, step: 0.02)
                    FlowPicker(selection: $vm.settings.searchContentMode, options: SearchContentMode.allCases.map {
                        FlowOption($0, $0.displayName, systemImage: $0.icon)
                    })
                    .flowRow("Suchen in")
                    FlowSliderRow(title: "Mindest-Passung für Bilder", valueText: String(format: "%.2f", vm.settings.minFigureScore),
                                  value: $vm.settings.minFigureScore, range: 0.1...0.6, step: 0.01)
                    FlowStepperRow(title: "Kandidaten für die Nachsortierung", valueText: "\(vm.settings.rerankCandidatePoolSize)",
                                   value: Binding(get: { vm.settings.rerankCandidatePoolSize },
                                                  set: { vm.settings.rerankCandidatePoolSize = $0; vm.settings.retrievalTopKPool = $0 }),
                                   range: 10...40, step: 2)
                        .disabled(rerank.wrappedValue == .off)
                }
                HStack {
                    Spacer()
                    Button("Alle Sucheinstellungen zurücksetzen", role: .destructive) { resetSearch() }
                        .buttonStyle(.flowDestructive)
                }
            }
        }
        .onAppear { vm.refreshTrigramState() }
    }

    private var activeWeightsCaption: String {
        let w = vm.settings.customSearchWeights ? vm.settings.searchWeights : SearchWeights.recommended(for: vm.models.activeEmbeddingID)
        var parts = ["Vektor 1".flowLocalized]
        if w.exact > 0 { parts.append(String(format: "Alle Wörter %.2f".flowLocalized, w.exact)) }
        if w.trigram > 0 { parts.append(String(format: "Teilwörter %.2f".flowLocalized, w.trigram)) }
        if w.word > 0 { parts.append(String(format: "Einzelne Wörter %.2f".flowLocalized, w.word)) }
        return parts.joined(separator: " · ")
    }

    private func weightSlider(_ title: String, caption: String, _ key: WritableKeyPath<SearchWeights, Double>) -> some View {
        FlowSliderRow(title: title, caption: caption, valueText: String(format: "%.2f", vm.settings.searchWeights[keyPath: key]),
                      value: Binding(get: { vm.settings.searchWeights[keyPath: key] },
                                     set: { vm.settings.searchWeights[keyPath: key] = $0 }),
                      range: 0...1, step: 0.05)
    }

    @ViewBuilder
    private func ragEngineCard(_ engine: RAGStoreEngineKind) -> some View {
        let selected = vm.settings.ragStoreEngine == engine
        let isReady: Bool = {
            switch engine {
            case .hybrid: return true
            case .graph: return vm.graphStats.isBuilt
            case .tree: return vm.treeStats.isBuilt
            case .connected: return vm.graphStats.isBuilt && vm.treeStats.isBuilt
            }
        }()
        let statusNote: String = {
            if isReady { return "Bereit".flowLocalized }
            return engine == .connected ? "Indizes unten aufbauen".flowLocalized : "Index unten aufbauen".flowLocalized
        }()

        Button {
            withAnimation(theme.animation(.smooth(duration: 0.24))) {
                vm.settings.ragStoreEngine = engine
            }
        } label: {
            VStack(alignment: .leading, spacing: 8) {
                ViewThatFits(in: .horizontal) {
                    HStack(alignment: .center, spacing: 8) {
                        ragEngineHeaderIconAndTitle(engine, selected: selected)
                        Spacer(minLength: 4)
                        Badge(text: engine.recommendationBadge, style: selected || engine == .hybrid ? .accent : .neutral)
                    }
                    VStack(alignment: .leading, spacing: 6) {
                        ragEngineHeaderIconAndTitle(engine, selected: selected)
                        Badge(text: engine.recommendationBadge, style: selected || engine == .hybrid ? .accent : .neutral)
                    }
                }

                Text(flow: engine.subtitle)
                    .flowFont(.caption)
                    .foregroundStyle(.secondary)
                    .lineLimit(2)
                    .fixedSize(horizontal: false, vertical: true)
                    .multilineTextAlignment(.leading)

                Spacer(minLength: 2)

                Divider().opacity(0.32)

                VStack(alignment: .leading, spacing: 4) {
                    HStack(spacing: 8) {
                        HStack(spacing: 2) {
                            ForEach(0..<3, id: \.self) { i in
                                Image(systemName: i < engine.accuracyStars ? "star.fill" : "star")
                                    .font(.system(size: 9))
                                    .foregroundStyle(i < engine.accuracyStars ? theme.accentText : Color.secondary.opacity(0.4))
                            }
                        }
                        HStack(spacing: 3) {
                            Image(systemName: engine.speedSymbol)
                                .font(.system(size: 9.5))
                                .foregroundStyle(.secondary)
                            Text(flow: engine.speedLabel)
                                .flowFont(.caption2, weight: .medium)
                                .foregroundStyle(.secondary)
                                .lineLimit(1)
                        }
                        Spacer(minLength: 0)
                        HStack(spacing: 3) {
                            if isReady {
                                Image(systemName: "checkmark.circle.fill")
                                    .font(.system(size: 9.5))
                                    .foregroundStyle(FlowTheme.positiveText)
                            }
                            Text(statusNote)
                                .flowFont(.caption2, weight: .medium)
                                .foregroundStyle(isReady ? Theme.success : Theme.warning)
                                .lineLimit(1)
                                .minimumScaleFactor(0.82)
                        }
                    }

                    HStack(alignment: .top, spacing: 5) {
                        Image(systemName: engine.modelSuitabilitySymbol)
                            .font(.system(size: 9.5))
                            .foregroundStyle(selected ? theme.accentText : .secondary)
                            .frame(width: 12)
                            .padding(.top, 2)
                        Text(flow: engine.modelSuitability)
                            .flowFont(.caption2)
                            .foregroundStyle(.secondary)
                            .lineLimit(2)
                            .fixedSize(horizontal: false, vertical: true)
                    }

                    HStack(alignment: .top, spacing: 5) {
                        Image(systemName: "cube.transparent")
                            .font(.system(size: 9.5))
                            .foregroundStyle(.secondary)
                            .frame(width: 12)
                            .padding(.top, 2)
                        Text(flow: engine.recommendedEngines)
                            .flowFont(.caption2)
                            .foregroundStyle(.tertiary)
                            .lineLimit(2)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                }
            }
            .padding(12)
            .frame(maxWidth: .infinity, minHeight: 148 * theme.textScale, maxHeight: .infinity, alignment: .topLeading)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .flowCard(highlighted: selected)
        .accessibilityElement(children: .combine)
        .accessibilityAddTraits(selected ? [.isButton, .isSelected] : .isButton)
    }

    private func ragEngineHeaderIconAndTitle(_ engine: RAGStoreEngineKind, selected: Bool) -> some View {
        HStack(alignment: .center, spacing: 8) {
            Image(systemName: engine.symbol)
                .flowFont(size: 13.5, weight: .semibold)
                .foregroundStyle(selected ? Color.white : theme.accentText)
                .frame(width: 28 * theme.textScale, height: 28 * theme.textScale)
                .background(selected ? AnyShapeStyle(theme.accent) : AnyShapeStyle(theme.accent.opacity(0.14)),
                            in: .rect(cornerRadius: 8, style: .continuous))
            Text(flow: engine.displayName)
                .flowFont(.callout, weight: .semibold)
                .foregroundStyle(.primary)
                .lineLimit(1)
                .fixedSize(horizontal: true, vertical: false)
        }
    }

    @ViewBuilder
    private func rerankerRow(_ model: ModelDescriptor) -> some View {
        let active = vm.settings.rerankerModelID == model.id
        let caption = String(repeating: "★", count: model.accuracyStars) + " · " + model.speed.displayName.flowLocalized
            + " · " + model.summary.flowLocalized
        FlowRow(model.name, caption: caption, systemImage: active ? "checkmark.circle.fill" : "arrow.up.arrow.down") {
            Group {
                if let dl = center.downloads[model.id] {
                    HStack(spacing: 6) {
                        ProgressView(value: dl.fraction)
                        Button { center.cancelDownload(model) } label: { Image(systemName: "xmark.circle.fill") }
                            .buttonStyle(.flowQuiet)
                            .accessibilityLabel("Download abbrechen")
                    }
                    .frame(width: actionWidth)
                } else if active {
                    Button { center.disableReranker() } label: { Text(flow: "Ausschalten").frame(width: actionWidth) }
                        .buttonStyle(.flowCompact)
                } else if center.isInstalled(model.id) {
                    Button { center.useAsReranker(model) } label: { Text(flow: "Verwenden").frame(width: actionWidth) }
                        .buttonStyle(.flowCompact)
                } else {
                    Button { center.download(model) } label: {
                        Label(String(format: "Laden · %@".flowLocalized, ModelsPage.size(Int64(model.downloadSizeMB) << 20)),
                              systemImage: "arrow.down.circle")
                            .frame(width: actionWidth)
                    }
                    .buttonStyle(.flowPrimary)
                }
            }
        }
    }

    private func resetSearch() {
        let d = HippoSettings()
        vm.settings.maxDisplayedResults = d.maxDisplayedResults
        vm.settings.defaultContextRadius = d.defaultContextRadius
        vm.settings.enableReranker = d.enableReranker
        vm.settings.rerankCandidatePoolSize = d.rerankCandidatePoolSize
        vm.settings.retrievalTopKPool = d.retrievalTopKPool
        vm.settings.hybridDenseWeight = d.hybridDenseWeight
        vm.settings.customSearchWeights = d.customSearchWeights
        vm.settings.searchWeights = d.searchWeights
        vm.settings.hybridBM25Weight = d.hybridBM25Weight
        vm.settings.minCosineScore = d.minCosineScore
        vm.settings.minFigureScore = d.minFigureScore
        vm.settings.searchContentMode = d.searchContentMode
        vm.settings.enableAutoMerging = d.enableAutoMerging
        vm.settings.ragStoreEngine = d.ragStoreEngine
        vm.settings.graphBuildMode = d.graphBuildMode
        vm.settings.searchDepthMode = d.searchDepthMode
        vm.settings.enableTreeRAPTORSummaries = d.enableTreeRAPTORSummaries
        vm.settings.enableContextualEnrichment = d.enableContextualEnrichment
    }
}
