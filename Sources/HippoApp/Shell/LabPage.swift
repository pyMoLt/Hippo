import HippoCore
import FlowUI
import HippoEmbedders
import SwiftUI

/// Settings → Lab: measures the embedding engines on this Mac. Results as rows that compare the engines side by side
/// (bars scaled per metric, the better value marked), instead of one chart whose scale a single outlier dominates.
struct LabPage: View {
    @Bindable var vm: AppViewModel

    var body: some View {
        SettingsFlowPage(page: .lab) {
            modelLab
            rerankLab
            // Same row layout as the model lab above: icon, title, caption, button aligned on the right.
            FlowGroup("Engines") {
                FlowRowLayout(title: "Engine-Test",
                              caption: "Vergleicht llama.cpp (Metal) und MLX auf diesem Mac: Ladezeit, Antwortzeit, Durchsatz, Speicher und ob beide dieselben Vektoren liefern. Dauert etwa eine Minute.",
                              systemImage: "cpu") {
                    Button(vm.isBenchmarking ? "Läuft …" : "Test starten") { vm.runEngineBenchmark() }
                        .buttonStyle(.flowPrimary)
                        .disabled(vm.isBenchmarking)
                }
                if vm.isBenchmarking {
                    HStack(spacing: 8) {
                        ProgressView().controlSize(.small)
                        Text(verbatim: vm.progressMessage).flowFont(.caption).foregroundStyle(.secondary)
                    }
                    .padding(.horizontal, 16).padding(.vertical, 8)
                }
            }

            if let r = vm.benchmarkReport {
                FlowGroup("Ergebnis · \(r.hardwareModel)", footer: r.recommendation) {
                    FlowRow("Vektor-Übereinstimmung", caption: "Kosinus zwischen den Vektoren beider Engines") {
                        Text(String(format: "%.4f", r.meanTextCosineSimilarity ?? 0)).flowFont(.callout, monospacedDigit: true)
                    }
                    FlowRow("Gleicher Top-Treffer") {
                        Text(String(format: "%.0f %%", r.topKAgreementRate ?? 0)).flowFont(.callout, monospacedDigit: true)
                    }
                }
                if let l = r.llamaMetrics, let m = r.mlxMetrics {
                    FlowGroup("llama.cpp im Vergleich zu MLX", footer: "Der kürzere Balken ist besser – beim Durchsatz der längere.") {
                        compare("Laden", l.textLoadMs, m.textLoadMs, unit: "ms", lowerIsBetter: true)
                        compare("Anfrage (Median)", l.queryLatencyP50Ms, m.queryLatencyP50Ms, unit: "ms", lowerIsBetter: true)
                        compare("Anfrage (langsamste 5 %)", l.queryLatencyP95Ms, m.queryLatencyP95Ms, unit: "ms", lowerIsBetter: true)
                        compare("Durchsatz", l.batchTextThroughputChunksPerSec, m.batchTextThroughputChunksPerSec, unit: "Abschnitte/s", lowerIsBetter: false)
                        compare("Speicher-Spitze", l.peakMemoryMB, m.peakMemoryMB, unit: "MB", lowerIsBetter: true)
                    }
                }
            } else if !vm.isBenchmarking {
                FlowEmptyState(symbol: "flask", title: "Noch kein Test", message: "Starte den Test, um die Engines auf diesem Mac zu vergleichen.".localizedText())
            }
        }
    }

    // MARK: Models on this Mac

