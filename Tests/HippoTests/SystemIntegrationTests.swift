import Foundation
import XCTest
@testable import HippoCore

final class SystemIntegrationTests: XCTestCase {

    func testDeepLinkSearchRouteAndFilters() {
        let url = URL(string: "hippo://search?q=Pr%C3%A4eklampsie&kind=recording&content=text")!
        let parsed = HippoDeepLink.parse(url)
        XCTAssertEqual(parsed, .search(query: "Präeklampsie", kind: .recording, content: .text))

        let rebuilt = HippoDeepLink.searchURL(query: "Präeklampsie", kind: .recording, content: .text)
        XCTAssertNotNil(rebuilt)
        XCTAssertEqual(rebuilt.flatMap(HippoDeepLink.parse), parsed)
    }

    func testDeepLinkAskRoute() {
        let url = URL(string: "hippo://ask?q=Magnesiumsulfat%20Dosierung")!
        XCTAssertEqual(HippoDeepLink.parse(url), .ask(query: "Magnesiumsulfat Dosierung"))

        let built = HippoDeepLink.askURL(query: "Magnesiumsulfat Dosierung")
        XCTAssertEqual(built.flatMap(HippoDeepLink.parse), .ask(query: "Magnesiumsulfat Dosierung"))
    }

    func testDeepLinkQuickSearchRoute() {
        XCTAssertEqual(HippoDeepLink.parse(URL(string: "hippo://quicksearch")!), .quickSearch(query: nil))
        XCTAssertEqual(
            HippoDeepLink.parse(URL(string: "hippo://quicksearch?q=Eklampsie")!),
            .quickSearch(query: "Eklampsie")
        )
    }

    func testDeepLinkOpenDocumentRoute() {
        let url = URL(string: "hippo://open?doc=doc-42&page=17&q=HELLP")!
        XCTAssertEqual(
            HippoDeepLink.parse(url),
            .openDocument(documentQuery: "doc-42", page: 17, highlight: "HELLP")
        )

        let built = HippoDeepLink.openDocumentURL(documentID: "doc-42", page: 17, highlight: "HELLP")
        XCTAssertEqual(
            built.flatMap(HippoDeepLink.parse),
            .openDocument(documentQuery: "doc-42", page: 17, highlight: "HELLP")
        )
    }

    func testDeepLinkImportRouteAndRejections() {
        let url = URL(string: "hippo://import?path=%2Ftmp%2Fvorlesung.m4a")!
        XCTAssertEqual(HippoDeepLink.parse(url), .importFile(url: URL(fileURLWithPath: "/tmp/vorlesung.m4a")))

        XCTAssertNil(HippoDeepLink.parse(URL(string: "https://example.com/search?q=test")!))
        XCTAssertNil(HippoDeepLink.parse(URL(string: "hippo://search")!))
        XCTAssertNil(HippoDeepLink.parse(URL(string: "hippo://ask?q=%20%20")!))
    }

    func testDocumentKindAliases() {
        XCTAssertEqual(HippoDeepLink.parseDocumentKind("slides"), .slides)
        XCTAssertEqual(HippoDeepLink.parseDocumentKind("Folien"), .slides)
        XCTAssertEqual(HippoDeepLink.parseDocumentKind("Skripte"), .script)
        XCTAssertEqual(HippoDeepLink.parseDocumentKind("Buch"), .book)
        XCTAssertEqual(HippoDeepLink.parseDocumentKind("Aufnahmen"), .recording)
        XCTAssertNil(HippoDeepLink.parseDocumentKind("unknown"))
    }

    func testQuickSearchSettingsRoundTripAndLegacyDecode() throws {
        var s = HippoSettings()
        XCTAssertTrue(s.quickSearchEnabled)
        XCTAssertEqual(s.quickSearchShortcut, .optionCommandSpace)

        s.quickSearchEnabled = false
        s.quickSearchShortcut = .optionSpace
        let data = try JSONEncoder().encode(s)
        let decoded = try JSONDecoder().decode(HippoSettings.self, from: data)
        XCTAssertFalse(decoded.quickSearchEnabled)
        XCTAssertEqual(decoded.quickSearchShortcut, .optionSpace)

        // Legacy settings JSON without the keys of the system integration should decode cleanly with defaults.
        let legacyData = Data("{\"showMenuBarItem\":true}".utf8)
        let legacyDecoded = try JSONDecoder().decode(HippoSettings.self, from: legacyData)
        XCTAssertTrue(legacyDecoded.quickSearchEnabled)
        XCTAssertEqual(legacyDecoded.quickSearchShortcut, .optionCommandSpace)
    }

    func testCustomOpenAIEndpointNameAndNoZombieRemoteProfile() throws {
        let custom = LLMServerProfile.make(preset: .customOpenAI, isRemote: true, name: "OpenRouter")
        XCTAssertEqual(custom.displayTitle, "OpenRouter")
        XCTAssertFalse(custom.supportsUnload)
        XCTAssertTrue(custom.endpointURL.isEmpty)

        let localOllama = LLMServerProfile.make(preset: .ollama, isRemote: false)
        XCTAssertEqual(localOllama.displayTitle, "Ollama (Lokal)")
        XCTAssertEqual(localOllama.endpointURL, "http://127.0.0.1:11434/v1")
        XCTAssertTrue(localOllama.supportsUnload)

        var settings = HippoSettings()
        settings.llmProfiles = [localOllama, custom]
        settings.activeLLMProfileID = custom.id
        XCTAssertEqual(settings.providerName(custom.id), "OpenRouter")

        // Encoding & decoding with only a local profile must NOT re-inject a dummy remote profile.
        settings.llmProfiles = [localOllama]
        settings.activeLLMProfileID = localOllama.id
        let data = try JSONEncoder().encode(settings)
        let decoded = try JSONDecoder().decode(HippoSettings.self, from: data)
        XCTAssertEqual(decoded.llmProfiles.count, 1)
        XCTAssertEqual(decoded.llmProfiles.first?.id, localOllama.id)
    }
}
