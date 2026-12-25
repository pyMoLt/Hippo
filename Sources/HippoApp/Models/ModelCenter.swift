import Foundation
import HippoAudio
import HippoCore
import HippoEmbedders
import HippoIPC
import Observation
import SwiftUI

/// State behind the Models page: catalogue downloads, favourites, the selected text model and the background
/// re-indexing into a new vector space. Owned by `AppViewModel` so downloads and re-indexing survive page changes.
@MainActor
@Observable
final class ModelCenter {
    struct Rebuild: Equatable {
        var modelID: String
        var progress: VectorSpaceProgress?
        var error: String?
    }

    @ObservationIgnored private weak var vm: AppViewModel?
    private let service: HippoService

    private(set) var downloads: [String: ModelDownloadProgress] = [:]
    private(set) var downloadErrors: [String: String] = [:]
    @ObservationIgnored private var downloadTasks: [String: Task<Void, Never>] = [:]
    private(set) var installed: Set<String> = []
    private(set) var spaces: [VectorSpace] = []
    private(set) var rebuild: Rebuild?
    private(set) var loadedTranscriberID: String?
    private(set) var loadedTTSID: String?
    private(set) var maskedHFToken: String = HippoSettingsManager.shared.settings.maskedHuggingFaceToken
    var hasHFToken: Bool { !maskedHFToken.isEmpty }
    @ObservationIgnored private var rebuildTask: Task<Void, Never>?

    // MARK: Lab ("Auf diesem Mac testen")

    struct LabRun: Equatable {
        var name: String
        var index: Int
        var count: Int
        var fraction: Double
        /// The reranker measurement (shown in its own section).
        var rerank = false
    }

    private(set) var labResults: [ModelLabResult] = ModelLab.loadResults()
    private(set) var labRun: LabRun?
    private(set) var labError: String?
    @ObservationIgnored private var labTask: Task<Void, Never>?

    /// Installed text models that can be measured.
    var labCandidates: [ModelDescriptor] {
        ModelCatalog.embeddings.filter { $0.availability.isAvailable && installed.contains($0.id) }
    }

    /// Installed rerankers that can be measured (on the candidates of the active text model).
    var rerankLabCandidates: [ModelDescriptor] {
        ModelCatalog.usableRerankers.filter { installed.contains($0.id) }
    }

    private func engine(for modelID: String) -> any EmbeddingBackend {
        if modelID == VectorSpace.legacyModelID { return LlamaCppMetalBackend() }
        if modelID == "embeddinggemma-2-coreml" { return CoreMLEmbeddingGemmaBackend() }
        guard let model = ModelCatalog.model(id: modelID) else { return LlamaCppMetalBackend() }
        if model.runtime == .mlx, model.id == "mistral-multimodal-embed-1b" {
            return ClipstralMLXBackend(directory: ModelStore.directory(for: model))
        }
        if model.runtime == .coreML, let spec = CoreMLTextEmbeddingSpec.forDescriptor(model) {
            return CoreMLTextEmbeddingBackend(spec: spec)
        }
        return LlamaCppMetalBackend(profile: LlamaEmbeddingProfile(descriptor: model))
    }

    /// Measures every installed reranker on the hits of the active text model, one after another.
    func runRerankLab() {
        guard labTask == nil else { return }
        refreshInstalled()
        let models = rerankLabCandidates
        guard !models.isEmpty else { return }
        let baseID = activeEmbeddingID
        labError = nil
        labTask = Task {
            do {
                let db = service.db
                let sample = try await Task.detached(priority: .userInitiated) { try ModelLab.sample(from: db) }.value
                let baseName = ModelCatalog.model(id: baseID)?.name ?? baseID
                labRun = LabRun(name: baseName, index: 0, count: models.count + 1, fraction: 0, rerank: true)
                let results = try await ModelLab.measureRerankers(
                    base: engine(for: baseID), baseModelID: baseID, rerankers: models, sample: sample
                ) { m, f in
                    Task { @MainActor in
                        if m < 0 {
                            self.labRun = LabRun(name: baseName, index: 0, count: models.count + 1, fraction: f, rerank: true)
                        } else {
                            self.labRun = LabRun(name: models[m].name, index: m + 1, count: models.count + 1, fraction: f, rerank: true)
                        }
                    }
                }
                ModelLab.save(results)
                labResults = ModelLab.loadResults()
            } catch is CancellationError {
            } catch {
                labError = error.localizedDescription
            }
            labRun = nil
            labTask = nil
        }
    }

