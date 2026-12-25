import Foundation
import XCTest
@testable import HippoApp
@testable import HippoCore

final class ReaderAndLibraryTests: XCTestCase {

    func testReaderSectionNameStripsDuplicatePageNumbers() {
        XCTAssertEqual(ReaderWindowView.sectionName("Duale Reihe > Seite 12", page: 12), "")
        XCTAssertEqual(ReaderWindowView.sectionName("Skript > S. 12", page: 12), "")
        XCTAssertEqual(ReaderWindowView.sectionName("Folien > Folie 5", page: 5), "")
        XCTAssertEqual(ReaderWindowView.sectionName("Textbook > Page 42", page: 42), "")
        XCTAssertEqual(ReaderWindowView.sectionName("Einzelnes Dokument", page: 1), "")
        XCTAssertEqual(
            ReaderWindowView.sectionName("Duale Reihe > 1.4 Notfallsituationen > Präeklampsie", page: 681),
            "1.4 Notfallsituationen › Präeklampsie"
        )
        XCTAssertEqual(
            ReaderWindowView.sectionName("Duale Reihe > 1.4 Notfallsituationen > Seite 681", page: 681),
            "1.4 Notfallsituationen"
        )
    }

    func testReaderMatchRangeHandlesGermanHyphenLineBreaksAndLigatures() {
        let pdfPage = """
        Klinik und Diagnostik der Präeklampsie.
        Die Schwangerschafts-
        hypertonie ist eine häuﬁge Komplikation in der Geburtshilfe
        und wird mit Magnesiumsulfat i.v. behandelt.
        """
        let cleanedChunk = "Die Schwangerschaftshypertonie ist eine häufige Komplikation in der Geburtshilfe und wird mit Magnesiumsulfat"

        let range = ReaderController.matchRange(of: cleanedChunk, in: pdfPage)
        XCTAssertNotNil(range, "Match range should align hyphenated line breaks and ﬁ ligatures")
        if let range {
            let matched = (pdfPage as NSString).substring(with: range)
            XCTAssertTrue(matched.contains("Schwangerschafts-"))
            XCTAssertTrue(matched.contains("Magnesiumsulfat"))
        }
    }
}