    private var modelLab: some View {
        let center = vm.models
        let results = center.labResults
            .filter { r in ModelCatalog.model(id: r.modelID)?.role == .embedding }
            .sorted { $0.mrr10 > $1.mrr10 }
        return FlowGroup("Modelle auf diesem Mac", footer: "Wiederfinden: Ein Satz wird aus einem Abschnitt deiner Bibliothek genommen und als Frage gestellt; das Modell muss den Abschnitt (ohne diesen Satz) unter 1.000 Kandidaten finden. Gleiche Stichprobe für alle Modelle, gemessen im aktuellen Energiemodus.") {
            FlowRowLayout(title: "Geladene Textmodelle messen", caption: center.labCandidates.map(\.name).joined(separator: " · "), systemImage: "flask") {
                if let run = center.labRun, !run.rerank {
                    Button("Abbrechen") { center.cancelLab() }.buttonStyle(.flowCompact)
                } else {
                    Button("Messen") { center.runLab() }
                        .buttonStyle(.flowPrimary)
                        .disabled(center.labCandidates.isEmpty || center.labRun != nil)
                }
            }
            if let run = center.labRun, !run.rerank {
                VStack(alignment: .leading, spacing: 4) {
                    ProgressView(value: (Double(run.index) + run.fraction) / Double(max(1, run.count)))
                    Text(verbatim: String(format: "%@ (%ld von %ld)".flowLocalized, run.name, run.index + 1, run.count))
                        .flowFont(.caption).foregroundStyle(.secondary)
                }
                .padding(.horizontal, 16).padding(.vertical, 8)
            }
            if let error = center.labError, center.labRun == nil {
                FlowNote(error, systemImage: "exclamationmark.triangle", tone: .warning).padding(.horizontal, 16)
            }
            if !results.isEmpty {
                Grid(alignment: .trailing, horizontalSpacing: 14, verticalSpacing: 6) {
                    GridRow {
                        Text(flow: "Modell").gridColumnAlignment(.leading)
                        Text(flow: "Treffer")
                        Text(flow: "Platz 1")
                        Text(flow: "Top 10")
                        Text(flow: "Tempo")
                        Text(flow: "Antwortzeit")
                        Text(flow: "Laden")
                    }
                    .flowFont(.caption, weight: .semibold)
                    .foregroundStyle(.secondary)
                    ForEach(results) { r in
                        GridRow {
                            Text(verbatim: r.name).gridColumnAlignment(.leading).lineLimit(1)
                            Text(verbatim: String(format: "%.3f", r.mrr10)).fontWeight(r.modelID == results.first?.modelID ? .semibold : .regular)
                            Text(verbatim: String(format: "%.0f %%", r.top1 * 100))
                            Text(verbatim: String(format: "%.0f %%", r.top10 * 100))
                            Text(verbatim: String(format: "%.0f/s", r.chunksPerSecond))
                            Text(verbatim: String(format: "%.0f ms", r.queryP50Ms))
                            Text(verbatim: String(format: "%.1f s", r.loadSeconds))
                        }
                        .flowFont(.callout, monospacedDigit: true)
                    }
                }
                .padding(.horizontal, 16).padding(.vertical, 10)
                Text(verbatim: String(format: "Treffer = MRR@10 bei 100 Fragen · Tempo = Abschnitte pro Sekunde beim Indizieren · Antwortzeit = Median je Frage · zuletzt %@".flowLocalized,
                                      (results.map(\.date).max() ?? Date()).formatted(date: .abbreviated, time: .shortened)))
                    .flowFont(.caption).foregroundStyle(.secondary)
                    .padding(.horizontal, 16).padding(.bottom, 10)
            }
        }
    }

    // MARK: Rerankers on this Mac

