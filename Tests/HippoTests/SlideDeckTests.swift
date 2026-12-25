import CoreGraphics
import Foundation
import ImageIO
import PDFKit
import Testing
@testable import HippoCore

@Suite("Slides")
struct SlideDeckTests {
    private func sources(_ texts: [String]) -> [StudyStudioService.NumberedSource] {
        texts.enumerated().map { i, text in
            .init(number: i + 1, hit: SearchResultItem(anchor: SourceAnchor(index: i + 1, documentID: "d\(i)", documentTitle: "Skript \(i + 1)", collectionID: "c", pageNumber: 10 + i, sectionTitle: "", excerpt: text)))
        }
    }

    private func picture(_ id: String, path: String = "") -> StudyFigureManifestEntry {
        .init(id: id, figureID: id, documentID: "d0", documentTitle: "Skript 1", pageNumber: 10, label: "Abb. 1", caption: "Bilirubinstoffwechsel mit <Leber> & Darm", imagePath: path)
    }

    @Test("Invented numbers, unknown sources and unusable layouts do not reach a slide")
    func parsing() throws {
        let raw = #"""
        {"subtitle":"Kurz [1]","slides":[
        {"layout":"points","title":"**Ursachen** [1]","points":["**Leber:**unreif [1]","Hämolyse [7]","Beginn nach 36 h, 3 Formen [2]"],"picture":"F1","notes":"Erklären [2]."},
        {"layout":"numbers","title":"Grenzen","numbers":[{"value":"> 15 mg/dl","label":"reif [1]"},{"value":"99 %","label":"erfunden"},{"value":"7,5 mg/dl","label":"früh [2]"}]},
        {"layout":"numbers","title":"Eine Zahl","numbers":[{"value":"15 mg/dl","label":"reif [1]"}],"points":["Text"]},
        {"layout":"columns","title":"Vergleich","columns":[{"heading":"Früh","points":["a"]},{"heading":"Leer","points":[]},{"heading":"Spät","points":["b [2]"]}]},
        {"layout":"table","title":"Tabelle","header":["Alter","Wert"],"rows":[["Reif",15],["Früh"],["",""]]},
        {"layout":"steps","title":"Ablauf","steps":[{"title":"Messen","detail":"früh [1]"},{"title":"Handeln"}]},
        {"layout":"chart","title":"Balken","unit":"mg/dl","bars":[{"label":"Reif [1]","value":15},{"label":"Früh","value":"7,5"},{"label":"Mittel","value":10},{"label":"Erfunden","value":33}]},
        {"layout":"chart","title":"Zwei Werte","unit":"mg/dl","bars":[{"label":"Reif [1]","value":15},{"label":"Früh","value":10}]},
        {"layout":"chart","title":"Stufen","unit":"Stufe","bars":[{"label":"Topisch [1]","value":1},{"label":"Licht","value":2},{"label":"Systemisch","value":3}]},
        {"layout":"points","title":"Bild doppelt","points":["x y z"],"picture":"F1"},
        {"layout":"chart","title":"Nichts","bars":[]},
        {"layout":"summary","title":"Merken","points":["Früh messen [2]"]}]}
        """#
        let deck = try #require(StudyStudioService.parseSlideDeck(raw: raw, style: .presenting, sources: sources(["Phototherapie ab 15 mg/dl", "Frühgeborene ab 7,5 mg/dl, sonst 10 mg/dl; Stufe 1, 2, 3"]), pictures: [picture("F1")]))
        #expect(deck.subtitle == "Kurz")
        #expect(deck.slides.map(\.title) == ["Ursachen", "Grenzen", "Eine Zahl", "Vergleich", "Tabelle", "Ablauf", "Balken", "Zwei Werte", "Stufen", "Bild doppelt", "Merken"])
        #expect(deck.slides[0].body == .points(["**Leber:** unreif [1]", "Hämolyse", "Beginn nach 36 h, 3 Formen [2]"]))
        #expect(deck.slides[0].unverifiedNumbers == ["36"])
        #expect(deck.slides[0].citations == [1, 2])
        #expect(deck.slides[1].body == .figures([.init(value: "> 15 mg/dl", label: "reif [1]"), .init(value: "7,5 mg/dl", label: "früh [2]")], points: []))
        #expect(deck.slides[2].body == .points(["**15 mg/dl** – reif [1]", "Text"]))
        #expect(deck.slides[3].body == .columns([.init(heading: "Früh", points: ["a"]), .init(heading: "Spät", points: ["b [2]"])]))
        #expect(deck.slides[4].body == .table(header: ["Alter", "Wert"], rows: [["Reif", "15"], ["Früh", ""]]))
        #expect(deck.slides[6].body == .chart(unit: "mg/dl", bars: [.init(label: "Reif [1]", value: 15), .init(label: "Früh", value: 7.5), .init(label: "Mittel", value: 10)]))
        #expect(deck.slides[7].body == .figures([.init(value: "15 mg/dl", label: "reif [1]".capitalized), .init(value: "10 mg/dl", label: "Früh")], points: []))
        #expect(deck.slides[8].body == .points(["Topisch [1]", "Licht", "Systemisch"]))
        // A picture is shown once.
        #expect(deck.pictures.count == 1 && deck.slides[0].picture != nil)
        #expect(StudyStudioService.parseSlideDeck(raw: "Das geht nicht.", style: .reading, sources: [], pictures: []) == nil)
        let copy = try JSONDecoder().decode(SlideDeckPayload.self, from: JSONEncoder().encode(deck))
        #expect(copy == deck)
        let markdown = deck.toMarkdown(title: "Ikterus")
        #expect(markdown.contains("| Reif | 15 |") && markdown.contains("1. **Messen**: früh [1]") && markdown.contains("Erklären [2]."))
    }

    @Test("An unusable or broken-off answer is asked for once more; the fuller deck wins")
    func secondTry() async throws {
        func answer(_ slides: Int) -> String { #"{"slides":["# + (1...slides).map { #"{"layout":"points","title":"Folie \#($0)","points":["Text"]}"# }.joined(separator: ",") + "]}" }
        func deck(_ answers: [String]) async throws -> (slides: Int?, asked: Int) {
            let asked = Counter()
            let deck = try await StudyStudioService.generateSlideDeck(topic: "T", style: .presenting, depth: .highYield, passages: sources(["Text"]).map(\.hit), pictures: [],
                                                                      settings: HippoSettings()) { _, _, _ in answers[min(await asked.next(), answers.count - 1)] }
            return (deck?.slides.count, await asked.value)
        }
        #expect(try await deck([answer(6)]) == (6, 1))
        #expect(try await deck(["…", answer(6)]) == (6, 2))
        #expect(try await deck([answer(3), "…"]) == (3, 2))
        #expect(try await deck(["…"]) == (nil, 2))
    }

    @Test("Thousands are found in every notation, and a citation stays on the line of its word")
    func numbersAndWords() {
        #expect(SourceNumbers.tokens("1.000 g, 7,5 mg, < 100 000/µl, 1 250 000") == ["1000", "7.5", "100000", "1250000"])
        let known = SourceNumbers(sources(["Abfall < 100\u{202F}000/µl, Tag 3 100 mg"]))
        #expect(known.unknown(in: ["< 100.000/µl", "100 mg", "300 mg/Tag [1]", "30.000"]) == ["300 mg", "30.000"])
        let plain = SlideLayout.longestWord([SlideRun.parse("Oberbauchschmerzen")], size: 20), cited = SlideLayout.longestWord([SlideRun.parse("bei Oberbauchschmerzen [8].")], size: 20)
        #expect(cited > plain + 10)
    }

    @Test("Text boxes and page headers are no pictures for a slide")
    func picturesOnly() throws {
        func png(_ draw: (CGContext) -> Void) throws -> String {
            let context = try #require(CGContext(data: nil, width: 400, height: 300, bitsPerComponent: 8, bytesPerRow: 0, space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue))
            context.setFillColor(.white)
            context.fill(CGRect(x: 0, y: 0, width: 400, height: 300))
            context.setFillColor(.black)
            draw(context)
            let url = FileManager.default.temporaryDirectory.appendingPathComponent("\(UUID().uuidString).png")
            let target = try #require(CGImageDestinationCreateWithURL(url as CFURL, "public.png" as CFString, 1, nil))
            CGImageDestinationAddImage(target, try #require(context.makeImage()), nil)
            #expect(CGImageDestinationFinalize(target))
            return url.path
        }
        // Lines of small text: about a seventh ink.
        let text = try png { context in for y in stride(from: 10, to: 290, by: 12) { for x in stride(from: 10, to: 380, by: 6) { context.fill(CGRect(x: x, y: y, width: 3, height: 4)) } } }
        let photo = try png { $0.fill(CGRect(x: 60, y: 60, width: 200, height: 160)) }
        defer { for path in [text, photo] { try? FileManager.default.removeItem(atPath: path) } }
        #expect(!SlideDrawing.showsPicture(text))
        #expect(SlideDrawing.showsPicture(photo))
        #expect(!SlideDrawing.showsPicture("/nichts.png"))
    }

    private actor Counter {
        var value = 0
        func next() -> Int { defer { value += 1 }; return value }
    }

    @Test("A number counts only with its own unit")
    func units() {
        let known = SourceNumbers(sources(["Augeninnendruck > 25 mmHg, Hornhautdicke < 565 μm, Exkavation > 0,3, Blutdruck 140/90 mmHg, 25–30 mg / dl, 60 Prozent, 1.500 g, 3 Monate",
                                           "| Alter | Grenze (mg/dl) |\n| 28 Wochen | 8 |\n| 30 Wochen | 10 |"]))
        for (value, unit) in [(25.0, "mmHg"), (565, "µm"), (140, "mmHg systolisch"), (25, "mg/dl"), (30, "mg/dl"), (60, "%"), (1_500, "g"), (8, "mg/dl"), (10, "mg/dl"), (0.3, "")] { #expect(known.contains(value, unit: unit), "\(value) \(unit)") }
        for (value, unit) in [(565.0, "mmHg"), (3, "mmHg"), (28, "mg/dl"), (60, "mg/dl"), (99, "")] { #expect(!known.contains(value, unit: unit), "\(value) \(unit)") }
        #expect(known.ground("> 25 mmHg") && known.ground("25–30 mg/dl") && known.ground("ca. 60 %") && !known.ground("565 mmHg") && !known.ground("viel"))
        #expect(known.unknown(in: ["Druck 565 mmHg, Dicke 565 µm", "3 Säulen, 12 Wochen [99]"]) == ["565 mmHg", "12"])
    }

    @Test("A finished text is checked against the pages it cites")
    func unverifiedNumbers() throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("hippo-numbers-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let db = try HippoDatabase(path: folder.appendingPathComponent("t.sqlite").path)
        try db.saveCollection(LibraryCollection(id: "c", moduleID: "", name: "C"))
        let texts = [1: "Erhaltungsdosis 1–2 g/h", 2: "Bolus über 20 min", 9: "Start mit 250 mg"]
        try db.saveDocumentIndex(document: LibraryDocument(id: "d0", collectionID: "c", title: "Skript 1", filePath: "/x.pdf", pageCount: 9), chunks: texts.map { page, text in
            DocumentChunk(id: "k\(page)", documentID: "d0", pageNumber: page, chunkIndex: page, prevChunkID: nil, nextChunkID: nil, breadcrumb: "", content: text, embedding: [Float](repeating: 0.1, count: 768))
        }, figures: [])
        var sheet = StudyArtifact(kind: .dosageCheatSheet, title: "T", markdown: "## 12. Magnesium\n1. Bolus 4–6 g über 20 min [1]\n2. Dann 1–2 g/h, Methyldopa 250 mg [1]\n[ABB:F77]")
        sheet.anchors = [SourceAnchor(index: 1, documentID: "d0", documentTitle: "Skript 1", collectionID: "c", pageNumber: 1, sectionTitle: "", excerpt: "")]
        // Page 2 is next to the cited one, page 9 is not.
        #expect(SourceNumbers.unverified(in: sheet, db: db) == ["6 g", "250 mg"])
        sheet.kind = .mcQuiz
        #expect(SourceNumbers.unverified(in: sheet, db: db).isEmpty)
        sheet.kind = .studySheet
        sheet.anchors[0].documentID = "gelöscht"
        #expect(SourceNumbers.unverified(in: sheet, db: db).isEmpty)
    }

    @Test("Without a model that sees, only a numbered caption names a picture")
    func pictureTitles() async {
        var numbered = picture("F1"), other = picture("F2")
        numbered.caption = "Abb. 10.18 Akuter Glaukomanfall"
        other.caption = "Synonyme: Psoriasis arthropathica"
        var settings = HippoSettings()
        settings.llmSelectedModel = ""
        #expect(await StudyStudioService.titled([numbered, other], settings: settings).map(\.id) == ["F1"])
        #expect(numbered.slideCaption == "Abb. 10.18 Akuter Glaukomanfall (Skript 1, S. 10)")
    }

    @Test("A forgotten picture goes to the slide that is about it, never by the topic alone")
    func illustrated() {
        var plaques = picture("F1"), nails = picture("F2"), other = picture("F3")
        (plaques.caption, nails.caption, other.caption) = ("Psoriasis vulgaris am Ellenbogen", "Nagelveränderungen: Tüpfelnägel", "Psoriasis der Kopfhaut")
        let slides = ["Psoriasis: Überblick", "Vulgaris ist die häufigste Form", "Tüpfelnägel und Ölflecke"].map { SlideDeckPayload.Slide(title: $0, body: .points(["x"]), notes: "") }
            + [.init(title: "Kopfhaut", body: .summary(["x"]), notes: "")]
        let deck = StudyStudioService.illustrated(.init(style: .presenting, subtitle: "", slides: slides), topic: "Psoriasis", pictures: [plaques, nails, other])
        #expect(deck.slides.map { $0.picture?.id } == [nil, "F1", "F2", nil])
    }

    /// Far more text than a model is asked for, with words that are wider than a narrow column at the normal size.
    private var fullDeck: SlideDeckPayload {
        let word = "Glucose-6-Phosphat-Dehydrogenasemangelanämie", long = "**Blutaustauschtransfusion:** " + String(repeating: "Hyperbilirubinämie mit Kernikterus bei Frühgeborenen ", count: 3) + "[1, 2]"
        let bodies: [SlideDeckPayload.Body] = [
            .points(Array(repeating: long, count: 6)), .points(["Kurz [1]"]), .summary(Array(repeating: long, count: 5)),
            .figures(Array(repeating: .init(value: "> 1.500–2.500 mg/dl/24 h", label: long), count: 4), points: Array(repeating: long, count: 3)),
            .figures([.init(value: "60 %", label: "der Kinder [1]"), .init(value: "3", label: word)], points: []),
            .columns(Array(repeating: .init(heading: word, points: Array(repeating: long, count: 4)), count: 3)),
            .table(header: Array(repeating: word, count: 4), rows: Array(repeating: ["1", word, long, "x"], count: 7)), .table(header: ["A", "B"], rows: [["1", "2"], ["3", "4"]]),
            .steps(Array(repeating: .init(title: word, detail: long), count: 5)), .steps([.init(title: "Messen", detail: ""), .init(title: "Handeln", detail: "sofort")]),
            .chart(unit: "mg/dl", bars: (1...6).map { .init(label: long, value: Double($0) * 1_000) }),
        ]
        return SlideDeckPayload(style: .reading, subtitle: long, slides: bodies.map { .init(title: "Phototherapie senkt das Bilirubin bei Neugeborenen sehr zuverlässig und ohne einen Eingriff", body: $0, notes: "Sag \"das\" & <mehr> [1].") })
    }

    @Test("Nothing leaves the slide or its field, however much text there is")
    func layoutFits() throws {
        let anchors = sources(Array(repeating: "Text", count: 30)).map(\.anchor)
        let pages = SlideLayout.pages(fullDeck, title: String(repeating: "Hyperbilirubinämie des Neugeborenen ", count: 4), anchors: anchors, accent: .init(0.9, 0.8, 0.2))
        #expect(pages.count == fullDeck.pageCount)
        let slide = CGRect(origin: .zero, size: SlideLayout.size)
        for (i, page) in pages.enumerated() {
            for element in page.elements {
                switch element {
                case .text(let text):
                    #expect(slide.contains(text.rect), "Seite \(i + 1): \(text.plain.prefix(40))")
                    let width = text.rect.width - text.indent
                    let height = SlideLayout.measure(text.paragraphs, size: text.size, width: width) + CGFloat(text.paragraphs.count - 1) * text.spacing
                    #expect(height <= text.rect.height + 1, "Seite \(i + 1), \(text.size) pt: \(height) > \(text.rect.height), \(text.plain.prefix(40))")
                    #expect(SlideLayout.longestWord(text.paragraphs, size: text.size) <= width + 1, "Seite \(i + 1): Wort zu breit, \(text.plain.prefix(40))")
                case .table(let table):
                    #expect(slide.contains(table.rect), "Seite \(i + 1): Tabelle")
                case .picture(_, let rect, _): #expect(slide.contains(rect))
                case .box(let rect, _, _): if i > 0 { #expect(slide.contains(rect)) }
                }
            }
        }
        // White text on the accent colour and accent text on white stay readable, also for a bright yellow.
        for color in [SlideColor(0.9, 0.8, 0.2), .init(0.49, 0.39, 0.75), .init(1, 1, 1), .init(0, 0, 0)] { #expect(1.05 / (color.readable.luminance + 0.05) >= 4.5) }
    }

    @Test("PowerPoint and PDF files hold every slide, the notes and the picture")
    func files() throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("slides-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let png = folder.appendingPathComponent("bild.png")
        try Data(base64Encoded: "iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAYAAAAfFcSJAAAADUlEQVR42mNk+M9QDwADhgGAWjR9awAAAABJRU5ErkJggg==")!.write(to: png)
        var deck = fullDeck
        deck.slides[0].picture = picture("F1", path: png.path)
        let pages = SlideLayout.pages(deck, title: "Ikterus & <Co>", anchors: sources(["a", "b"]).map(\.anchor), accent: .init(0.49, 0.39, 0.75))

        let pdf = folder.appendingPathComponent("a.pdf")
        try SlideDrawing.writePDF(pages, title: "Ikterus", to: pdf)
        let document = try #require(PDFDocument(url: pdf))
        #expect(document.pageCount == pages.count)
        #expect(document.page(at: 0)?.string?.contains("Ikterus & <Co>") == true)

        let pptx = folder.appendingPathComponent("a.pptx")
        try PowerPointExporter.write(pages, title: "Ikterus & <Co>", accent: .init(0.49, 0.39, 0.75), to: pptx)
        let content = folder.appendingPathComponent("inhalt", isDirectory: true)
        let unzip = Process()
        unzip.executableURL = URL(fileURLWithPath: "/usr/bin/unzip")
        unzip.arguments = ["-q", pptx.path, "-d", content.path]
        try unzip.run()
        unzip.waitUntilExit()
        #expect(unzip.terminationStatus == 0)
        // Every part is well-formed and every relationship leads to a file.
        let files = try #require(FileManager.default.enumerator(at: content, includingPropertiesForKeys: nil)?.allObjects as? [URL]).filter { ["xml", "rels"].contains($0.pathExtension) }
        for file in files {
            let xml = try XMLDocument(contentsOf: file)
            guard file.pathExtension == "rels" else { continue }
            let base = file.deletingLastPathComponent().deletingLastPathComponent()
            for target in try xml.nodes(forXPath: "//@Target").compactMap(\.stringValue) {
                #expect(FileManager.default.fileExists(atPath: base.appendingPathComponent(target).standardizedFileURL.path), "\(file.lastPathComponent) → \(target)")
            }
        }
        let names = Set(files.map(\.lastPathComponent))
        #expect((1...pages.count).allSatisfy { names.contains("slide\($0).xml") })
        #expect(names.filter { $0.hasPrefix("notesSlide") && $0.hasSuffix(".xml") }.count == deck.slides.count)
        #expect(FileManager.default.fileExists(atPath: content.appendingPathComponent("ppt/media/image1.png").path))
        let notes = try String(contentsOf: content.appendingPathComponent("ppt/notesSlides/notesSlide2.xml"), encoding: .utf8)
        #expect(notes.contains("Sag &quot;das&quot; &amp; &lt;mehr&gt;."))
    }
}
