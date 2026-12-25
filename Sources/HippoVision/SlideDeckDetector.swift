import Foundation
import PDFKit

/// Tells lecture slides saved as PDF from scripts and books by the pages themselves.
public enum SlideDeckDetector {
    /// Landscape alone is not enough: a scanned book with two pages on a sheet is wide as well, but full of text.
    static let mostTextOnASlide = 2_000

    /// Looks at up to twelve pages spread over the document.
    public static func isSlideDeck(_ pdf: PDFDocument) -> Bool {
        let count = pdf.pageCount
        guard count > 0 else { return false }
        let looked = stride(from: 0, to: count, by: max(1, count / 12)).compactMap(pdf.page(at:))
        let wide = looked.filter { page in
            var size = page.bounds(for: .cropBox).size
            if page.rotation % 180 != 0 { size = CGSize(width: size.height, height: size.width) }
            return size.width > size.height * 1.15
        }
        guard Double(wide.count) >= Double(looked.count) * 0.6, !wide.isEmpty else { return false }
        return wide.reduce(0) { $0 + ($1.string?.count ?? 0) } / wide.count < mostTextOnASlide
    }

    public static func isSlideDeck(at path: String) -> Bool? {
        guard FileManager.default.fileExists(atPath: path) else { return nil }
        return autoreleasepool { PDFDocument(url: URL(fileURLWithPath: path)).map { isSlideDeck($0) } }
    }
}