    private var rerankLab: some View {
        let center = vm.models
        let results = center.labResults
            .filter { r in ModelCatalog.model(id: r.modelID)?.role == .reranker }
            .sorted { $0.mrr10 > $1.mrr10 }
        let base = results.first.flatMap { r in r.baseModelID.flatMap(ModelCatalog.model(id:))?.name ?? r.baseModelID }
            ?? ModelCatalog.model(id: center.activeEmbeddingID)?.name ?? center.activeEmbeddingID
        return FlowGroup("Reranker auf diesem Mac", footer: String(format: "Gleiche Aufgabe wie oben: %@ findet je Frage die ersten 30 Kandidaten, jeder Reranker sortiert sie neu (50 Fragen). „Ohne“ = Reihenfolge des Suchmodells.".flowLocalized, base)) {
            FlowRowLayout(title: "Geladene Reranker messen", caption: center.rerankLabCandidates.map(\.name).joined(separator: " · "),
                          systemImage: "arrow.up.arrow.down") {
                if let run = center.labRun, run.rerank {
                    Button("Abbrechen") { center.cancelLab() }.buttonStyle(.flowCompact)
                } else {
                    Button("Messen") { center.runRerankLab() }
                        .buttonStyle(.flowPrimary)
                        .disabled(center.rerankLabCandidates.isEmpty || center.labRun != nil)
                }
            }
            if let run = center.labRun, run.rerank {
                VStack(alignment: .leading, spacing: 4) {
                    ProgressView(value: (Double(run.index) + run.fraction) / Double(max(1, run.count)))
                    Text(verbatim: String(format: "%@ (%ld von %ld)".flowLocalized, run.name, run.index + 1, run.count))
                        .flowFont(.caption).foregroundStyle(.secondary)
                }
                .padding(.horizontal, 16).padding(.vertical, 8)
            }
            if !results.isEmpty {
                Grid(alignment: .trailing, horizontalSpacing: 14, verticalSpacing: 6) {
                    GridRow {
                        Text(flow: "Modell").gridColumnAlignment(.leading)
                        Text(flow: "Treffer")
                        Text(flow: "Platz 1")
                        Text(flow: "Top 10")
                        Text(flow: "Antwortzeit")
                        Text(flow: "Laden")
                    }
                    .flowFont(.caption, weight: .semibold)
                    .foregroundStyle(.secondary)
                    ForEach(results) { r in
                        GridRow {
                            Text(verbatim: r.name).gridColumnAlignment(.leading).lineLimit(1)
                            Text(verbatim: String(format: "%.3f", r.mrr10)).fontWeight(r.modelID == results.first?.modelID ? .semibold : .regular)
                            Text(verbatim: String(format: "%.0f %%", r.top1 * 100))
                            Text(verbatim: String(format: "%.0f %%", r.top10 * 100))
                            Text(verbatim: String(format: "%.0f ms", r.queryP50Ms))
                            Text(verbatim: String(format: "%.1f s", r.loadSeconds))
                        }
                        .flowFont(.callout, monospacedDigit: true)
                    }
                    if let baseMRR = results.first?.baseMRR10 {
                        GridRow {
                            Text(verbatim: String(format: "Ohne (%@)".flowLocalized, base)).gridColumnAlignment(.leading).lineLimit(1)
                            Text(verbatim: String(format: "%.3f", baseMRR))
                            Text(verbatim: "–")
                            Text(verbatim: "–")
                            Text(verbatim: "–")
                            Text(verbatim: "–")
                        }
                        .flowFont(.callout, monospacedDigit: true)
                        .foregroundStyle(.secondary)
                    }
                }
                .padding(.horizontal, 16).padding(.vertical, 10)
            }
        }
    }

    private func compare(_ title: String, _ llama: Double, _ mlx: Double, unit: String, lowerIsBetter: Bool) -> some View {
        let maxValue = max(llama, mlx, 0.0001)
        let llamaWins = lowerIsBetter ? llama <= mlx : llama >= mlx
        return FlowRowLayout(title: title, caption: nil, systemImage: nil) {
            VStack(alignment: .trailing, spacing: 4) {
                bar("llama.cpp", llama, maxValue, unit, best: llamaWins)
                bar("MLX", mlx, maxValue, unit, best: !llamaWins)
            }
            .frame(width: FlowMetrics.controlWidth + 40)
        }
    }

    private func bar(_ name: String, _ value: Double, _ maxValue: Double, _ unit: String, best: Bool) -> some View {
        HStack(spacing: 8) {
            Text(verbatim: name).flowFont(.caption).foregroundStyle(.secondary).frame(width: 58, alignment: .leading)
            GeometryReader { geo in
                Capsule()
                    .fill(best ? Theme.accent : Color.secondary.opacity(0.35))
                    .frame(width: max(4, geo.size.width * value / maxValue))
            }
            .frame(height: 7)
            Text(verbatim: "\(String(format: value < 10 ? "%.1f" : "%.0f", value)) \(unit.flowLocalized)")
                .flowFont(.caption, weight: best ? .semibold : .regular, monospacedDigit: true)
                .frame(width: 104, alignment: .trailing)
        }
        .accessibilityElement(children: .combine)
    }
}
