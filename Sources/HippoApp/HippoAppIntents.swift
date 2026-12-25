import AppIntents
import Foundation
import HippoCore
import HippoIPC

// MARK: - Search Intent

struct SearchHippoIntent: AppIntent {
    static let title: LocalizedStringResource = "In Hippo suchen"
    static let description = IntentDescription("Durchsucht deine lokale Hippo-Bibliothek nach passenden Stellen und Abbildungen.")
    static let openAppWhenRun: Bool = false

    @Parameter(title: "Suchbegriff")
    var query: String

    @Parameter(title: "Anzahl Treffer", default: 5)
    var topK: Int

    @Parameter(title: "In Hippo öffnen", default: false)
    var openInApp: Bool

    func perform() async throws -> some IntentResult & ReturnsValue<String> & ProvidesDialog {
        let trimmed = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else {
            return .result(value: "", dialog: "Bitte einen Suchbegriff angeben.")
        }

        let limit = min(20, max(1, topK))
        let service: HippoService
        if let existing = await MainActor.run(body: { AppViewModel.shared?.service }) {
            service = existing
        } else {
            service = try HippoService()
        }

        let response = try await service.search(
            query: trimmed,
            scope: ScopeFilter(useUISelection: false),
            contextChunks: 0,
            includeFigures: true,
            topK: limit,
            source: "shortcuts",
            content: .all
        )

        if openInApp {
            await MainActor.run {
                AppViewModel.shared?.openSearchFromExternal(query: trimmed, withAI: false)
            }
        }

        let lines = response.results.map { item -> String in
            let title = HippoTextSanitizer.displayTitle(item.documentTitle)
            let location = DocumentFormats.isAudioOrVideo(item.documentPath)
                ? (item.breadcrumb.isEmpty ? "Aufnahme" : item.breadcrumb)
                : "S. \(item.pageNumber)"
            let snippet = HippoTextSanitizer.cleanText(item.matchedContent)
                .replacingOccurrences(of: "\n", with: " ")
                .prefix(240)
            return "[\(item.rank)] \(title) (\(location)): \(snippet)"
        }

        let joined = lines.joined(separator: "\n\n")
        let dialog: IntentDialog = response.results.isEmpty
            ? "Keine Treffer für „\(trimmed)“ gefunden."
            : "\(response.results.count) Treffer für „\(trimmed)“ gefunden."
        return .result(value: joined, dialog: dialog)
    }
}

// MARK: - Ask Intent

struct AskHippoIntent: AppIntent {
    static let title: LocalizedStringResource = "Hippo fragen"
    static let description = IntentDescription("Stellt eine Frage an deine Hippo-Bibliothek und öffnet die KI-Antwort.")
    static let openAppWhenRun: Bool = true

    @Parameter(title: "Frage")
    var question: String

    func perform() async throws -> some IntentResult & ProvidesDialog {
        let trimmed = question.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else {
            return .result(dialog: "Bitte eine Frage angeben.")
        }
        await MainActor.run {
            AppViewModel.shared?.openSearchFromExternal(query: trimmed, withAI: true)
        }
        return .result(dialog: "Hippo beantwortet „\(trimmed)“.")
    }
}

// MARK: - Import Intent

struct ImportToHippoIntent: AppIntent {
    static let title: LocalizedStringResource = "In Hippo importieren"
    static let description = IntentDescription("Importiert Dokumente oder Vorlesungsaufnahmen in deine Hippo-Bibliothek.")
    static let openAppWhenRun: Bool = true

    @Parameter(title: "Datei")
    var file: IntentFile

    func perform() async throws -> some IntentResult & ProvidesDialog {
        let targetURL: URL
        if let fileURL = file.fileURL {
            targetURL = fileURL
        } else {
            let ext = file.type?.preferredFilenameExtension ?? "pdf"
            let name = file.filename.isEmpty ? "Import.\(ext)" : file.filename
            let dest = FileManager.default.temporaryDirectory.appendingPathComponent(name)
            try file.data.write(to: dest, options: .atomic)
            targetURL = dest
        }
        await MainActor.run {
            AppViewModel.shared?.showMainWindow()
            AppViewModel.shared?.beginImport([targetURL])
        }
        return .result(dialog: "„\(targetURL.lastPathComponent)“ wird in Hippo importiert.")
    }
}

// MARK: - App Shortcuts Provider

struct HippoAppShortcuts: AppShortcutsProvider {
    static var appShortcuts: [AppShortcut] {
        AppShortcut(
            intent: SearchHippoIntent(),
            phrases: [
                "In \(.applicationName) suchen",
                "Suche in \(.applicationName)"
            ],
            shortTitle: "In Hippo suchen",
            systemImageName: "magnifyingglass"
        )
        AppShortcut(
            intent: AskHippoIntent(),
            phrases: [
                "\(.applicationName) fragen",
                "Frage \(.applicationName)"
            ],
            shortTitle: "Hippo fragen",
            systemImageName: "sparkles"
        )
        AppShortcut(
            intent: ImportToHippoIntent(),
            phrases: [
                "In \(.applicationName) importieren"
            ],
            shortTitle: "In Hippo importieren",
            systemImageName: "square.and.arrow.down"
        )
    }
}