    /// Measures every installed text model on the same sample of the library, one after another.
    func runLab() {
        guard labTask == nil else { return }
        refreshInstalled()
        let models = labCandidates
        guard !models.isEmpty else { return }
        labError = nil
        labTask = Task {
            do {
                let db = service.db
                let sample = try await Task.detached(priority: .userInitiated) { try ModelLab.sample(from: db) }.value
                for (i, model) in models.enumerated() {
                    labRun = LabRun(name: model.name, index: i, count: models.count, fraction: 0)
                    let engine = engine(for: model.id)
                    let result = try await ModelLab.measure(engine: engine, modelID: model.id, name: model.name, sample: sample) { f in
                        Task { @MainActor in self.labRun?.fraction = f }
                    }
                    await engine.unloadAll()
                    ModelLab.save([result])
                    labResults = ModelLab.loadResults()
                }
            } catch is CancellationError {
            } catch {
                labError = error.localizedDescription
            }
            labRun = nil
            labTask = nil
        }
    }

    func cancelLab() {
        labTask?.cancel()
    }

    init(vm: AppViewModel, service: HippoService) {
        self.vm = vm
        self.service = service
        refreshInstalled()
    }

    // MARK: Derived state

    var activeSpace: VectorSpace? { spaces.first { $0.status == .active } }
    var retiredSpaces: [VectorSpace] { spaces.filter { $0.status != .active && $0.modelID != rebuild?.modelID } }

    /// Text model of the active index.
    var activeEmbeddingID: String { activeSpace?.modelID ?? VectorSpace.legacyModelID }

    /// Text model the user picked (equals the active one unless a switch is pending).
    var selectedEmbeddingID: String { vm?.settings.embeddingModelID ?? activeEmbeddingID }

    /// "Modell gewechselt – Index muss neu angelegt werden" (only when vector family actually changes;
    /// switching between GGUF and Core ML of the same model keeps the existing index intact).
    var needsReindex: Bool {
        let selFamily = ModelCatalog.model(id: selectedEmbeddingID)?.effectiveVectorModelID ?? selectedEmbeddingID
        let actFamily = ModelCatalog.model(id: activeEmbeddingID)?.effectiveVectorModelID ?? activeEmbeddingID
        return selFamily != actFamily
    }

    /// Cross-encoder picked for re-sorting (may still be downloading); nil = off.
    var rerankerID: String? { vm?.settings.rerankerModelID }

    /// Vision model picked for figure vectors; nil = follow the active text model if multimodal, else EmbeddingGemma 2.
    var imageModelID: String? { vm?.settings.imageEmbeddingModelID }

    /// Speech-to-text model picked for lecture recordings.
    var transcriptionModelID: String { vm?.settings.transcriptionModelID ?? ModelCatalog.Recommended.transcription }

    /// Text-to-speech engine picked for local audio learning & podcasts.
    var ttsModelID: String { vm?.settings.ttsModelID ?? ModelCatalog.Recommended.tts }

    func isFavorite(_ id: String) -> Bool { vm?.settings.favoriteModelIDs.contains(id) ?? false }
    func isInstalled(_ id: String) -> Bool { installed.contains(id) }

    // MARK: Refresh

    func refreshInstalled() {
        installed = Set(ModelCatalog.all.filter { ModelStore.isInstalled($0) }.map(\.id))
    }

    func refresh() async {
        FluidAudioASRBridge.register()
        HippoTTSBridge.register()
        refreshInstalled()
        spaces = (try? await service.vectorSpaces()) ?? []
        loadedTranscriberID = await AudioTranscriptionService.shared.loadedModelID()
        loadedTTSID = await HippoTTSService.shared.loadedModelID()
        maskedHFToken = HippoSettingsManager.shared.settings.maskedHuggingFaceToken
    }

