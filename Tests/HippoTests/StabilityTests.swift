import AppKit
import Foundation
import PDFKit
import Testing
@testable import HippoApp
@testable import HippoCore
@testable import HippoIPC
@testable import HippoVision

@Suite("Nothing the user or an agent enters ends the app")
@MainActor
struct StabilityTests {
    private func makePDF(pages: Int) throws -> URL {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("hippo-\(UUID().uuidString).pdf")
        var box = CGRect(x: 0, y: 0, width: 300, height: 400)
        let context = try #require(CGContext(url as CFURL, mediaBox: &box, nil))
        for _ in 0..<pages { context.beginPDFPage(nil); context.fill(CGRect(x: 20, y: 20, width: 50, height: 50)); context.endPDFPage() }
        context.closePDF()
        return url
    }

    @Test("A document that outlives its reader still delivers pages")
    func documentOutlivesReader() throws {
        let url = try makePDF(pages: 30)
        defer { try? FileManager.default.removeItem(at: url) }
        var document: PDFDocument?
        autoreleasepool {
            let reader = ReaderController()
            reader.load(path: url.path)
            document = reader.document
            reader.pdfView.document = nil
        }
        let kept = try #require(document)
        #expect(kept.delegate != nil)
        // The last page was never touched. Without the delegate PDFKit raises an exception here.
        #expect(kept.page(at: 29) is ReaderPDFPage)
    }

    @Test("A damaged file replaces the document before it instead of showing it under the new name")
    func damagedFile() throws {
        let good = try makePDF(pages: 3), bad = FileManager.default.temporaryDirectory.appendingPathComponent("hippo-\(UUID().uuidString).pdf")
        try Data("%PDF-1.7 and nothing else".utf8).write(to: bad)
        defer { [good, bad].forEach { try? FileManager.default.removeItem(at: $0) } }
        let reader = ReaderController()
        reader.load(path: good.path)
        reader.go(toPage: 3)
        reader.load(path: bad.path)
        #expect(reader.loadFailed && reader.pdfView.document == nil && reader.pageCount == 0 && reader.currentPage == 1)
        reader.load(path: good.path)
        #expect(!reader.loadFailed && reader.pdfView.document?.pageCount == 3)
    }

    @Test("Pages entered the wrong way round", arguments: [(50, 10, 10...50), (10, 50, 10...50), (7, 7, 7...7), (-5, -9, -9...(-5))])
    func pages(first: Int, last: Int, expected: ClosedRange<Int>) {
        let scope = ScopeFilter(documentIDs: ["a"], pageStart: first, pageEnd: last)
        #expect(scope.pageRange == expected)
        #expect(scope.withOrderedPages.pageStart == expected.lowerBound && scope.withOrderedPages.pageEnd == expected.upperBound)
        #expect(scope.withOrderedPages.documentIDs == ["a"])
        #expect(scope.summaryDescription.contains("\(expected.lowerBound)–\(expected.upperBound)"))
    }

    @Test("One page number alone is an open range")
    func openPages() {
        #expect(ScopeFilter().pageRange == nil)
        #expect(ScopeFilter(pageStart: 12).pageRange == 12...Int.max)
        #expect(ScopeFilter(pageEnd: 12).pageRange == Int.min...12)
        #expect(ScopeFilter(pageEnd: 12).withOrderedPages == ScopeFilter(pageEnd: 12))
    }

    @Test("Numbers of hits that make no sense", arguments: [(-5, 1), (0, 1), (6, 6), (100_000, 100)])
    func hits(asked: Int, searched: Int) {
        var request = IPCRequest(action: .search, source: "cli", scope: ScopeFilter(pageStart: 9, pageEnd: 3))
        request.topK = asked
        #expect(request.withinLimits.topK == searched)
        #expect(request.withinLimits.scope?.pageRange == 3...9 && request.withinLimits.scope?.pageStart == 3)
        request.topK = nil
        #expect(request.withinLimits.topK == nil)
    }

    @Test("A file that cannot be converted says why", arguments: ["epub", "docx", "pptx", "xlsx"])
    func conversionMessage(type: String) throws {
        let file = FileManager.default.temporaryDirectory.appendingPathComponent("hippo-\(UUID().uuidString).\(type)")
        try Data("no such document".utf8).write(to: file)
        defer { try? FileManager.default.removeItem(at: file) }
        do {
            _ = try DocumentConverter.pdfURL(for: file, libreOffice: nil)
            Issue.record("The file must not be converted")
        } catch {
            #expect(error.localizedDescription.contains(file.lastPathComponent))
        }
    }
}