    func unloadTranscriberNow() {
        Task {
            await AudioTranscriptionService.shared.unload()
            loadedTranscriberID = await AudioTranscriptionService.shared.loadedModelID()
            vm?.showToast("Transkriptionsmodell aus dem Speicher entladen")
        }
    }

    func unloadTTSNow() {
        Task {
            await HippoTTSService.shared.unload()
            loadedTTSID = await HippoTTSService.shared.loadedModelID()
            vm?.showToast("Sprachausgabe-Modell aus dem Speicher entladen")
        }
    }

    func saveHFToken(_ raw: String) {
        // Through the view model, which holds the settings and would otherwise write its older copy over them.
        vm?.settings.huggingFaceToken = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        maskedHFToken = HippoSettingsManager.shared.settings.maskedHuggingFaceToken
        vm?.showToast(hasHFToken ? "Hugging-Face-Token gespeichert" : "Hugging-Face-Token entfernt")
    }

    func clearHFToken() { saveHFToken("") }

    // MARK: Actions

    func toggleFavorite(_ id: String) {
        guard let vm else { return }
        if let i = vm.settings.favoriteModelIDs.firstIndex(of: id) {
            vm.settings.favoriteModelIDs.remove(at: i)
        } else {
            vm.settings.favoriteModelIDs.append(id)
        }
    }

    func download(_ model: ModelDescriptor) {
        guard downloadTasks[model.id] == nil else { return }
        downloadErrors[model.id] = nil
        downloads[model.id] = ModelDownloadProgress(receivedBytes: 0, totalBytes: Int64(model.downloadSizeMB) << 20, phase: .downloading)
        // The center lives as long as the app's view model: strong captures are fine (and Sendable on the main actor).
        downloadTasks[model.id] = Task {
            do {
                try await ModelDownloader.download(model) { p in
                    Task { @MainActor in
                        if self.downloads[model.id] != nil { self.downloads[model.id] = p }
                    }
                }
            } catch is CancellationError {
            } catch let error as URLError where error.code == .cancelled {
            } catch {
                downloadErrors[model.id] = error.localizedDescription
            }
            downloads[model.id] = nil
            downloadTasks[model.id] = nil
            refreshInstalled()
            await activateIfLibraryEmpty()
        }
    }

    func cancelDownload(_ model: ModelDescriptor) {
        downloadTasks[model.id]?.cancel()
    }

    func addCustomModel(_ descriptor: ModelDescriptor) {
        guard let vm else { return }
        vm.settings.customCatalogModels.removeAll { $0.id == descriptor.id }
        vm.settings.customCatalogModels.append(descriptor)
        refreshInstalled()
        vm.showToast("Eigenes Modell hinzugefügt")
    }

    func removeCustomModel(_ descriptor: ModelDescriptor) {
        guard let vm, !ModelCatalog.isBuiltInCatalogModel(id: descriptor.id) else { return }
        if descriptor.id == activeEmbeddingID || descriptor.id == rebuild?.modelID { return }
        delete(descriptor)
        vm.settings.customCatalogModels.removeAll { $0.id == descriptor.id }
        refreshInstalled()
        vm.showToast("Eigenes Modell entfernt")
    }

    func delete(_ model: ModelDescriptor) {
        guard model.id != activeEmbeddingID, model.id != rebuild?.modelID else { return }
        try? ModelStore.delete(model)
        if vm?.settings.embeddingModelID == model.id { vm?.settings.embeddingModelID = nil }
        if vm?.settings.imageEmbeddingModelID == model.id { vm?.settings.imageEmbeddingModelID = nil }
        if vm?.settings.transcriptionModelID == model.id { vm?.settings.transcriptionModelID = ModelCatalog.Recommended.transcription }
        if vm?.settings.ttsModelID == model.id { vm?.settings.ttsModelID = ModelCatalog.Recommended.tts }
        if rerankerID == model.id { vm?.settings.rerankerModelID = nil }
        refreshInstalled()
    }

    /// Picks the text-search model. Same vector family (e.g. GGUF ↔ Core ML ANE) activates immediately without re-indexing.
    func useForTextSearch(_ model: ModelDescriptor) {
        guard model.role == .embedding, model.availability.isAvailable else { return }
        let actFamily = ModelCatalog.model(id: activeEmbeddingID)?.effectiveVectorModelID ?? activeEmbeddingID
        if model.effectiveVectorModelID == actFamily {
            vm?.settings.embeddingModelID = nil
            if model.runtime == .coreML {
                vm?.settings.preferNeuralEngine = true
                if !isInstalled(model.id) {
                    download(model)
                } else {
                    vm?.showToast("Core ML · Neural Engine aktiv (gleicher Vektorraum, kein Neuindizieren)")
                }
            }
            return
        }
        vm?.settings.embeddingModelID = model.id == activeEmbeddingID ? nil : model.id
        if !isInstalled(model.id) {
            download(model)
        } else {
            Task { await activateIfLibraryEmpty() }
        }
    }

    /// With an empty library there is nothing to re-index: the picked model becomes active at once.
    func activateIfLibraryEmpty() async {
        await refresh()
        guard needsReindex, rebuild == nil, isInstalled(selectedEmbeddingID) else { return }
        if await libraryChunkCount() == 0 { startReindex() }
    }

    /// Picks the cross-encoder; not installed yet: the download starts and the search uses it once it is complete.
    func useAsReranker(_ model: ModelDescriptor) {
        guard model.role == .reranker, model.availability.isAvailable else { return }
        vm?.settings.rerankerModelID = model.id
        vm?.settings.enableReranker = true
        if !isInstalled(model.id) { download(model) }
    }

    func disableReranker() {
        vm?.settings.rerankerModelID = nil
    }

    /// Picks the image-vector model; nil = follow the active text model (if multimodal) or EmbeddingGemma 2.
    func useForImages(_ model: ModelDescriptor?) {
        vm?.settings.imageEmbeddingModelID = model?.id
        if let model, !isInstalled(model.id) { download(model) }
    }

    /// Picks the transcription model for lecture recordings; downloads it first if needed.
    func useForTranscription(_ model: ModelDescriptor) {
        guard model.role == .transcription, model.availability.isAvailable else { return }
        vm?.settings.transcriptionModelID = model.id
        if !isInstalled(model.id) { download(model) }
    }

    /// Picks the TTS engine for local audio learning & podcasts; aligns Host A/B voices and downloads if needed.
    func useForTTS(_ model: ModelDescriptor) {
        guard model.role == .tts, model.availability.isAvailable else { return }
        vm?.settings.ttsModelID = model.id
        if let vA = model.defaultVoiceA, !vA.isEmpty { vm?.settings.ttsVoiceHostA = vA }
        if let vB = model.defaultVoiceB, !vB.isEmpty { vm?.settings.ttsVoiceHostB = vB }
        if !isInstalled(model.id) { download(model) }
    }

    /// Builds the selected model's index in the background; searches keep using the old one until it is complete.
    func startReindex() {
        let modelID = selectedEmbeddingID
        guard rebuildTask == nil, isInstalled(modelID) || modelID == VectorSpace.legacyModelID else { return }
        rebuild = Rebuild(modelID: modelID)
        rebuildTask = Task {
            do {
                try await service.buildVectorSpace(modelID: modelID) { p in
                    Task { @MainActor in self.rebuild?.progress = p }
                }
                vm?.settings.embeddingModelID = nil
                rebuild = nil
                vm?.showToast("Suche nutzt jetzt das neue Modell")
            } catch is CancellationError {
                rebuild = nil
            } catch {
                rebuild?.error = error.localizedDescription
            }
            rebuildTask = nil
            await refresh()
        }
    }

    func cancelReindex() {
        rebuildTask?.cancel()
    }

    func dismissRebuildError() {
        rebuild = nil
    }

    func deleteSpace(_ space: VectorSpace) {
        Task {
            _ = try? await service.deleteVectorSpace(id: space.id)
            await refresh()
        }
    }

    /// Chunks of the library (shown in the re-index notice).
    func libraryChunkCount() async -> Int {
        guard let id = try? await service.activeVectorSpace().id else { return 0 }
        return (try? await service.vectorProgress(spaceID: id))?.chunksTotal ?? 0
    }
}
